import 'package:clearcut_relay/relay.dart';
import 'package:test/test.dart';

class RecordingPush extends PushSender {
  final String name;
  final sent = <String>[];

  RecordingPush(this.name);

  @override
  String get kind => name;

  @override
  Future<PushResult> send(
    String token,
    Map<String, String> data, {
    String platform = 'android',
    String environment = 'production',
  }) async {
    sent.add('$platform:$environment');
    return PushResult.sent;
  }
}

void main() {
  test('APNs payload carries the alert and call data', () {
    final payload = apnsPayload({
      'type': 'transcript',
      'systemId': 'us-ny-monroe',
      'talkgroupId': '1970',
      'talkgroupName': 'Monroe Fire',
      'text': 'Engine four responding',
      'callId': 'call-1',
      'notificationId': 'call-1',
    });

    expect(payload['aps'], {
      'alert': {'title': 'Monroe Fire', 'body': 'Engine four responding'},
      'sound': 'default',
      'thread-id': 'us-ny-monroe',
    });
    expect(payload['systemId'], 'us-ny-monroe');
    expect(payload['talkgroupId'], '1970');
    expect(payload['callId'], 'call-1');
  });

  test('APNs payload has a body for calls and tests without text', () {
    expect((apnsPayload({'type': 'call'})['aps'] as Map)['alert'], {
      'title': 'Clearcut',
      'body': 'New call',
    });
    expect((apnsPayload({'type': 'test'})['aps'] as Map)['alert'], {
      'title': 'Clearcut',
      'body': 'Test notification',
    });
  });

  test('the multi sender routes Android and iOS separately', () async {
    final android = RecordingPush('fcm');
    final ios = RecordingPush('apns');
    final push = MultiPushSender(android: android, ios: ios);

    expect(push.kind, 'fcm+apns');
    await push.send('a', const {}, platform: 'android');
    await push.send('i', const {}, platform: 'ios', environment: 'sandbox');

    expect(android.sent, ['android:production']);
    expect(ios.sent, ['ios:sandbox']);
  });

  test('missing senders are logged rather than silently dropped', () async {
    final push = MultiPushSender();
    expect(push.kind, 'log');
    expect(
      await push.send('token', const {}, platform: 'ios'),
      PushResult.sent,
    );
  });
}
