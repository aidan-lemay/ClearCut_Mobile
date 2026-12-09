import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http2/client.dart';
import 'package:pointycastle/asn1.dart';
import 'package:pointycastle/export.dart';

import 'push.dart';

/// Configuration for Apple Push Notification service token authentication.
class ApnsConfig {
  final String keyId;
  final String teamId;
  final String topic;
  final String keyPem;

  ApnsConfig({
    required this.keyId,
    required this.teamId,
    required this.topic,
    required this.keyPem,
  });

  /// Reads the APNs settings from the relay's environment.
  ///
  /// Returns null when APNs isn't configured. A configured key with missing
  /// IDs is an error rather than a silent fallback.
  static ApnsConfig? fromEnvironment(
    Map<String, String> env,
    Directory dataDir,
  ) {
    final path = env['APNS_KEY_PATH'] ?? '${dataDir.path}/apns-auth-key.p8';
    final file = File(path);
    final keyId = env['APNS_KEY_ID']?.trim() ?? '';
    final teamId = env['APNS_TEAM_ID']?.trim() ?? '';
    final topic = env['APNS_TOPIC']?.trim() ?? 'com.aidanlemay.clearcutmobile';
    if (!file.existsSync()) return null;
    if (keyId.isEmpty || teamId.isEmpty || topic.isEmpty) {
      throw FormatException(
        '${file.path} exists, but APNS_KEY_ID, APNS_TEAM_ID or APNS_TOPIC '
        'is missing.',
      );
    }
    return ApnsConfig(
      keyId: keyId,
      teamId: teamId,
      topic: topic,
      keyPem: file.readAsStringSync(),
    );
  }
}

/// A short-lived APNs provider JWT signed with an ES256 auth key.
class ApnsProviderToken {
  final ApnsConfig config;
  final DateTime Function() now;
  String? _token;
  DateTime? _issuedAt;

  ApnsProviderToken(this.config, {DateTime Function()? now})
    : now = now ?? DateTime.now;

  String get value {
    final time = now();
    final issued = _issuedAt;
    if (_token == null ||
        issued == null ||
        time.difference(issued) > const Duration(minutes: 45)) {
      _issuedAt = time;
      _token = _create(time);
    }
    return _token!;
  }

  String _create(DateTime time) {
    final header = _json({'alg': 'ES256', 'kid': config.keyId});
    final claims = _json({
      'iss': config.teamId,
      'iat': time.millisecondsSinceEpoch ~/ 1000,
    });
    final signingInput = '$header.$claims';
    final key = ASN1Utils.ecPrivateKeyFromDerBytes(
      ASN1Utils.getBytesFromPEMString(config.keyPem),
      pkcs8: true,
    );
    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
      ..init(true, PrivateKeyParameter<ECPrivateKey>(key));
    final signature =
        signer.generateSignature(Uint8List.fromList(utf8.encode(signingInput)))
            as ECSignature;
    final bytes = Uint8List(64)
      ..setRange(0, 32, _bigIntBytes(signature.r, 32))
      ..setRange(32, 64, _bigIntBytes(signature.s, 32));
    return '$signingInput.${_base64Url(bytes)}';
  }

  static String _json(Map<String, Object> value) =>
      _base64Url(utf8.encode(jsonEncode(value)));

  static String _base64Url(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  static Uint8List _bigIntBytes(BigInt value, int length) {
    final hex = value.toRadixString(16).padLeft(length * 2, '0');
    final bytes = Uint8List(length);
    for (var i = 0; i < length; i++) {
      bytes[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }
}

/// Sends an alert push through APNs.
class ApnsPushSender extends PushSender {
  final ApnsConfig config;
  final http.Client _client;
  final ApnsProviderToken _token;
  final DateTime Function() now;

  ApnsPushSender(this.config, {http.Client? client, DateTime Function()? now})
    // ignore: experimental_member_use
    : _client = client ?? Http2Client(),
      now = now ?? DateTime.now,
      _token = ApnsProviderToken(config);

  @override
  String get kind => 'apns';

  @override
  Future<PushResult> send(
    String token,
    Map<String, String> data, {
    String platform = 'ios',
    String environment = 'production',
  }) async {
    if (platform != 'ios') return PushResult.failed;
    final host = environment == 'sandbox'
        ? 'api.sandbox.push.apple.com'
        : 'api.push.apple.com';
    final uri = Uri.https(host, '/3/device/$token');
    final body = jsonEncode(apnsPayload(data));
    final collapseId = _collapseId(data);

    for (var attempt = 1; ; attempt++) {
      http.StreamedResponse response;
      try {
        final headers = {
          'authorization': 'bearer ${_token.value}',
          'apns-topic': config.topic,
          'apns-push-type': 'alert',
          'apns-priority': '10',
          'apns-expiration': '${now().millisecondsSinceEpoch ~/ 1000 + 3600}',
          'content-type': 'application/json',
        };
        if (collapseId != null) {
          headers['apns-collapse-id'] = collapseId;
        }
        final request = http.Request('POST', uri)
          ..headers.addAll(headers)
          ..body = body;
        response = await _client
            .send(request)
            .timeout(const Duration(seconds: 15));
      } catch (error) {
        if (attempt < 3) {
          await Future.delayed(Duration(seconds: attempt * 2));
          continue;
        }
        print('APNs push failed: $error');
        return PushResult.failed;
      }

      final responseBody = await response.stream.bytesToString();
      if (response.statusCode == 200) return PushResult.sent;

      final reason = _reason(responseBody);
      if (reason == 'Unregistered' ||
          reason == 'BadDeviceToken' ||
          reason == 'DeviceTokenNotForTopic') {
        print('APNs rejected a push token: ${response.statusCode} $reason');
        return PushResult.invalidToken;
      }
      final retryable =
          response.statusCode == 429 || response.statusCode >= 500;
      if (retryable && attempt < 3) {
        await Future.delayed(Duration(seconds: attempt * 2));
        continue;
      }
      print(
        'APNs push failed: ${response.statusCode} '
        '${reason.isEmpty ? responseBody : reason}',
      );
      return PushResult.failed;
    }
  }

  @override
  void close() => _client.close();

  static String? _collapseId(Map<String, String> data) {
    final id = data['notificationId'] ?? data['callId'];
    if (id == null || id.isEmpty) return null;
    final bytes = utf8.encode(id);
    if (bytes.length <= 64) return id;
    return utf8.decode(bytes.sublist(0, 64), allowMalformed: true);
  }

  static String _reason(String body) {
    try {
      final json = jsonDecode(body);
      if (json is Map && json['reason'] is String) return json['reason'];
    } catch (_) {}
    return '';
  }
}

/// Turns the relay's string data into an APNs alert payload.
Map<String, Object> apnsPayload(Map<String, String> data) {
  final title = data['talkgroupName']?.isNotEmpty == true
      ? data['talkgroupName']!
      : 'Clearcut';
  final body = data['text']?.isNotEmpty == true
      ? data['text']!
      : (data['type'] == 'test' ? 'Test notification' : 'New call');
  return {
    'aps': {
      'alert': {'title': title, 'body': body},
      'sound': 'default',
      if (data['systemId']?.isNotEmpty == true) 'thread-id': data['systemId']!,
    },
    for (final entry in data.entries)
      if (entry.key != 'text' && entry.key != 'talkgroupName')
        entry.key: entry.value,
  };
}
