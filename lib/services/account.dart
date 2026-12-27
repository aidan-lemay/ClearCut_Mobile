import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clearcut_mobile/services/aliases.dart';
import 'package:clearcut_mobile/services/api.dart';
import 'package:http/http.dart' as http;

/// Where the Clearcut companion (the web app) runs. Accounts and favorites are
/// shared with it. Override at build time with:
/// `--dart-define=COMPANION_BASE_URL=https://example.com`
const companionBaseUrl = String.fromEnvironment(
  'COMPANION_BASE_URL',
  defaultValue: aliasBaseUrl,
);

const _sessionCookie = 'clearcut_session';
const _maxFavorites = 200;
const _maxTalkgroups = 100;
final _systemId = RegExp(r'^[A-Za-z0-9._-]{1,100}$');

/// A problem talking to the companion. [message] is written for the user.
class AccountException implements Exception {
  final String message;
  AccountException(this.message);

  @override
  String toString() => message;
}

class AccountUser {
  final String id;
  final String username;
  const AccountUser({required this.id, required this.username});
}

class AccountAuth {
  final String token;
  final AccountUser user;
  const AccountAuth({required this.token, required this.user});
}

/// The same key the web app uses for a favorite: system ID plus its sorted
/// talkgroup IDs.
String favoriteKey(String systemId, List<dynamic> talkgroups) {
  final ids = [
    for (final tg in talkgroups)
      if (tg is Map && tg['id'] is int) tg['id'] as int
  ]..sort();
  return '$systemId:${ids.toSet().join(',')}';
}

/// Checks and normalizes favorites returned by the companion, mirroring the
/// server's rules. Only the fields favorites need are kept.
List<Map<String, dynamic>> normalizeAccountFavorites(dynamic value) {
  if (value is! List) {
    throw AccountException('Your account favorites are damaged.');
  }
  if (value.length > _maxFavorites) {
    throw AccountException('Keep at most $_maxFavorites favorites.');
  }
  final seen = <String>{};
  final favorites = <Map<String, dynamic>>[];
  for (final favorite in value) {
    if (favorite is! Map ||
        favorite['systemId'] is! String ||
        !_systemId.hasMatch(favorite['systemId'] as String) ||
        favorite['talkgroups'] is! List ||
        (favorite['talkgroups'] as List).isEmpty ||
        (favorite['talkgroups'] as List).length > _maxTalkgroups) {
      throw AccountException('Your account favorites are damaged.');
    }
    var customName = '';
    if (favorite['name'] != null) {
      if (favorite['name'] is! String) {
        throw AccountException('Your account favorites are damaged.');
      }
      customName = (favorite['name'] as String).trim();
      if (customName.length > 200) customName = customName.substring(0, 200);
    }
    final ids = <int>{};
    final talkgroups = <Map<String, dynamic>>[];
    for (final tg in favorite['talkgroups'] as List) {
      if (tg is! Map || tg['id'] is! int) {
        throw AccountException('Your account favorites are damaged.');
      }
      final id = tg['id'] as int;
      if (!ids.add(id)) continue;
      var name = tg['name'] is String ? (tg['name'] as String).trim() : '';
      if (name.isEmpty) name = 'Talkgroup $id';
      if (name.length > 200) name = name.substring(0, 200);
      talkgroups.add({'id': id, 'name': name});
    }
    if (talkgroups.isEmpty) {
      throw AccountException('Your account favorites are damaged.');
    }
    final systemId = favorite['systemId'] as String;
    if (!seen.add(favoriteKey(systemId, talkgroups))) continue;
    favorites.add({
      'systemId': systemId,
      if (customName.isNotEmpty) 'name': customName,
      'talkgroups': talkgroups,
    });
  }
  return favorites;
}

/// Talks to the companion's account and favorites API. The session is the
/// same HttpOnly cookie the web app uses; the phone stores its value and sends
/// it as a Cookie header.
class AccountClient {
  AccountClient._();

  static String get _root {
    final text = companionBaseUrl.trim();
    return text.endsWith('/') ? text.substring(0, text.length - 1) : text;
  }

  /// The companion's host name, for messages.
  static String get host => Uri.tryParse(_root)?.host ?? _root;

  static Future<({Map<String, dynamic> json, http.Response response})>
      _request(String method, String path,
          {Map<String, dynamic>? body, String? token}) async {
    final request = http.Request(method, Uri.parse('$_root$path'));
    request.headers['Accept'] = 'application/json';
    if (token != null) request.headers['Cookie'] = '$_sessionCookie=$token';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }

    final client = http.Client();
    final http.Response response;
    try {
      response = await http.Response.fromStream(
          await client.send(request).timeout(apiTimeout));
    } on TimeoutException {
      throw AccountException("The companion at $host didn't answer in time.");
    } on HandshakeException {
      throw AccountException(
          "Couldn't make a secure connection to $host.");
    } catch (error) {
      throw AccountException("Couldn't reach the companion at $host.");
    } finally {
      client.close();
    }

    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      decoded = null;
    }
    if (decoded is! Map<String, dynamic>) {
      if (response.statusCode >= 400) {
        throw AccountException(
            'The companion returned an error (${response.statusCode}).');
      }
      throw AccountException("That address doesn't look like the Clearcut "
          'companion (it returned ${response.statusCode}).');
    }
    if (response.statusCode >= 400) {
      throw AccountException(decoded['error'] is String
          ? decoded['error'] as String
          : 'The companion returned an error (${response.statusCode}).');
    }
    return (json: decoded, response: response);
  }

  static String _cookieToken(http.Response response) {
    final raw =
        response.headers['set-cookie'] ?? response.headers['Set-Cookie'];
    if (raw == null) {
      throw AccountException('The companion did not start a session.');
    }
    final match =
        RegExp('$_sessionCookie=([^;,\\s]+)').firstMatch(raw);
    final token = match?.group(1) ?? '';
    if (token.isEmpty) {
      throw AccountException('The companion did not start a session.');
    }
    return token;
  }

  static AccountUser _userFrom(dynamic value) {
    if (value is! Map || value['username'] is! String) {
      throw AccountException('The companion returned an unexpected account.');
    }
    final id = value['id'];
    return AccountUser(
      id: id is String ? id : id?.toString() ?? '',
      username: value['username'] as String,
    );
  }

  static Future<AccountAuth> signIn(String username, String password,
      {required bool create}) async {
    final result = await _request(
        'POST', create ? '/api/auth/register' : '/api/auth/login',
        body: {'username': username, 'password': password});
    return AccountAuth(
      token: _cookieToken(result.response),
      user: _userFrom(result.json['user']),
    );
  }

  static Future<void> signOut(String token) async {
    await _request('POST', '/api/auth/logout', token: token);
  }

  /// The signed-in user for [token], or null if the session has expired.
  static Future<AccountUser?> currentUser(String token) async {
    final result = await _request('GET', '/api/auth/me', token: token);
    final user = result.json['user'];
    return user == null ? null : _userFrom(user);
  }

  static Future<List<Map<String, dynamic>>> getFavorites(String token) async {
    final result = await _request('GET', '/api/favorites', token: token);
    return normalizeAccountFavorites(result.json['favorites']);
  }

  static Future<List<Map<String, dynamic>>> putFavorites(
      String token, List<Map<String, dynamic>> favorites) async {
    final result = await _request('PUT', '/api/favorites',
        token: token, body: {'favorites': favorites});
    return normalizeAccountFavorites(result.json['favorites'] ?? favorites);
  }
}
