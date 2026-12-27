import 'dart:async';
import 'dart:convert';

import 'package:clearcut_mobile/main.dart';
import 'package:clearcut_mobile/pages/advancedsearch_page.dart';
import 'package:clearcut_mobile/pages/call_card.dart';
import 'package:clearcut_mobile/pages/favorites_page.dart';
import 'package:clearcut_mobile/pages/info_page.dart';
import 'package:clearcut_mobile/pages/listener_page.dart';
import 'package:clearcut_mobile/pages/notification_settings.dart';
import 'package:clearcut_mobile/pages/settings_page.dart';
import 'package:clearcut_mobile/pages/systems_page.dart';
import 'package:clearcut_mobile/services/account.dart';
import 'package:clearcut_mobile/services/audio_files.dart';
import 'package:clearcut_mobile/services/backup.dart';
import 'package:clearcut_mobile/services/alert_notifications.dart';
import 'package:clearcut_mobile/services/call_utils.dart';
import 'package:clearcut_mobile/services/notifications.dart';
import 'package:clearcut_mobile/services/start_page.dart';
import 'package:clearcut_mobile/services/sse_service.dart';
import 'package:clearcut_mobile/services/theme_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:clearcut_mobile/services/transcript_corrections.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> call(String id, int start, {Object? transcript}) => {
      'id': id,
      'talkgroup': 1,
      'startTime': start,
      'endTime': start + 2,
      'audioFile': 'audio/sys/1/$id.m4a',
      'transcript': transcript,
    };

Map<String, dynamic> talkgroup(int id, String name) => {
      'id': id,
      'name': name,
      'description': '$name description',
      'transcribe': true,
      'lastSeen': 1760000000,
    };

/// A fake API. Counts requests per path, and leaves the stream open until the
/// test closes it.
class FakeApi {
  final requests = <String, int>{};
  final calls = <http.Request>[];
  var systems = <Map<String, dynamic>>[
    {'id': 'sys', 'name': 'Test System'},
  ];
  var talkgroups = [talkgroup(1, 'Dispatch'), talkgroup(2, 'Fire')];
  // Talkgroups for particular systems; others get [talkgroups].
  final talkgroupsBySystem = <String, List<Map<String, dynamic>>>{};
  final talkgroupSystems = <String?>[];
  final aliasesBySystem = <String, Map<String, String>>{};
  List<Map<String, dynamic>> latestCalls = [];
  // Handed out one per before_ts request, then empty: the end of history.
  List<List<Map<String, dynamic>>> olderPages = [];
  // Handed out one per after_ts request (the advanced search), then empty.
  List<List<Map<String, dynamic>>> rangePages = [];
  bool failCalls = false;
  bool failOlderCalls = false;
  bool audioMissing = false;
  final correctionRequests = <http.Request>[];
  int correctionStatus = 200;
  String correctionError = 'Too many corrections. Try again later.';
  final streams = <StreamController<List<int>>>[];

  // A relay at relay.test.
  String relayKey = 'good-key';
  String relayPush = 'fcm';
  bool relayDown = false;
  final relayRequests = <http.Request>[];

  // Companion accounts at the configured companion host.
  final companionRequests = <http.Request>[];
  final accounts = <String, String>{};
  final accountFavorites = <String, List<Map<String, dynamic>>>{};
  final _sessions = <String, String>{};
  int _nextSession = 0;
  bool accountRegistration = true;

  String createSession(String username) {
    final token = 'session-${++_nextSession}';
    _sessions[token] = username;
    return token;
  }

  static http.StreamedResponse _json(Object? body,
      {int status = 200, Map<String, String>? headers}) {
    return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))), status,
        headers: headers ?? const {});
  }

  http.StreamedResponse _companion(http.Request request) {
    final path = request.url.path;
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    final cookieHeader =
        request.headers['Cookie'] ?? request.headers['cookie'];
    final match = cookieHeader == null
        ? null
        : RegExp(r'clearcut_session=([^;]+)').firstMatch(cookieHeader);
    final token = match?.group(1);
    final username = token == null ? null : _sessions[token];

    if (request.method == 'GET' && path == '/api/auth/me') {
      return _json({
        'user': username == null
            ? null
            : {'id': 'user-$username', 'username': username}
      });
    }
    if (request.method == 'POST' &&
        (path == '/api/auth/login' || path == '/api/auth/register')) {
      final name = body is Map ? body['username'] : null;
      final password = body is Map ? body['password'] : null;
      if (name is! String || password is! String) {
        return _json({'error': 'Enter a username.'}, status: 400);
      }
      if (path.endsWith('/register')) {
        if (!accountRegistration) {
          return _json({'error': 'Creating accounts is turned off.'},
              status: 403);
        }
        if (accounts.containsKey(name)) {
          return _json({'error': 'That username is taken.'}, status: 409);
        }
        accounts[name] = password;
        accountFavorites[name] = [];
      } else if (accounts[name] != password) {
        return _json({'error': 'Wrong username or password.'}, status: 401);
      }
      final newToken = createSession(name);
      return _json({
        'user': {'id': 'user-$name', 'username': name}
      }, headers: {
        'set-cookie': 'clearcut_session=$newToken; Path=/; HttpOnly; '
            'SameSite=Lax; Max-Age=2592000'
      });
    }
    if (request.method == 'POST' && path == '/api/auth/logout') {
      if (token != null) _sessions.remove(token);
      return _json({'ok': true});
    }
    if (path == '/api/favorites') {
      if (username == null) {
        return _json({'error': 'Sign in to use account favorites.'},
            status: 401);
      }
      if (request.method == 'GET') {
        return _json({'favorites': accountFavorites[username] ?? []});
      }
      if (request.method == 'PUT') {
        final raw = body is Map ? body['favorites'] : null;
        final list = raw is List
            ? [for (final f in raw) Map<String, dynamic>.from(f as Map)]
            : <Map<String, dynamic>>[];
        accountFavorites[username] = list;
        return _json({'ok': true, 'favorites': list});
      }
    }
    return _json({'error': 'Not found.'}, status: 404);
  }

  List<Map<String, dynamic>> get relayPuts => [
        for (final request in relayRequests)
          if (request.method == 'PUT') jsonDecode(request.body)
      ];

  void send(Map<String, dynamic> event) {
    streams.last.add(utf8.encode('data:${jsonEncode(event)}\n\n'));
  }

  late final client = MockClient.streaming((request, _) async {
    final path = request.url.path;
    if (request.url.host == Uri.parse(companionBaseUrl).host &&
        (path.startsWith('/api/auth/') || path == '/api/favorites')) {
      companionRequests.add(request as http.Request);
      return _companion(request);
    }
    if (request.url.host == 'audio.clearcutradio.app') {
      return http.StreamedResponse(
          Stream.value(audioMissing ? <int>[] : [1, 2, 3]),
          audioMissing ? 404 : 200);
    }
    if (request.url.host == 'relay.test' && path == '/v1/corrections') {
      if (relayDown) throw http.ClientException('Connection refused');
      final sent = request as http.Request;
      correctionRequests.add(sent);
      final body = correctionStatus == 200
          ? {'ok': true, 'id': 'c${correctionRequests.length}'}
          : {'error': correctionError};
      return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(body))), correctionStatus);
    }
    if (request.url.host == 'relay.test') {
      if (relayDown) throw http.ClientException('Connection refused');
      relayRequests.add(request as http.Request);
      final authorized =
          request.headers['Authorization'] == 'Bearer $relayKey';
      final body = !authorized
          ? {'error': 'Missing or unknown access key.'}
          : path == '/v1/status'
              ? {
                  'ok': true,
                  'apiVersion': 1,
                  'keyName': 'aidan',
                  'push': relayPush,
                }
              : {'ok': true};
      return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode(body))), authorized ? 200 : 401);
    }
    requests[path] = (requests[path] ?? 0) + 1;
    if (path.endsWith('/stream')) {
      final controller = StreamController<List<int>>();
      streams.add(controller);
      return http.StreamedResponse(controller.stream, 200);
    }

    Object? body;
    var status = 200;
    if (path.endsWith('/aliases')) {
      final system = request.url.queryParameters['system'] ?? '';
      body = {
        'system': system,
        'aliases': aliasesBySystem[system] ?? {},
      };
    } else if (path.endsWith('/systems')) {
      body = systems;
    } else if (path.endsWith('/talkgroups')) {
      final system = request.url.queryParameters['system'];
      talkgroupSystems.add(system);
      body = talkgroupsBySystem[system] ?? talkgroups;
    } else if (path.endsWith('/calls')) {
      calls.add(request as http.Request);
      final params = request.url.queryParameters;
      final isOlderPage = params.containsKey('before_ts');
      if (failCalls || (failOlderCalls && isOlderPage)) status = 500;
      if (params.containsKey('after_ts')) {
        body = rangePages.isEmpty ? [] : rangePages.removeAt(0);
      } else if (isOlderPage) {
        body = olderPages.isEmpty ? [] : olderPages.removeAt(0);
      } else {
        body = latestCalls;
      }
    }
    return http.StreamedResponse(
        Stream.value(utf8.encode(jsonEncode(body))), status);
  });
}

class FakeBackupFiles implements BackupFiles {
  final saved = <String, String>{};
  String? toOpen;

  @override
  Future<bool> save(String fileName, String contents) async {
    saved[fileName] = contents;
    return true;
  }

  @override
  Future<String?> open() async => toOpen;
}

class FakeAudioFiles implements AudioFiles {
  final saved = <String, List<int>>{};
  final types = <String, String>{};

  @override
  Future<bool> save(String fileName, Uint8List bytes, String mimeType) async {
    saved[fileName] = bytes;
    types[fileName] = mimeType;
    return true;
  }
}

class FakePush extends PushService {
  @override
  bool available = true;
  String? token = 'push-token';
  int permissionRequests = 0;
  final messages = StreamController<Map<String, String>>.broadcast();
  final refreshes = StreamController<String>.broadcast();

  @override
  Future<String?> getToken() async => token;
  @override
  Stream<String> get onTokenRefresh => refreshes.stream;
  @override
  Stream<Map<String, String>> get onMessage => messages.stream;
  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return true;
  }
}

AlertRule alertRule({
  String name = 'Fires',
  AlertMode mode = AlertMode.keywords,
  List<String> keywords = const ['fire'],
  bool keywordRegex = false,
  List<AlertSource> sources = const [],
}) =>
    AlertRule(
      name: name,
      systemId: 'sys',
      systemName: 'Test System',
      talkgroups: [
        {'id': 1, 'name': 'Dispatch'}
      ],
      mode: mode,
      keywords: keywords,
      keywordRegex: keywordRegex,
      sources: sources,
    );

Map<String, dynamic> favoriteOf(int id) => {
      'systemId': 'sys',
      'talkgroups': [talkgroup(id, 'TG$id')]
    };

List<dynamic> favoriteIds(List<Map<String, dynamic>> favorites) =>
    favorites.map((f) => f['talkgroups'][0]['id']).toList();

/// The Settings page is long, so its tests use a tall screen to keep
/// everything built and tappable without scrolling.
void useTallScreen(WidgetTester tester) {
  tester.view.physicalSize = Size(800, 4000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('backup files', () {
    test('favorites keep their order through a round trip', () {
      final favorites = [
        favoriteOf(3)..['name'] = 'Monroe Fire',
        favoriteOf(1),
        favoriteOf(2),
      ];
      final parsed = parseFavoritesBackup(exportFavorites(favorites));
      expect(favoriteIds(parsed), [3, 1, 2]);
      expect(parsed.first['name'], 'Monroe Fire');
      expect(parsed[1].containsKey('name'), isFalse);
      expect(parsed.first['talkgroups'][0]['name'], 'TG3');
    });

    test('a blank custom favorite name is dropped when importing', () {
      final blank = jsonDecode(exportFavorites([
        favoriteOf(1)..['name'] = '   '
      ]));
      final parsed =
          parseFavoritesBackup(jsonEncode(blank));
      expect(parsed.single.containsKey('name'), isFalse);
    });

    test('settings keep hidden systems through a round trip', () {
      final parsed = parseSettingsBackup(exportSettings(hiddenSystems: [
        {'id': 'county-fire', 'name': 'County Fire'},
        {'id': 'other', 'name': ''},
      ]));
      expect(parsed.hiddenSystems.map((s) => s['id']), ['county-fire', 'other']);
      expect(parsed.hiddenSystems.first['name'], 'County Fire');
    });

    test('bad files are refused with a reason', () {
      Matcher refusedWith(String text) => throwsA(isA<BackupException>()
          .having((e) => e.message, 'message', contains(text)));

      expect(() => parseFavoritesBackup('not json'),
          refusedWith("isn't a Clearcut Mobile backup"));
      expect(() => parseFavoritesBackup('{"favorites": []}'),
          refusedWith("isn't a Clearcut Mobile backup"));
      expect(() => parseFavoritesBackup(exportSettings(hiddenSystems: [])),
          refusedWith('Import Settings'));
      expect(() => parseSettingsBackup(exportFavorites([])),
          refusedWith('Import Favorites'));

      final newer = jsonDecode(exportFavorites([])) as Map<String, dynamic>;
      newer['version'] = backupVersion + 1;
      expect(() => parseFavoritesBackup(jsonEncode(newer)),
          refusedWith('newer version'));

      final damaged = jsonDecode(exportFavorites([favoriteOf(1)]));
      damaged['favorites'][0]['talkgroups'] = [];
      expect(() => parseFavoritesBackup(jsonEncode(damaged)),
          refusedWith('damaged'));

      expect(
          () => parseSettingsBackup(exportSettings(hiddenSystems: [
                {'id': 'a/b?c', 'name': ''}
              ])),
          refusedWith('damaged'));

      // System IDs end up in request URLs, so odd ones are refused.
      final sneaky = jsonDecode(exportFavorites([favoriteOf(1)]));
      sneaky['favorites'][0]['systemId'] = 'sys&talkgroup=1';
      expect(() => parseFavoritesBackup(jsonEncode(sneaky)),
          refusedWith('damaged'));
      expect(
          () => parseSettingsBackup(exportSettings(hiddenSystems: [], notifications: {
                'rules': [
                  {...alertRule().toJson(), 'systemId': '../x'}
                ]
              })),
          refusedWith('damaged'));
    });
  });

  group('alert rules backup', () {
    test('rules round trip on their own, and other files say where to go',
        () {
      final parsed = parseAlertRulesBackup(exportAlertRules([alertRule()]));
      expect(parsed.single.name, 'Fires');
      expect(parsed.single.keywords, ['fire']);

      Matcher refusedWith(String text) => throwsA(isA<BackupException>()
          .having((e) => e.message, 'message', contains(text)));
      expect(() => parseAlertRulesBackup(exportSettings(hiddenSystems: [])),
          refusedWith('Use Import Settings'));
      expect(() => parseSettingsBackup(exportAlertRules([])),
          refusedWith('Use Import Alert Rules'));
      expect(() => parseFavoritesBackup(exportAlertRules([])),
          refusedWith('Use Import Alert Rules'));

      final damaged = jsonDecode(exportAlertRules([alertRule()]));
      damaged['rules'][0]['systemId'] = '../x';
      expect(() => parseAlertRulesBackup(jsonEncode(damaged)),
          refusedWith('damaged'));
    });
  });

  group('start page', () {
    test('survives a restart', () async {
      await StartPage.talkgroups('sys', 'Test System',
          [talkgroup(1, 'Dispatch'), talkgroup(2, 'Fire')]).save();
      final loaded = await StartPage.load();
      expect(loaded.kind, StartPageKind.talkgroups);
      expect(loaded.talkgroups.map((tg) => tg['id']), [1, 2]);
      expect(loaded.description, 'Dispatch, Fire (Test System)');

      final system =
          StartPage.fromJson(StartPage.system('sys', 'Test System').toJson());
      expect(system.kind, StartPageKind.system);
      expect(system.description, 'Test System');
    });

    test('a damaged setting opens on Systems', () {
      for (final bad in [
        null,
        'favorites',
        {'kind': 'nope'},
        {'kind': 'system', 'systemId': 'a/b'},
        {'kind': 'talkgroups', 'systemId': 'sys', 'talkgroups': []},
        {
          'kind': 'talkgroups',
          'systemId': 'sys',
          'talkgroups': [
            {'id': 'one'}
          ]
        },
      ]) {
        expect(StartPage.fromJson(bad).kind, StartPageKind.systems,
            reason: '$bad');
      }
    });
  });

  group('call actions', () {
    test('downloaded audio keeps its file name and gets a matching type', () {
      expect(audioFileName('audio/sys/1/123-4.m4a'), '123-4.m4a');
      expect(audioMimeType('123-4.m4a'), 'audio/mp4');
      expect(audioMimeType('x.MP3'), 'audio/mpeg');
      expect(audioMimeType('noextension'), 'application/octet-stream');
    });

    test('a second correction to a call replaces the first', () async {
      TranscriptCorrection fix(String id, String text) => TranscriptCorrection(
            callId: id,
            systemId: 'sys',
            talkgroupId: 1,
            audioFile: 'audio/sys/1/$id.m4a',
            original: 'old',
            corrected: text,
          );
      await TranscriptCorrections.add(fix('a', 'first'));
      await TranscriptCorrections.add(fix('b', 'other'));
      await TranscriptCorrections.add(fix('a', 'second'));
      final pending = await TranscriptCorrections.pending();
      expect(pending.map((c) => '${c.callId}:${c.corrected}'),
          ['b:other', 'a:second']);
      expect(pending.last.original, 'old');
      expect(pending.last.talkgroupId, 1);
    });

    group('sending', () {
      setUp(() => TranscriptCorrections.url = 'https://relay.test/v1/corrections');
      tearDown(() => TranscriptCorrections.url = correctionsUrl);

      TranscriptCorrection fix(String id) => TranscriptCorrection(
            callId: id,
            systemId: 'sys',
            talkgroupId: 1,
            audioFile: 'audio/sys/1/$id.m4a',
            original: 'old',
            corrected: 'new $id',
          );

      test('waits while offline or limited, then goes in order', () async {
        final api = FakeApi()..relayDown = true;
        await http.runWithClient(() async {
          expect((await TranscriptCorrections.submit(fix('a'))).isQueued,
              isTrue);
          api
            ..relayDown = false
            ..correctionStatus = 429;
          expect((await TranscriptCorrections.submit(fix('b'))).isQueued,
              isTrue);
          // Stopped at the first one, so the second wasn't tried.
          expect(api.correctionRequests, hasLength(1));
          expect(await TranscriptCorrections.pending(), hasLength(2));

          api.correctionStatus = 200;
          await TranscriptCorrections.sendPending();
          expect(await TranscriptCorrections.pending(), isEmpty);
          expect(
              api.correctionRequests
                  .skip(1)
                  .map((r) => jsonDecode(r.body)['callId']),
              ['a', 'b']);
          // The same install ID every time.
          expect(
              api.correctionRequests
                  .map((r) => jsonDecode(r.body)['installId'])
                  .toSet(),
              hasLength(1));
        }, () => api.client);
      });

      test('one the relay refuses is dropped with its reason', () async {
        final api = FakeApi()
          ..correctionStatus = 400
          ..correctionError = "Corrections can't contain links.";
        await http.runWithClient(() async {
          final outcome = await TranscriptCorrections.submit(fix('a'));
          expect(outcome.rejection, "Corrections can't contain links.");
          expect(await TranscriptCorrections.pending(), isEmpty);
        }, () => api.client);
      });

      test('nothing is sent until there is somewhere to send it', () async {
        TranscriptCorrections.url = '';
        final api = FakeApi();
        await http.runWithClient(() async {
          expect((await TranscriptCorrections.submit(fix('a'))).isQueued,
              isTrue);
          expect(api.correctionRequests, isEmpty);
          expect(await TranscriptCorrections.pending(), hasLength(1));
        }, () => api.client);
      });
    });
  });

  group('hidden systems', () {
    test('are listed after fetched systems, once, and survive a restart',
        () async {
      await http.runWithClient(() async {
        final state = MyAppState();
        await pumpEventQueue();
        state.addHiddenSystem('county-fire');
        state.addHiddenSystem('sys'); // Later added to the public list.
        state.updateHiddenSystem('county-fire', 'county-fire', 'County Fire');
        expect(state.allSystems.map((s) => s['id']), ['sys', 'county-fire']);
        expect(state.allSystems.last['name'], 'County Fire');
        expect(state.allSystems.last['hidden'], isTrue);
        await pumpEventQueue();

        final restarted = MyAppState();
        await pumpEventQueue();
        expect(restarted.hiddenSystems.map((s) => s['id']), ['county-fire', 'sys']);

        restarted.removeHiddenSystem('county-fire');
        expect(restarted.allSystems.map((s) => s['id']), ['sys']);
      }, () => FakeApi().client);
    });
  });

  test('imported favorites are added in order, or replace the current ones',
      () async {
    await http.runWithClient(() async {
      final state = MyAppState();
      await pumpEventQueue();
      state.addFavorite('sys', [talkgroup(1, 'TG1')]);

      final added = state.importFavorites(
          [favoriteOf(3), favoriteOf(1), favoriteOf(2)],
          replace: false);
      expect(added, 2);
      expect(favoriteIds(state.favorites), [1, 3, 2]);

      state.importFavorites([favoriteOf(2), favoriteOf(4)], replace: true);
      expect(favoriteIds(state.favorites), [2, 4]);
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      expect(favoriteIds(List<Map<String, dynamic>>.from(
              jsonDecode(prefs.getString('favorites')!))),
          [2, 4]);
    }, () => FakeApi().client);
  });

  group('call helpers', () {
    test('flattens transcript objects, null, and missing text', () {
      expect(
          normalizeCall(call('1', 1, transcript: {'text': 'hi'}))['transcript'],
          'hi');
      expect(normalizeCall(call('1', 1))['transcript'], '');
      expect(normalizeCall(call('1', 1, transcript: {}))['transcript'], '');
    });

    test('source labels are sorted, deduplicated, and never use ID 0', () {
      final labels = callSourceLabels({
        ...call('a', 10),
        'sourceList': [
          {'source': 0, 'otaAlias': null, 'position': 0},
          {'source': 2271217, 'otaAlias': 'AMR17', 'position': 2.2},
          {'source': 0, 'otaAlias': 'GATE_DO', 'position': 1.0},
          {'source': 2271217, 'otaAlias': null, 'position': 0.5},
          {'source': 1014706, 'otaAlias': null, 'position': 3.0},
        ],
      });
      expect(labels, [
        'AMR17 (ID 2271217)',
        'GATE_DO',
        'ID 1014706',
      ]);
      expect(callSourceLabels({}), isEmpty);
    });

    test('merging dedupes by id and sorts newest first', () {
      final merged = mergeCalls(
        [normalizeCall(call('a', 10))],
        [call('b', 20), call('a', 10)],
      );
      expect(merged.map((c) => c['id']), ['b', 'a']);
    });

    test('merging keeps a transcript the incoming copy lacks', () {
      final merged = mergeCalls(
        [normalizeCall(call('a', 10, transcript: {'text': 'kept'}))],
        [call('a', 10)],
      );
      expect(merged.single['transcript'], 'kept');
    });

    test('merging drops calls named in replacesCallIds', () {
      final merged = mergeCalls(
        [normalizeCall(call('old', 10))],
        [
          {
            ...call('new', 10),
            'replacesCallIds': ['old']
          }
        ],
      );
      expect(merged.map((c) => c['id']), ['new']);
    });

    test('audio URL drops the audio/ prefix', () {
      expect(audioUrlFor('audio/sys/1/a.m4a'),
          'https://audio.clearcutradio.app/sys/1/a.m4a');
    });

    test('timestamps are zero-padded', () {
      final time = DateTime(2026, 11, 2, 9, 5, 3);
      expect(formatTimestamp(time.millisecondsSinceEpoch ~/ 1000),
          '11/2/2026 09:05:03');
    });

    test('duration handles zero-length and missing times', () {
      expect(formatDuration(10, 15), '5 Sec');
      expect(formatDuration(10, 10), '<1 Sec');
      expect(formatDuration(10, null), '');
    });
  });

  test('moving favorites uses ReorderableListView indexes and is saved',
      () async {
    await http.runWithClient(() async {
      final state = MyAppState();
      await pumpEventQueue();
      for (final id in [1, 2, 3]) {
        state.addFavorite('sys', [talkgroup(id, 'TG$id')]);
      }
      List<dynamic> order() =>
          state.favorites.map((f) => f['talkgroups'][0]['id']).toList();

      state.moveFavorite(0, 3); // First item to the very end.
      expect(order(), [2, 3, 1]);
      state.moveFavorite(2, 0); // Last item back to the top.
      expect(order(), [1, 2, 3]);

      state.moveFavorite(0, 2);
      await pumpEventQueue();
      final prefs = await SharedPreferences.getInstance();
      final saved = jsonDecode(prefs.getString('favorites')!) as List;
      expect(saved.map((f) => f['talkgroups'][0]['id']), [2, 1, 3]);
    }, () => FakeApi().client);
  });

  testWidgets('call card lists each source on its own line', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CallCard(
          call: {
            ...call('a', 10, transcript: 'Engine 12 responding.'),
            'sourceList': [
              {'source': 2271217, 'otaAlias': 'AMR17', 'position': 0},
              {'source': 0, 'otaAlias': 'GATE_DO', 'position': 1},
              {'source': 1014706, 'otaAlias': null, 'position': 2},
              {'source': 0, 'otaAlias': null, 'position': 3},
            ],
          },
          talkgroupName: 'Dispatch',
          onPlay: () {},
          onTranscribe: () {},
          onLongPress: () {},
        ),
      ),
    ));

    final amr = find.text('AMR17 (ID 2271217)');
    final gate = find.text('GATE_DO');
    final id = find.text('ID 1014706');
    expect(amr, findsOneWidget);
    expect(gate, findsOneWidget);
    expect(id, findsOneWidget);
    expect(find.textContaining('ID 0'), findsNothing);
    expect(tester.getTopLeft(amr).dy, lessThan(tester.getTopLeft(gate).dy));
    expect(tester.getTopLeft(gate).dy, lessThan(tester.getTopLeft(id).dy));
  });

  group('SSE parsing', () {
    Future<List<Map<String, dynamic>>> parse(List<String> lines) =>
        parseSseEvents(Stream.fromIterable(lines)).toList();

    test('decodes events', () async {
      expect(await parse(['data:{"a":1}', '', 'data: {"b":2}', '']), [
        {'a': 1},
        {'b': 2},
      ]);
    });

    test('skips keepalives, comments, and malformed events', () async {
      expect(
          await parse([
            ':keepalive',
            '',
            '',
            'data:not json',
            '',
            'data:[1]',
            '',
            'data:{"ok":true}',
            '',
          ]),
          [
            {'ok': true}
          ]);
    });
  });

  group('SSE service', () {
    test('reconnects and reports it after the server closes the stream',
        () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final events = <Map<String, dynamic>>[];
        var reconnects = 0;
        final service = SSEService(
          systemName: 'sys',
          talkgroupIds: [1],
          onEvent: events.add,
          onReconnected: () => reconnects++,
        );

        service.start();
        await pumpEventQueue();
        expect(api.streams, hasLength(1));
        expect(reconnects, 0);

        api.send({'a': 1});
        await pumpEventQueue();
        expect(events, [
          {'a': 1}
        ]);

        await api.streams.first.close();
        await Future.delayed(Duration(milliseconds: 1200));
        expect(api.streams, hasLength(2));
        expect(reconnects, 1);

        service.stop();
      }, () => api.client);
    });

    test('replaces a stream that goes silent', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final service = SSEService(
          systemName: 'sys',
          talkgroupIds: [1],
          onEvent: (_) {},
          idleTimeout: Duration(milliseconds: 100),
        );
        service.start();
        await pumpEventQueue();
        expect(api.streams, hasLength(1));

        // The silence times out, then the first retry waits a second.
        await Future.delayed(Duration(milliseconds: 1400));
        expect(api.streams.length, greaterThanOrEqualTo(2));

        service.stop();
      }, () => api.client);
    });

    test('stops for good when stopped', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final service = SSEService(
          systemName: 'sys',
          talkgroupIds: [1],
          onEvent: (_) {},
        );
        service.start();
        await pumpEventQueue();
        service.stop();
        await api.streams.single.close();
        await Future.delayed(Duration(milliseconds: 1200));
        expect(api.streams, hasLength(1));
      }, () => api.client);
    });
  });

  group('favorites', () {
    Future<MyAppState> loadedState() async {
      final state = MyAppState();
      await pumpEventQueue();
      return state;
    }

    test('freshly fetched copies of a talkgroup are not added twice', () async {
      await http.runWithClient(() async {
        final state = await loadedState();
        state.addFavorite('sys', [talkgroup(1, 'A')]);
        state.addFavorite('sys', [talkgroup(1, 'A')]);
        expect(state.favorites, hasLength(1));
        expect(state.isFavorite('sys', [talkgroup(1, 'A')]), isTrue);
        expect(state.isFavorite('other', [talkgroup(1, 'A')]), isFalse);
        expect(state.isFavorite('sys', [talkgroup(2, 'B')]), isFalse);
      }, () => FakeApi().client);
    });

    test('talkgroup order does not matter', () async {
      await http.runWithClient(() async {
        final state = await loadedState();
        state.addFavorite('sys', [talkgroup(1, 'A'), talkgroup(2, 'B')]);
        expect(state.isFavorite('sys', [talkgroup(2, 'B'), talkgroup(1, 'A')]),
            isTrue);
      }, () => FakeApi().client);
    });

    test('survive a restart, and stored duplicates are cleaned up', () async {
      final entry = {
        'systemId': 'sys',
        'talkgroups': [talkgroup(1, 'A')]
      };
      SharedPreferences.setMockInitialValues({
        'favorites': jsonEncode([entry, entry, entry]),
      });
      await http.runWithClient(() async {
        final state = await loadedState();
        expect(state.favorites, hasLength(1));

        final prefs = await SharedPreferences.getInstance();
        expect(jsonDecode(prefs.getString('favorites')!), hasLength(1));

        state.removeFavorite('sys', [talkgroup(1, 'A')]);
        expect(state.favorites, isEmpty);
      }, () => FakeApi().client);
    });
  });

  test('feedback link has a readable subject', () {
    expect(feedbackEmailUri.toString(),
        'mailto:$feedbackEmail?subject=Clearcut%20Mobile%20Feedback%20Request');
  });

  testWidgets('the Info page links to the privacy policy', (tester) async {
    expect(privacyPolicyUri.toString(),
        'https://github.com/aidan-lemay/ClearCut_Mobile/blob/main/PRIVACY.md');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InfoPage())));
    expect(find.widgetWithText(TextButton, 'Privacy Policy'), findsOneWidget);
  });

  testWidgets('the Info page shows the installed version', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'Clearcut Mobile',
      packageName: 'com.aidanlemay.clearcut_mobile',
      version: '2.8.1',
      buildNumber: '3',
      buildSignature: '',
    );
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: InfoPage())));
    await tester.pumpAndSettle();
    expect(find.text('Version 2.8.1+3'), findsOneWidget);
    expect(find.text("What's new"), findsOneWidget);
    expect(find.textContaining('Advanced Search finds'), findsOneWidget);
    expect(find.textContaining('Pressing the Android back button'),
        findsOneWidget);
  });

  group('notifications', () {
    test('relay addresses default to HTTPS and keep a given port and path',
        () {
      expect(relayBaseUri('relay.example.com', null).toString(),
          'https://relay.example.com');
      expect(relayBaseUri(' relay.example.com ', 8443).toString(),
          'https://relay.example.com:8443');
      expect(relayBaseUri('http://192.168.1.5:8080/', null).toString(),
          'http://192.168.1.5:8080');
      expect(relayBaseUri('https://example.com/relay/', null).toString(),
          'https://example.com/relay');
      expect(relayBaseUri('', null), isNull);
      expect(relayBaseUri('ftp://example.com', null), isNull);
    });

    test('keywords are split on commas without blanks or repeats', () {
      expect(parseKeywords('fire, , Fire,shots  fired ,*, mva*'),
          ['fire', 'shots  fired', 'mva*']);
    });

    test('regular expression keywords are one per line', () {
      expect(
        parseKeywords('fire|smoke\n mva\\d+ \n\nfire|smoke', regex: true),
        ['fire|smoke', 'mva\\d+'],
      );
    });

    test('radio filters resolve manual aliases and keep unknown aliases', () {
      final sources = parseAlertSources(
        'AMR17, 2271217, PATCH_1',
        {'2271217': 'AMR17', '1014706': 'Other'},
      );
      expect(sources.map((source) => source.toJson()).toList(), [
        {'id': '2271217', 'alias': 'AMR17'},
        {'alias': 'PATCH_1'},
      ]);
      expect(sources.first.label, 'AMR17 (ID 2271217)');
    });

    test('alert rules keep regex and radio filters through JSON', () {
      final rule = alertRule(
        keywordRegex: true,
        keywords: ['fire|smoke'],
        sources: const [AlertSource(id: '2271217', alias: 'AMR17')],
      );
      final copy = AlertRule.fromJson(jsonDecode(jsonEncode(rule.toJson())));
      expect(copy.keywordRegex, isTrue);
      expect(copy.keywords, ['fire|smoke']);
      expect(copy.sources.single.label, 'AMR17 (ID 2271217)');
      expect(copy.summary,
          'Regex: fire|smoke · Dispatch on Test System · From AMR17 (ID 2271217)');

      final bad = rule.toJson();
      bad['keywords'] = ['('];
      expect(() => AlertRule.fromJson(bad), throwsFormatException);
    });

    test('notification IDs are stable and positive', () {
      expect(stableNotificationId('7525309475746480128'),
          stableNotificationId('7525309475746480128'));
      expect(stableNotificationId('a'), isNot(stableNotificationId('b')));
      expect(stableNotificationId('x' * 50), greaterThanOrEqualTo(0));
    });

    test('pushes read well as notifications', () {
      final call = describeAlert({'type': 'call', 'talkgroupName': 'Dispatch'});
      expect((call.title, call.body), ('Dispatch', 'New call'));

      final match = describeAlert({
        'type': 'transcript',
        'talkgroupName': 'Dispatch',
        'text': 'Structure fire',
        'keywords': 'fire',
        'rules': 'Fires',
      });
      expect(match.body, 'Structure fire');
      expect(match.summary, 'Matched: fire');
      expect(describeAlert({'type': 'transcript', 'rules': 'All'}).summary,
          'All');
    });

    test('a tapped notification leads to its talkgroup and call', () {
      final target = AlertTarget.fromPayload(jsonEncode({
        'systemId': 'sys',
        'talkgroupId': '7',
        'talkgroupName': 'Fire',
        'callId': 'c1',
      }))!;
      expect((target.systemId, target.talkgroupId, target.callId),
          ('sys', 7, 'c1'));
      expect(target.startTime, isNull);
      expect(
          AlertTarget.fromPayload(jsonEncode({
            'systemId': 'sys',
            'talkgroupId': '7',
            'startTime': '1234',
          }))!
              .startTime,
          1234);
      expect(AlertTarget.fromPayload('nope'), isNull);
      expect(AlertTarget.fromPayload(jsonEncode({'systemId': 'sys'})), isNull);
    });

    test('a push goes to the most urgent category of the rules it matched',
        () {
      AndroidNotificationChannel channel(String ruleId, Importance importance,
              {bool bypassDnd = false}) =>
          AndroidNotificationChannel(ruleChannelId(ruleId), ruleId,
              importance: importance, bypassDnd: bypassDnd);
      final channels = [
        channel('quiet', Importance.low),
        channel('loud', Importance.high),
        channel('dnd', Importance.high, bypassDnd: true),
      ];
      expect(pickAlertChannel('quiet', channels)?.name, 'quiet');
      expect(pickAlertChannel('quiet,loud', channels)?.name, 'loud');
      expect(pickAlertChannel('loud,dnd,quiet', channels)?.name, 'dnd');
      // Deleted rules, and pushes from relays that don't send rule IDs.
      expect(pickAlertChannel('gone,quiet', channels)?.name, 'quiet');
      expect(pickAlertChannel('gone', channels), isNull);
      expect(pickAlertChannel(null, channels), isNull);
      expect(ruleChannelId('r/a.b'), 'rule_r_a_b');
    });

    test('rule changes update the notification categories', () async {
      final api = FakeApi();
      final updates = <List<String>>[];
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush(),
            onRulesChanged: (rules) =>
                updates.add([for (final rule in rules) rule.name]));
        await controller.load();
        expect(updates.last, isEmpty);
        final rule = alertRule();
        await controller.saveRule(rule);
        expect(updates.last, ['Fires']);
        await controller.deleteRule(rule.id);
        expect(updates.last, isEmpty);
      }, () => api.client);
    });

    test('a wrong key or address is reported and nothing is saved', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush());
        await controller.load();
        expect(await controller.connect('relay.test', null, 'bad-key'),
            contains("didn't accept this access key"));
        expect(await controller.connect('', null, 'good-key'),
            contains('address'));
        api.relayDown = true;
        expect(await controller.connect('relay.test', 8443, 'good-key'),
            contains("Couldn't reach a relay at relay.test:8443"));
        expect(controller.subscribed, isFalse);
        expect(api.relayPuts, isEmpty);
      }, () => api.client);
    });

    test('connecting registers the phone, and changes keep the relay in sync',
        () async {
      final api = FakeApi();
      final push = FakePush();
      await http.runWithClient(() async {
        final controller = NotificationController(push);
        await controller.load();
        expect(await controller.connect('relay.test', null, 'good-key'), isNull);
        expect(controller.status?.keyName, 'aidan');
        expect(push.permissionRequests, 1);
        expect(api.relayPuts.single['token'], 'push-token');
        expect(api.relayRequests.last.url.path,
            '/v1/devices/${controller.deviceId}');

        final rule = alertRule();
        await controller.saveRule(rule);
        final sent = api.relayPuts.last['rules'].single;
        // The fields the relay reads.
        expect(sent, containsPair('id', rule.id));
        expect(sent, containsPair('mode', 'keywords'));
        expect(sent, containsPair('systemId', 'sys'));
        expect(sent, containsPair('enabled', true));
        expect(sent['keywords'], ['fire']);
        expect(sent['talkgroups'], [
          {'id': 1, 'name': 'Dispatch'}
        ]);

        await controller.pause(Duration(hours: 1));
        expect(controller.isPaused, isTrue);
        expect(api.relayPuts.last['paused'], isTrue);
        expect(api.relayPuts.last['pausedUntil'], isA<int>());
        await controller.resume();
        expect(api.relayPuts.last['paused'], isFalse);

        await controller.saveRule(rule.copyWith(enabled: false));
        expect(api.relayPuts.last['rules'].single['enabled'], isFalse);
        await controller.deleteRule(rule.id);
        expect(api.relayPuts.last['rules'], isEmpty);

        // A new push token is sent along.
        push.token = 'new-token';
        push.refreshes.add('new-token');
        await pumpEventQueue();
        expect(api.relayPuts.last['token'], 'new-token');
      }, () => api.client);
    });

    test('a failed update is shown and can be retried', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush());
        await controller.load();
        await controller.connect('relay.test', null, 'good-key');
        api.relayDown = true;
        await controller.saveRule(alertRule());
        expect(controller.syncError, contains("Couldn't reach"));
        api.relayDown = false;
        expect(await controller.sync(), isNull);
        expect(controller.syncError, isNull);
        expect(api.relayPuts.last['rules'], hasLength(1));
      }, () => api.client);
    });

    test('unsubscribing leaves the relay and stops alerts, even offline',
        () async {
      final api = FakeApi();
      final shown = <Map<String, String>>[];
      await http.runWithClient(() async {
        final push = FakePush();
        final controller =
            NotificationController(push, showAlert: shown.add);
        await controller.load();
        await controller.connect('relay.test', null, 'good-key');
        push.messages.add({'type': 'test'});
        await pumpEventQueue();
        expect(shown, hasLength(1));

        api.relayDown = true;
        expect(await controller.unsubscribe(), contains("couldn't be told"));
        expect(controller.subscribed, isFalse);
        expect(await alertsAllowedFromStorage(), isFalse);
        push.messages.add({'type': 'test'});
        await pumpEventQueue();
        expect(shown, hasLength(1));

        api.relayDown = false;
        await controller.connect('relay.test', null, 'good-key');
        expect(await controller.unsubscribe(), isNull);
        expect(api.relayRequests.last.method, 'DELETE');
      }, () => api.client);
    });

    test('a new key registers as a new device and drops the old one',
        () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush());
        await controller.load();
        await controller.connect('relay.test', null, 'good-key');
        final oldId = controller.deviceId;

        api.relayKey = 'second-key';
        // The old registration can only be removed with the old key, which
        // the relay still accepts here.
        api.relayKey = 'good-key';
        await controller.connect('relay.test', null, 'good-key');
        expect(controller.deviceId, oldId); // Same key, same device.

        api.relayKey = 'other-key';
        await controller.connect('relay.test', null, 'other-key');
        expect(controller.deviceId, isNot(oldId));
        expect(api.relayRequests.any((r) =>
                r.method == 'DELETE' && r.url.path.endsWith(oldId)), isTrue);
      }, () => api.client);
    });

    test('settings and pauses survive a restart, and pauses run out',
        () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush());
        await controller.load();
        await controller.connect('relay.test', 8443, 'good-key');
        await controller.saveRule(alertRule());
        await controller.pause(null);
        expect(await alertsAllowedFromStorage(), isFalse);

        final restarted = NotificationController(FakePush());
        await restarted.load();
        expect(restarted.port, 8443);
        expect(restarted.key, 'good-key');
        expect(restarted.deviceId, controller.deviceId);
        expect(restarted.rules.single.name, 'Fires');
        expect(restarted.isPaused, isTrue);
        expect(restarted.pausedUntil, isNull);

        await restarted.resume();
        expect(await alertsAllowedFromStorage(), isTrue);
      }, () => api.client);
      expect(
          isPausedJson({
            'paused': true,
            'pausedUntil': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 5,
          }),
          isFalse);
    });

    test('settings backups carry the relay and key, and connect a new phone',
        () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final controller = NotificationController(FakePush());
        await controller.load();
        await controller.connect('relay.test', 8443, 'good-key');
        await controller.saveRule(alertRule());

        final file = exportSettings(
          hiddenSystems: [],
          notifications: controller.toBackupJson(),
          startPage: StartPage.favorites,
        );
        expect(file, contains('good-key'));
        // Rules have their own backup now.
        expect(file, isNot(contains('Fires')));

        final backup = parseSettingsBackup(file);
        expect(backup.startPage!.kind, StartPageKind.favorites);

        // A new phone with its own rule: replacing settings connects it and
        // leaves the rule alone.
        SharedPreferences.setMockInitialValues({});
        final fresh = NotificationController(FakePush());
        await fresh.load();
        await fresh.saveRule(alertRule(name: 'Mine'));
        expect(await fresh.importBackup(backup.notifications, replace: true),
            0);
        expect(
            await fresh.importConnection(backup.notifications, replace: true),
            isNull);
        expect(fresh.subscribed, isTrue);
        expect(fresh.address, 'relay.test');
        expect(fresh.port, 8443);
        expect(fresh.key, 'good-key');
        expect(fresh.rules.single.name, 'Mine');
        expect(api.relayPuts.last['rules'].single['name'], 'Mine');
      }, () => api.client);
    });

    test('a connected phone keeps its relay when settings are added', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        final phone = NotificationController(FakePush());
        await phone.load();
        await phone.connect('relay.test', null, 'good-key');

        final other = NotificationBackup(
            address: 'other.test', port: null, key: 'other-key');
        await phone.importBackup(other, replace: false);
        expect(await phone.importConnection(other, replace: false), isNull);
        expect(phone.address, 'relay.test');
        expect(phone.key, 'good-key');
        expect(phone.subscribed, isTrue);
      }, () => api.client);
    });

    test('a key that can\'t connect is still filled in to try again',
        () async {
      final api = FakeApi()..relayDown = true;
      await http.runWithClient(() async {
        final phone = NotificationController(FakePush());
        await phone.load();
        final error = await phone.importConnection(
            NotificationBackup(address: 'relay.test', key: 'good-key'),
            replace: false);
        expect(error, contains("Couldn't reach"));
        expect(phone.subscribed, isFalse);
        expect(phone.address, 'relay.test');
        expect(phone.key, 'good-key');
      }, () => api.client);
    });

    test('older settings backups still bring their rules', () async {
      final api = FakeApi();
      await http.runWithClient(() async {
        // As exported before keys and start pages were included.
        final old = exportSettings(hiddenSystems: [], notifications: {
          'address': 'relay.test',
          'port': null,
          'rules': [alertRule().toJson()],
        });
        final backup = parseSettingsBackup(old);
        expect(backup.startPage, isNull);
        expect(backup.notifications.key, isEmpty);

        final phone = NotificationController(FakePush());
        await phone.load();
        expect(await phone.importBackup(backup.notifications, replace: false),
            1);
        expect(phone.address, 'relay.test');
        expect(
            await phone.importConnection(backup.notifications, replace: false),
            isNull);
        expect(phone.subscribed, isFalse);
      }, () => api.client);
    });
  });

  group('pages', () {
    Future<void> pumpApp(WidgetTester tester, Widget home) async {
      await tester.pumpWidget(ChangeNotifierProvider(
        create: (_) => MyAppState(),
        child: MaterialApp(home: home),
      ));
      await tester.pumpAndSettle();
    }

    // Resuming the app drops the stream and catches up, as any reconnect does.
    Future<void> reconnectByResuming(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    // Replaces the page, so it's disposed and the stream closes.
    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(SizedBox());
      await tester.pump(Duration(seconds: 1));
    }

    testWidgets('talkgroup controls are labeled for screen readers',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final api = FakeApi();
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        expect(find.byTooltip('Open menu'), findsOneWidget);
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();

        expect(find.bySemanticsLabel('Select Dispatch'), findsOneWidget);
        expect(find.byTooltip('Transcribed'), findsNWidgets(2));
        expect(
            tester.getSemantics(find.text('Show only transcribed talkgroups')),
            isSemantics(hasToggledState: true));
        await leave(tester);
      }, () => api.client);
      semantics.dispose();
    });

    testWidgets('searching talkgroups keeps the field and does not re-fetch',
        (tester) async {
      final api = FakeApi();
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();
        expect(api.requests['/api/v1/talkgroups'], 1);

        final field = find.byType(TextField);
        await tester.enterText(field, 'fir');
        await tester.pump();

        // No spinner frame, and the same field still holds what was typed.
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.widgetWithText(TextField, 'fir'), findsOneWidget);
        expect(find.text('Fire'), findsOneWidget);
        expect(find.text('Dispatch'), findsNothing);

        await tester.pumpAndSettle();
        expect(api.requests['/api/v1/talkgroups'], 1);
      }, () => api.client);
    });

    testWidgets('talkgroups with no calls appear only while searching',
        (tester) async {
      final api = FakeApi();
      api.talkgroups = [
        talkgroup(1, 'Dispatch'),
        talkgroup(2, 'Fire'),
        talkgroup(3, 'Dormant')..['lastSeen'] = null,
      ];
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();

        expect(find.text('Dispatch'), findsOneWidget);
        expect(find.text('ID 1'), findsOneWidget);
        expect(find.text('Dormant'), findsNothing);

        // Searching by ID finds a talkgroup Clearcut has never heard.
        await tester.enterText(find.byType(TextField), '3');
        await tester.pump();
        expect(find.text('Dormant'), findsOneWidget);
        expect(find.text('ID 3'), findsOneWidget);

        await tester.enterText(find.byType(TextField), '');
        await tester.pump();
        expect(find.text('Dormant'), findsNothing);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('the only transcribed filter is remembered between visits',
        (tester) async {
      final api = FakeApi();
      api.talkgroups = [
        talkgroup(1, 'Dispatch'),
        talkgroup(2, 'Fire')..['transcribe'] = false,
      ];
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();
        expect(find.text('Fire'), findsOneWidget);

        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();
        expect(find.text('Fire'), findsNothing);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
        await leave(tester);

        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();
        expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
        expect(find.text('Fire'), findsNothing);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('a selection hidden by search is still listened to',
        (tester) async {
      final api = FakeApi();
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Test System'));
        await tester.pumpAndSettle();

        await tester.tap(find.byType(Checkbox).first); // Dispatch
        await tester.pump();
        await tester.enterText(find.byType(TextField), 'fire');
        await tester.pump();
        await tester.tap(find.text('Listen to Selected (1)'));
        await tester.pumpAndSettle();

        expect(
            api.calls.single.url.queryParameters['talkgroup'], '1');
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('every system is reachable on a small screen with large text',
        (tester) async {
      final api = FakeApi()
        ..systems = [
          for (var i = 0; i < 7; i++) {'id': 's$i', 'name': 'System $i'}
        ];
      tester.view.physicalSize = Size(320, 480);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        expect(tester.takeException(), isNull);
        expect(find.byIcon(Icons.favorite_border), findsOneWidget);
        await tester.scrollUntilVisible(find.text('System 6'), 100,
            scrollable: find.byType(Scrollable).first);
        expect(find.text('System 6'), findsOneWidget);
      }, () => api.client);
    });

    testWidgets('a failed systems load offers a working retry', (tester) async {
      var attempts = 0;
      final client = MockClient((request) async {
        attempts++;
        return attempts == 1
            ? http.Response('nope', 500)
            : http.Response(
                jsonEncode([
                  {'id': 'sys', 'name': 'Test System'}
                ]),
                200);
      });
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('Test System'), findsOneWidget);
      }, () => client);
    });

    testWidgets('drawer navigation leaves the favorites view', (tester) async {
      final api = FakeApi();
      await http.runWithClient(() async {
        await pumpApp(tester, MySystemsPage());
        await tester.tap(find.byIcon(Icons.favorite_border));
        await tester.pump();
        expect(find.text('No favorites yet.'), findsOneWidget);

        await tester.tap(find.byIcon(Icons.menu));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Systems').last);
        await tester.pumpAndSettle();
        expect(find.text('Test System'), findsOneWidget);
      }, () => api.client);
    });

    testWidgets('favorites can be dragged into a new order', (tester) async {
      final api = FakeApi();
      SharedPreferences.setMockInitialValues({
        'favorites': jsonEncode([
          for (final id in [1, 2, 3])
            {
              'systemId': 'sys',
              'talkgroups': [talkgroup(id, 'TG$id')]
            }
        ]),
      });
      await http.runWithClient(() async {
        await pumpApp(tester, Scaffold(body: FavoritesPage()));
        final first = tester.getCenter(find.byIcon(Icons.drag_handle).first);
        final gesture = await tester.startGesture(first);
        await tester.pump(Duration(milliseconds: 100));
        await gesture.moveBy(Offset(0, 200));
        await tester.pump(Duration(milliseconds: 100));
        await gesture.up();
        await tester.pumpAndSettle();

        final state = tester
            .element(find.byType(FavoritesPage))
            .read<MyAppState>();
        expect(state.favorites.first['talkgroups'][0]['id'], isNot(1));
        expect(state.favorites, hasLength(3));
      }, () => api.client);
    });

      testWidgets('editing a favorite changes its talkgroups', (tester) async {
        final api = FakeApi()
          ..talkgroups = [talkgroup(1, 'Dispatch'), talkgroup(2, 'Fire')];
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: FavoritesPage()));
          await tester.longPress(find.text('TG1'));
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(ValueKey('favorite-tg-1')));
          await tester.pump();
          await tester.tap(find.byKey(ValueKey('favorite-tg-2')));
          await tester.pump();
          await tester.tap(find.byKey(Key('favorite-name-save')));
          await tester.pumpAndSettle();

          final state =
              tester.element(find.byType(Scaffold).first).read<MyAppState>();
          expect(state.favorites, hasLength(1));
          expect(
              (state.favorites.single['talkgroups'] as List)
                  .map((tg) => tg['id']),
              [2]);
          expect(find.text('Fire'), findsOneWidget);
          expect(find.text('Favorite updated.'), findsOneWidget);
        }, () => api.client);
      });

      testWidgets('long press renames a favorite and clearing restores names',
          (tester) async {
      final api = FakeApi();
      SharedPreferences.setMockInitialValues({
        'favorites': jsonEncode([favoriteOf(1)]),
      });
      await http.runWithClient(() async {
        await pumpApp(tester, Scaffold(body: FavoritesPage()));
        expect(find.text('TG1'), findsOneWidget);

        await tester.longPress(find.text('TG1'));
        await tester.pumpAndSettle();
        await tester.enterText(
            find.byKey(Key('favorite-name-input')), 'Monroe Fire');
        await tester.tap(find.byKey(Key('favorite-name-save')));
        await tester.pumpAndSettle();
        expect(find.text('Monroe Fire'), findsOneWidget);
        expect(find.text('Test System · TG1'), findsOneWidget);

        await tester.longPress(find.text('Monroe Fire'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(Key('favorite-name-input')), '');
        await tester.tap(find.byKey(Key('favorite-name-save')));
        await tester.pumpAndSettle();
        expect(find.text('TG1'), findsOneWidget);
        expect(find.text('Monroe Fire'), findsNothing);
      }, () => api.client);
    });

    group('account', () {
      MyAppState stateOf(WidgetTester tester) =>
          tester.element(find.byType(Scaffold).first).read<MyAppState>();

      Future<void> submitAccount(WidgetTester tester, String username,
          {String password = 'password123'}) async {
        await tester.enterText(find.byKey(Key('account-username')), username);
        await tester.enterText(
            find.byKey(Key('account-password')), password);
        await tester.tap(find.byKey(Key('account-submit')));
        await tester.pumpAndSettle();
      }

      Future<void> clearMessages(WidgetTester tester) async {
        ScaffoldMessenger.maybeOf(tester.element(find.byType(Scaffold).first))
            ?.clearSnackBars();
        await tester.pumpAndSettle();
      }

      testWidgets('without an account, favorites stay on the phone only',
          (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: FavoritesPage()));
          final state = stateOf(tester);
          state.addFavorite('sys', [talkgroup(1, 'Dispatch')]);
          await tester.pumpAndSettle();

          expect(find.text('Dispatch'), findsOneWidget);
          expect(find.byKey(Key('account-sign-in')), findsNothing);
          expect(state.accountSignedIn, isFalse);
          expect(api.companionRequests, isEmpty);
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString('favorites'), contains('Dispatch'));
        }, () => api.client);
      });

      testWidgets('signing in with an empty account uploads phone favorites',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [];
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          await tester.tap(find.byKey(Key('account-sign-in')));
          await tester.pumpAndSettle();
          await submitAccount(tester, 'aidan');

          expect(find.text('Favorites are different'), findsNothing);
          expect(find.text('@aidan'), findsOneWidget);
          expect(stateOf(tester).accountSignedIn, isTrue);
          expect(favoriteIds(stateOf(tester).favorites), [1]);
          expect(favoriteIds(api.accountFavorites['aidan']!), [1]);
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('a wrong password keeps you signed out', (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          await tester.tap(find.byKey(Key('account-sign-in')));
          await tester.pumpAndSettle();
          await submitAccount(tester, 'aidan', password: 'wrongpass');

          expect(find.text('Wrong username or password.'), findsOneWidget);
          expect(stateOf(tester).accountSignedIn, isFalse);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
        }, () => api.client);
      });

      testWidgets('signing in with different favorites offers choices',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(2)];
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          final state = stateOf(tester);
          await tester.tap(find.byKey(Key('account-sign-in')));
          await tester.pumpAndSettle();
          await submitAccount(tester, 'aidan');

          expect(find.text('Favorites are different'), findsOneWidget);
          await tester.tap(find.byKey(Key('resolve-merge')));
          await tester.pumpAndSettle();
          expect(favoriteIds(state.favorites), [1, 2]);
          expect(favoriteIds(state.localFavorites), [1]);
          expect(favoriteIds(api.accountFavorites['aidan']!), [1, 2]);
          await clearMessages(tester);

          // Once resolved, later changes from another device are adopted
          // without asking against the old pre-login list again.
          api.accountFavorites['aidan'] = [favoriteOf(3)];
          await state.retryAccountSync();
          await tester.pumpAndSettle();
          expect(find.text('Resolve favorites'), findsNothing);
          expect(favoriteIds(state.favorites), [3]);
          await clearMessages(tester);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('resuming picks up a favorite rename from another device',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [
          favoriteOf(1)..['name'] = 'Web Name'
        ];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
          'favorites': jsonEncode([favoriteOf(1)..['name'] = 'Phone Name']),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          final state = stateOf(tester);
          expect(state.favorites.single['name'], 'Web Name');

          api.accountFavorites['aidan'] = [
            favoriteOf(1)..['name'] = 'Renamed On Web'
          ];
          await state.refreshAccountFavorites();
          await tester.pumpAndSettle();
          expect(state.favorites.single['name'], 'Renamed On Web');
          expect(find.text('Resolve favorites'), findsNothing);
          await clearMessages(tester);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('account names win when groups match on sign-in',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [
          favoriteOf(1)..['name'] = 'Web Name'
        ];
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([favoriteOf(1)..['name'] = 'Phone Name']),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          final state = stateOf(tester);
          await tester.tap(find.byKey(Key('account-sign-in')));
          await tester.pumpAndSettle();
          await submitAccount(tester, 'aidan');

          expect(find.text('Resolve favorites'), findsNothing);
          expect(state.favorites.single['name'], 'Web Name');
          await clearMessages(tester);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('creating an account saves phone favorites to it',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          await tester.tap(find.byKey(Key('account-create')));
          await tester.pumpAndSettle();
          await submitAccount(tester, 'newuser');

          expect(find.text('@newuser'), findsOneWidget);
          expect(favoriteIds(api.accountFavorites['newuser']!), [1]);
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('a saved session loads and syncs account favorites',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(2)];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          final state = stateOf(tester);
          expect(state.accountSignedIn, isTrue);
          expect(find.text('@aidan'), findsOneWidget);
          expect(favoriteIds(state.favorites), [2]);

          state.addFavorite('sys', [talkgroup(3, 'TG3')]);
          await tester.pumpAndSettle();
          expect(favoriteIds(api.accountFavorites['aidan']!), [2, 3]);

          state.importFavorites([favoriteOf(4)], replace: false);
          await tester.pumpAndSettle();
          expect(favoriteIds(api.accountFavorites['aidan']!), [2, 3, 4]);

          state.renameFavorite(state.favorites.first, 'Main Dispatch');
          await tester.pumpAndSettle();
          expect(api.accountFavorites['aidan']!.first['name'], 'Main Dispatch');

          await tester.tap(find.byKey(Key('account-sign-out')));
          await tester.pumpAndSettle();
          expect(find.byKey(Key('signout-keep')), findsOneWidget);
          await tester.tap(find.byKey(Key('signout-keep')));
          await tester.pumpAndSettle();
          expect(state.accountSignedIn, isFalse);
          expect(favoriteIds(state.favorites), [2, 3, 4]);
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString('favorites'), contains('TG4'));
          expect(prefs.getString('accountToken'), isNull);
          expect(
              api.companionRequests
                  .any((r) => r.url.path == '/api/auth/logout'),
              isTrue);
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('signing out can keep the pre-login phone favorites',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(1)];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          final state = stateOf(tester);
          expect(favoriteIds(state.favorites), [1]);

          state.addFavorite('sys', [talkgroup(2, 'TG2')]);
          await tester.pumpAndSettle();
          expect(favoriteIds(state.favorites), [1, 2]);
          expect(favoriteIds(state.localFavorites), [1]);
          expect(favoriteIds(api.accountFavorites['aidan']!), [1, 2]);

          // Cancelling stays signed in with the account favorites active.
          await tester.tap(find.byKey(Key('account-sign-out')));
          await tester.pumpAndSettle();
          expect(find.text('Sign out?'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(state.accountSignedIn, isTrue);
          expect(favoriteIds(state.favorites), [1, 2]);

          await tester.tap(find.byKey(Key('account-sign-out')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key('signout-revert')));
          await tester.pumpAndSettle();
          expect(state.accountSignedIn, isFalse);
          expect(favoriteIds(state.favorites), [1]);
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString('favorites'), contains('TG1'));
          expect(prefs.getString('favorites'), isNot(contains('TG2')));
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('favorites hide the signed-in header when lists match',
          (tester) async {
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(1)];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: FavoritesPage()));
          expect(find.text('@aidan'), findsNothing);
          expect(find.byKey(Key('account-sign-out')), findsNothing);
          expect(find.text('TG1'), findsOneWidget);
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('favorites ignore hides the conflict card for good',
          (tester) async {
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(2)];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: FavoritesPage()));
          expect(
              find.text(
                  'Favorites on this phone and your account are different.'),
              findsOneWidget);
          expect(find.byKey(Key('account-resolve')), findsOneWidget);
          expect(find.byKey(Key('account-sign-out')), findsNothing);

          await tester.tap(find.byKey(Key('account-ignore')));
          await tester.pumpAndSettle();
          expect(find.byKey(Key('account-resolve')), findsNothing);
          expect(find.text('TG2'), findsOneWidget);
          await leave(tester);

          useTallScreen(tester);
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          expect(find.text('@aidan'), findsOneWidget);
          expect(find.byKey(Key('account-resolve')), findsOneWidget);
          expect(find.byKey(Key('account-sign-out')), findsOneWidget);
          await clearMessages(tester);
        }, () => api.client);
      });

      testWidgets('a saved session asks to resolve different favorites',
          (tester) async {
        final api = FakeApi();
        api.accounts['aidan'] = 'password123';
        api.accountFavorites['aidan'] = [favoriteOf(2)];
        final token = api.createSession('aidan');
        SharedPreferences.setMockInitialValues({
          'accountToken': token,
          'accountUsername': 'aidan',
          'favorites': jsonEncode([favoriteOf(1)]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: FavoritesPage()));
          expect(find.text('TG2'), findsOneWidget);
          expect(
              find.text(
                  'Favorites on this phone and your account are different.'),
              findsOneWidget);
          await tester.tap(find.byKey(Key('account-resolve')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key('resolve-merge')));
          await tester.pumpAndSettle();

          final state = stateOf(tester);
          expect(favoriteIds(state.favorites), [1, 2]);
          expect(favoriteIds(state.localFavorites), [1]);
          expect(favoriteIds(api.accountFavorites['aidan']!), [1, 2]);
          await clearMessages(tester);
        }, () => api.client);
      });
    });

    group('settings', () {
      Future<void> openSettings(WidgetTester tester) async {
        await tester.tap(find.byIcon(Icons.menu));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Settings'));
        await tester.pumpAndSettle();
      }

      // Lets a snack bar time out, so no timer is left when the test ends.
      Future<void> finishMessages(WidgetTester tester) async {
        await tester.pump(Duration(seconds: 10));
        await tester.pumpAndSettle();
      }

      MyAppState stateOf(WidgetTester tester) =>
          tester.element(find.byType(Scaffold).first).read<MyAppState>();

      testWidgets('a hidden system added in settings opens its talkgroups',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()
          ..talkgroupsBySystem['county-fire'] = [talkgroup(100, 'Fire Dispatch')];
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          await openSettings(tester);
          await tester.enterText(find.byType(TextField), ' county-fire ');
          await tester.tap(find.text('Add'));
          await tester.pumpAndSettle();
          expect(find.text('Added county-fire to the Systems page.'),
              findsOneWidget);
          expect(find.widgetWithText(ListTile, 'county-fire'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.menu));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Systems').last);
          await tester.pumpAndSettle();
          expect(find.text('Test System'), findsOneWidget);
          await tester.tap(find.text('county-fire'));
          await tester.pumpAndSettle();

          expect(api.talkgroupSystems.last, 'county-fire');
          expect(find.text('Fire Dispatch'), findsOneWidget);
          expect(find.text('county-fire'), findsOneWidget); // Page title.
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('theme color picker saves the choice', (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          await tester.tap(find.text('Theme Color'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Blue'));
          await tester.pumpAndSettle();

          expect(stateOf(tester).themeColor, AppThemeColor.blue);
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString('themeColor'), 'blue');
          expect(await AppThemeColor.load(), AppThemeColor.blue);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('theme color rebuilds the app theme', (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await tester.pumpWidget(MyApp(push: FakePush()));
          await tester.pumpAndSettle();
          final before = tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme!
              .colorScheme
              .primary;
          final state =
              tester.element(find.byType(Scaffold).first).read<MyAppState>();
          await state.setThemeColor(AppThemeColor.blue);
          await tester.pump();
          final after = tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme!
              .colorScheme
              .primary;
          expect(after, isNot(before));
        }, () => api.client);
      });
      testWidgets('hidden systems still show when the system list fails',
          (tester) async {
        useTallScreen(tester);
        SharedPreferences.setMockInitialValues({
          'hiddenSystems': jsonEncode([
            {'id': 'county-fire', 'name': 'County Fire'}
          ]),
        });
        final client = MockClient((_) async => http.Response('nope', 500));
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          expect(find.text("Couldn't load systems."), findsOneWidget);
          expect(find.text('County Fire'), findsOneWidget);
        }, () => client);
      });

      testWidgets('an ID with no talkgroups asks before it is added',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()..talkgroupsBySystem['typo'] = [];
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          await openSettings(tester);
          await tester.enterText(find.byType(TextField), 'typo');
          await tester.tap(find.text('Add'));
          await tester.pumpAndSettle();
          expect(find.textContaining('no talkgroups for "typo"'),
              findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(stateOf(tester).hiddenSystems, isEmpty);

          await tester.tap(find.text('Add'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add Anyway'));
          await tester.pumpAndSettle();
          expect(stateOf(tester).hiddenSystems.single['id'], 'typo');
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('bad and duplicate IDs are refused without a lookup',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          await openSettings(tester);
          for (final (id, reason) in [
            ('bad id/x', 'only use letters'),
            ('sys', 'already on the Systems page'),
          ]) {
            await tester.enterText(find.byType(TextField), id);
            await tester.tap(find.text('Add'));
            await tester.pumpAndSettle();
            expect(find.textContaining(reason), findsOneWidget);
          }
          expect(api.talkgroupSystems, isEmpty);
          expect(stateOf(tester).hiddenSystems, isEmpty);
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('a hidden system can be renamed and removed',
          (tester) async {
        useTallScreen(tester);
        SharedPreferences.setMockInitialValues({
          'hiddenSystems': jsonEncode([
            {'id': 'county-fire', 'name': ''}
          ]),
        });
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          await openSettings(tester);
          await tester.tap(find.byTooltip('Edit'));
          await tester.pumpAndSettle();
          await tester.enterText(
              find.widgetWithText(TextField, 'Display name'), 'County Fire');
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(stateOf(tester).allSystems.last['name'], 'County Fire');
          expect(api.talkgroupSystems, isEmpty); // Same ID, no lookup.

          await tester.tap(find.byTooltip('Remove'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Remove').last);
          await tester.pumpAndSettle();
          expect(stateOf(tester).hiddenSystems, isEmpty);
        }, () => api.client);
      });

      testWidgets('favorites export and import keep their order',
          (tester) async {
        useTallScreen(tester);
        SharedPreferences.setMockInitialValues({
          'favorites':
              jsonEncode([favoriteOf(1), favoriteOf(2), favoriteOf(3)]),
        });
        final files = FakeBackupFiles();
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage(files: files)));
          await tester.tap(find.text('Export Favorites'));
          await tester.pumpAndSettle();
          expect(favoriteIds(parseFavoritesBackup(files.saved.values.single)),
              [1, 2, 3]);

          files.toOpen = exportFavorites([favoriteOf(3), favoriteOf(1)]);
          await tester.tap(find.text('Import Favorites'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Replace'));
          await tester.pumpAndSettle();
          expect(favoriteIds(stateOf(tester).favorites), [3, 1]);

          files.toOpen = exportFavorites([favoriteOf(2), favoriteOf(3)]);
          await tester.tap(find.text('Import Favorites'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Add').last);
          await tester.pumpAndSettle();
          expect(favoriteIds(stateOf(tester).favorites), [3, 1, 2]);
          expect(find.text('Imported 1 favorite. You already had 1 other.'),
              findsOneWidget);
          await finishMessages(tester);
        }, () => FakeApi().client);
      });

      testWidgets('settings export and import carry hidden systems',
          (tester) async {
        useTallScreen(tester);
        final files = FakeBackupFiles()
          ..toOpen = exportSettings(hiddenSystems: [
            {'id': 'county-fire', 'name': 'County Fire'}
          ]);
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage(files: files)));
          await tester.tap(find.text('Import Settings'));
          await tester.pumpAndSettle();
          expect(find.text('County Fire'), findsOneWidget);

          await tester.tap(find.text('Export Settings'));
          await tester.pumpAndSettle();
          expect(
              parseSettingsBackup(files.saved.values.single)
                  .hiddenSystems
                  .single['id'],
              'county-fire');
          await finishMessages(tester);
        }, () => FakeApi().client);
      });

      testWidgets('importing the wrong kind of file says why', (tester) async {
        useTallScreen(tester);
        final files = FakeBackupFiles()
          ..toOpen = exportSettings(hiddenSystems: []);
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage(files: files)));
          await tester.tap(find.text('Import Favorites'));
          await tester.pumpAndSettle();
          expect(find.textContaining('This is a settings backup'),
              findsOneWidget);
          expect(stateOf(tester).favorites, isEmpty);
          await finishMessages(tester);
        }, () => FakeApi().client);
      });

      testWidgets('alert rules export and import on their own',
          (tester) async {
        useTallScreen(tester);
        final files = FakeBackupFiles()
          ..toOpen = exportAlertRules([alertRule()]);
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage(files: files)));
          await tester.tap(find.text('Export Alert Rules'));
          await tester.pumpAndSettle();
          expect(find.text('You have no alert rules to export.'),
              findsOneWidget);
          expect(files.saved, isEmpty);

          await tester.tap(find.text('Import Alert Rules'));
          await tester.pumpAndSettle();
          final notifications = stateOf(tester).notifications;
          expect(notifications.rules.single.name, 'Fires');
          // The relay isn't part of the file, so it's left alone.
          expect(notifications.address, isEmpty);
          expect(find.text('Imported 1 alert rule.'), findsOneWidget);

          await tester.tap(find.text('Export Alert Rules'));
          await tester.pumpAndSettle();
          expect(parseAlertRulesBackup(files.saved.values.single).single.name,
              'Fires');

          await tester.tap(find.text('Import Alert Rules'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(TextButton, 'Add'));
          await tester.pumpAndSettle();
          expect(notifications.rules, hasLength(1));
          expect(find.text('You already had everything in this file.'),
              findsOneWidget);
          await finishMessages(tester);
        }, () => FakeApi().client);
      });

      testWidgets('a start page chosen in settings opens on launch',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          expect(find.text('Systems'), findsOneWidget); // The current choice.
          await tester.tap(find.text('Start Page'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Talkgroups'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Choose from a system...'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Test System'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Fire'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Start on This Talkgroup'));
          await tester.pumpAndSettle();
          expect(find.text('Fire (Test System)'), findsOneWidget);
          await finishMessages(tester);

          // A fresh start opens that stream, with Systems behind it.
          await tester.pumpWidget(SizedBox());
          await pumpApp(tester, MySystemsPage(openStartPage: true));
          expect(find.widgetWithText(AppBar, 'Stream'), findsOneWidget);
          expect(api.calls.last.url.queryParameters['talkgroup'], '2');
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.widgetWithText(AppBar, 'Systems'), findsOneWidget);
          await tester.pump(Duration(seconds: 1));
        }, () => api.client);
      });

      testWidgets('a favorites start page opens the favorites list',
          (tester) async {
        SharedPreferences.setMockInitialValues(
            {'startPage': jsonEncode(StartPage.favorites.toJson())});
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage(openStartPage: true));
          expect(find.widgetWithText(AppBar, 'Favorites'), findsOneWidget);
          expect(find.text('No favorites yet.'), findsOneWidget);
        }, () => FakeApi().client);
      });

      testWidgets('without openStartPage, the app stays on Systems',
          (tester) async {
        SharedPreferences.setMockInitialValues(
            {'startPage': jsonEncode(StartPage.favorites.toJson())});
        await http.runWithClient(() async {
          await pumpApp(tester, MySystemsPage());
          expect(find.widgetWithText(AppBar, 'Systems'), findsOneWidget);
        }, () => FakeApi().client);
      });
    });

    group('notification settings', () {
      Future<FakePush> pumpSettings(WidgetTester tester) async {
        final push = FakePush();
        await tester.pumpWidget(ChangeNotifierProvider(
          create: (_) => MyAppState(push: push),
          child: MaterialApp(home: Scaffold(body: SettingsPage())),
        ));
        await tester.pumpAndSettle();
        return push;
      }

      Future<void> finishMessages(WidgetTester tester) async {
        await tester.pump(Duration(seconds: 10));
        await tester.pumpAndSettle();
      }

      testWidgets('a build without push support says so', (tester) async {
        useTallScreen(tester);
        await http.runWithClient(() async {
          await pumpApp(tester, Scaffold(body: SettingsPage()));
          expect(find.text('Not available in this copy of the app'),
              findsOneWidget);
        }, () => FakeApi().client);
      });

      testWidgets('connecting and adding a keyword rule', (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpSettings(tester);
          await tester.enterText(
              find.widgetWithText(TextField, 'Server address'), 'relay.test');
          await tester.enterText(
              find.widgetWithText(TextField, 'Access key'), 'bad-key');
          await tester.tap(find.text('Connect'));
          await tester.pumpAndSettle();
          expect(find.textContaining("didn't accept this access key"),
              findsOneWidget);

          await tester.enterText(
              find.widgetWithText(TextField, 'Access key'), 'good-key');
          await tester.tap(find.text('Connect'));
          await tester.pumpAndSettle();
          expect(find.text('Connected to relay.test'), findsOneWidget);
          expect(find.text('Key: aidan'), findsOneWidget);

          await tester.scrollUntilVisible(find.text('Add Rule'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Add Rule'));
          await tester.pumpAndSettle();

          await tester.enterText(
              find.widgetWithText(TextField, 'Keywords'), 'fire, mva*');
          await tester.tap(find.byType(DropdownButtonFormField<String>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Test System').last);
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(find.text('Fire'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Fire'));
          await tester.pump();
          expect(find.text('Talkgroups (1 chosen)'), findsOneWidget);
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();

          final rule = api.relayPuts.last['rules'].single;
          expect(rule['name'], 'Fire');
          expect(rule['keywords'], ['fire', 'mva*']);
          expect(rule['talkgroups'], [
            {'id': 2, 'name': 'Fire'}
          ]);
          await tester.scrollUntilVisible(
              find.text('Keywords: fire, mva* · Fire on Test System'), 200,
              scrollable: find.byType(Scrollable).first);
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('a rule can filter by radio and use regular expressions',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()
          ..aliasesBySystem['sys'] = {'2271217': 'AMR17'};
        await http.runWithClient(() async {
          await pumpSettings(tester);
          final controller = tester
              .element(find.byType(SettingsPage))
              .read<MyAppState>()
              .notifications;
          await controller.connect('relay.test', null, 'good-key');
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(find.text('Add Rule'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Add Rule'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Use regular expressions'));
          await tester.pump();
          await tester.enterText(find.widgetWithText(TextField, 'Keywords'),
              'fire|smoke\nmva\\d+');
          await tester.tap(find.byType(DropdownButtonFormField<String>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Test System').last);
          await tester.pumpAndSettle();
          await tester.enterText(
              find.widgetWithText(TextField, 'From radios (optional)'),
              'AMR17, PATCH_1');
          await tester.scrollUntilVisible(find.text('Fire'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Fire'));
          await tester.pump();
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();

          final rule = api.relayPuts.last['rules'].single;
          expect(rule['keywordRegex'], isTrue);
          expect(rule['keywords'], ['fire|smoke', 'mva\\d+']);
          expect(rule['sources'], [
            {'id': '2271217', 'alias': 'AMR17'},
            {'alias': 'PATCH_1'},
          ]);
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('a rule needs talkgroups and keywords', (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpSettings(tester);
          final controller = tester
              .element(find.byType(SettingsPage))
              .read<MyAppState>()
              .notifications;
          await controller.connect('relay.test', null, 'good-key');
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(find.text('Add Rule'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Add Rule'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(find.text('Choose a system.'), findsOneWidget);
          await tester.tap(find.byType(DropdownButtonFormField<String>));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Test System').last);
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(find.text('Choose at least one talkgroup.'), findsOneWidget);
          await tester.scrollUntilVisible(find.text('Dispatch'), 200,
              scrollable: find.byType(Scrollable).first);
          await tester.tap(find.text('Dispatch'));
          await tester.tap(find.text('Save'));
          await tester.pumpAndSettle();
          expect(find.text('Enter at least one keyword.'), findsOneWidget);
          expect(controller.rules, isEmpty);
          await finishMessages(tester);
        }, () => api.client);
      });

      testWidgets('leaving a changed rule asks first', (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await tester.pumpWidget(ChangeNotifierProvider(
            create: (_) => MyAppState(push: FakePush()),
            child: MaterialApp(
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => RuleEditorPage())),
                  child: Text('open'),
                ),
              ),
            ),
          ));
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();

          // Nothing changed, so it just closes.
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.byType(RuleEditorPage), findsNothing);

          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          await tester.enterText(
              find.widgetWithText(TextField, 'Keywords'), 'fire');
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(find.text('Discard changes?'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(find.byType(RuleEditorPage), findsOneWidget);

          await tester.pageBack();
          await tester.pumpAndSettle();
          await tester.tap(find.text('Discard'));
          await tester.pumpAndSettle();
          expect(find.byType(RuleEditorPage), findsNothing);
        }, () => api.client);
      });

      testWidgets('a favorite fills the rule from a bottom sheet',
          (tester) async {
        useTallScreen(tester);
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([
            favoriteOf(1),
            {
              'systemId': 'other',
              'talkgroups': [talkgroup(9, 'Elsewhere')]
            },
          ]),
        });
        final api = FakeApi()
          ..systems = [
            {'id': 'sys', 'name': 'Test System'},
            {'id': 'other', 'name': 'Other System'},
          ]
          ..talkgroupsBySystem['other'] = [talkgroup(9, 'Elsewhere')];
        await http.runWithClient(() async {
          await tester.pumpWidget(ChangeNotifierProvider(
            create: (_) => MyAppState(push: FakePush()),
            child: MaterialApp(home: RuleEditorPage()),
          ));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Choose from favorites'));
          await tester.pumpAndSettle();
          expect(find.text('Favorites'), findsOneWidget);
          expect(find.text('Other System'), findsOneWidget);
          await tester.tap(find.text('Elsewhere'));
          await tester.pumpAndSettle();

          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text('Other System'), findsOneWidget);
          expect(find.text('Talkgroups (1 chosen)'), findsOneWidget);
          expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        }, () => api.client);
      });

      testWidgets('without favorites the picker says how to add one',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        await http.runWithClient(() async {
          await tester.pumpWidget(ChangeNotifierProvider(
            create: (_) => MyAppState(push: FakePush()),
            child: MaterialApp(home: RuleEditorPage()),
          ));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Choose from favorites'));
          await tester.pumpAndSettle();
          expect(find.text('No favorites yet.'), findsOneWidget);
          expect(find.text('Add one from a call stream.'), findsOneWidget);
        }, () => api.client);
      });

      testWidgets('pausing, resuming, and a relay that can\'t push',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()..relayPush = 'log';
        await http.runWithClient(() async {
          await pumpSettings(tester);
          final controller = tester
              .element(find.byType(SettingsPage))
              .read<MyAppState>()
              .notifications;
          await controller.connect('relay.test', null, 'good-key');
          await tester.pumpAndSettle();
          expect(find.text("The relay can't send notifications yet"),
              findsOneWidget);

          await tester.tap(find.text('Pause Notifications'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Until I resume'));
          await tester.pumpAndSettle();
          expect(find.text('Paused until you resume'), findsOneWidget);
          expect(api.relayPuts.last['paused'], isTrue);

          await tester.tap(find.text('Resume'));
          await tester.pumpAndSettle();
          expect(find.text('Pause Notifications'), findsOneWidget);
          expect(api.relayPuts.last['paused'], isFalse);
        }, () => api.client);
      });

      testWidgets('settings carry the start page and relay key to a new phone',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi();
        final files = FakeBackupFiles();
        Future<void> pumpWith(Map<String, Object> stored) async {
          SharedPreferences.setMockInitialValues(stored);
          await tester.pumpWidget(ChangeNotifierProvider(
            create: (_) => MyAppState(push: FakePush()),
            child: MaterialApp(home: Scaffold(body: SettingsPage(files: files))),
          ));
          await tester.pumpAndSettle();
        }

        await http.runWithClient(() async {
          await pumpWith({
            'startPage': jsonEncode(StartPage.favorites.toJson()),
            notificationPrefsKey: jsonEncode({
              'address': 'relay.test',
              'port': null,
              'key': 'good-key',
              'subscribed': true,
              'rules': [alertRule().toJson()],
            }),
          });
          await tester.tap(find.text('Export Settings'));
          await tester.pumpAndSettle();
          expect(find.textContaining('keep it private'), findsOneWidget);
          final file = files.saved.values.single;
          expect(file, contains('good-key'));
          expect(file, isNot(contains('Fires')));
          await finishMessages(tester);

          // A new phone.
          await tester.pumpWidget(SizedBox());
          await pumpWith({});
          files.toOpen = file;
          await tester.tap(find.text('Import Settings'));
          await tester.pumpAndSettle();
          expect(
              find.text('Imported your start page. Connected to relay.test '
                  'for notifications.'),
              findsOneWidget);
          final state = tester
              .element(find.byType(SettingsPage))
              .read<MyAppState>();
          expect(state.startPage.kind, StartPageKind.favorites);
          expect(state.notifications.subscribed, isTrue);
          expect(state.notifications.key, 'good-key');
          await finishMessages(tester);
        }, () => api.client);
      });
    });

    group('listener', () {
      final selected = [talkgroup(1, 'Dispatch')];

      testWidgets('the stream header collapses controls and remembers it',
          (tester) async {
        final api = FakeApi()..latestCalls = [call('a', 10)];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.text('Search Calls'), findsOneWidget);
          expect(find.text('Auto-play new calls as they arrive'), findsOneWidget);
          expect(find.textContaining('Selected Talkgroups:'), findsOneWidget);

          await tester.tap(find.byKey(Key('listener-header-toggle')));
          await tester.pumpAndSettle();
          expect(find.text('Search Calls'), findsNothing);
          expect(find.text('Auto-play new calls as they arrive'), findsNothing);
          expect(find.textContaining('Selected Talkgroups:'), findsNothing);
          expect(find.text('Transcribe Call'), findsOneWidget);
          await leave(tester);

          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.text('Search Calls'), findsNothing);

          await tester.tap(find.byKey(Key('listener-header-toggle')));
          await tester.pumpAndSettle();
          expect(find.text('Search Calls'), findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('live events add calls and fill in transcripts',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'first'})];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.text('first'), findsOneWidget);

          api.send({'upload': call('b', 20)});
          await tester.pump();
          await tester.pump();
          expect(find.text('Transcribe Call'), findsOneWidget);

          api.send({
            'transcript': {'callId': 'b', 'text': 'second'}
          });
          await tester.pump();
          await tester.pump();
          expect(find.text('second'), findsOneWidget);
          expect(find.text('Transcribe Call'), findsNothing);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('auto-play is off by default and plays new calls when on',
          (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);

          // A live call while the switch is off stays paused.
          api.send({'upload': call('b', 20)});
          await tester.pump();
          await tester.pump();
          expect(find.byTooltip('Stop call'), findsNothing);

          await tester.tap(find.byType(Switch));
          await tester.pump();
          expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);

          // The next live call starts playing without a tap.
          api.send({'upload': call('c', 30)});
          await tester.pump();
          await tester.pump();
          expect(find.byTooltip('Stop call'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('queued corrections are retried when the app resumes',
          (tester) async {
        final api = FakeApi()..relayDown = true;
        TranscriptCorrections.url = 'https://relay.test/v1/corrections';
        addTearDown(() => TranscriptCorrections.url = correctionsUrl);
        await http.runWithClient(() async {
          await TranscriptCorrections.add(TranscriptCorrection(
            callId: 'a',
            systemId: 'sys',
            talkgroupId: 1,
            audioFile: 'audio/sys/1/a.m4a',
            original: 'old',
            corrected: 'new',
          ));
          await pumpApp(
              tester,
              Scaffold(
                body: Consumer<MyAppState>(
                  builder: (context, state, _) => Text('waiting'),
                ),
              ));
          await TranscriptCorrections.sendPending();
          expect(api.correctionRequests, isEmpty);
          expect(await TranscriptCorrections.pending(), hasLength(1));

          api.relayDown = false;
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          await tester.pump();
          tester.binding
              .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pumpAndSettle();

          expect(api.correctionRequests, hasLength(1));
          expect(await TranscriptCorrections.pending(), isEmpty);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a correction is limited to the relay length',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = [
            call('a', 10, transcript: {'text': 'short transcript'})
          ];
        TranscriptCorrections.url = 'https://relay.test/v1/corrections';
        addTearDown(() => TranscriptCorrections.url = correctionsUrl);
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.longPress(find.text('short transcript'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Correct Transcript'));
          await tester.pumpAndSettle();

          final field = find.byType(TextField).last;
          await tester.enterText(field, 'x' * (maxCorrectionLength + 1));
          await tester.pump();
          expect(tester.widget<TextField>(field).controller!.text.length,
              maxCorrectionLength);

          await tester.tap(find.widgetWithText(TextButton, 'Submit'));
          await tester.pumpAndSettle();
          final sent = jsonDecode(api.correctionRequests.single.body);
          expect(sent['correctedTranscript'], hasLength(maxCorrectionLength));
          await leave(tester);
        }, () => api.client);
      });
      testWidgets('refreshing does not open a second stream or duplicate calls',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'first'})];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          await tester.fling(
              find.byType(ListView), Offset(0, 400), 1000);
          await tester.pumpAndSettle();

          final latestFetches = api.calls.where(
              (c) => !c.url.queryParameters.containsKey('before_ts'));
          expect(latestFetches, hasLength(2));
          expect(api.streams, hasLength(1));
          expect(find.text('first'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('leaving the page closes the stream', (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(api.streams, hasLength(1));
          await leave(tester);

          // An event arriving afterwards must not touch the disposed page.
          api.send({'upload': call('late', 1)});
          await tester.pump(Duration(seconds: 40));
          expect(tester.takeException(), isNull);
          expect(api.streams, hasLength(1));
        }, () => api.client);
      });

      List<Map<String, dynamic>> calls(int count, int start,
              {String text = 'chatter'}) =>
          [
            for (var i = 0; i < count; i++)
              call('c${start - i}', start - i, transcript: {'text': text})
          ];

      testWidgets('a short list pages back by itself to the end of history',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = [
            call('a', 20, transcript: {'text': 'new'})
          ]
          ..olderPages = [
            [
              call('b', 10, transcript: {'text': 'old'})
            ]
          ];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          expect(find.text('old'), findsOneWidget);
          expect(api.calls[1].url.queryParameters['before_ts'], '20');
          expect(find.text('No older calls.'), findsOneWidget);
          expect(find.text('Load More Calls'), findsNothing);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('scrolling near the end loads older calls, in order',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = calls(40, 1000)
          ..olderPages = [calls(40, 900), calls(40, 800)];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          // A long list stays put until it's scrolled.
          expect(api.calls, hasLength(1));

          await tester.drag(find.byType(ListView), Offset(0, -100000));
          await tester.pumpAndSettle();
          expect(api.calls.map((c) => c.url.queryParameters['before_ts']),
              contains('961'));
          expect(api.calls.length, greaterThan(1));

          final state = tester.state(find.byType(ListenerPage)) as dynamic;
          final times = (state.callData as List).map((c) => c['startTime']);
          expect(times.toList(), times.toList()..sort((a, b) => b - a));

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a failed older page waits for a tap instead of looping',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = calls(1, 100)
          ..failOlderCalls = true;
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          final attempts = api.calls.length;
          expect(find.text('Load More Calls'), findsOneWidget);
          await tester.pump(Duration(seconds: 5));
          expect(api.calls, hasLength(attempts));

          api
            ..failOlderCalls = false
            ..olderPages = [
              [
                call('b', 50, transcript: {'text': 'recovered'})
              ]
            ];
          await tester.tap(find.text('Load More Calls'));
          await tester.pumpAndSettle();
          expect(find.text('recovered'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('search finds transcripts in pages not loaded yet',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = calls(40, 1000)
          ..olderPages = [
            calls(40, 900),
            [
              call('hit', 800, transcript: {'text': 'Structure Fire'})
            ],
          ];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(api.calls, hasLength(1));

          await tester.enterText(find.byType(TextField), 'structure');
          await tester.pumpAndSettle();
          expect(find.text('Structure Fire'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('opening a search result in the timeline clears the search',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()
          ..latestCalls = [
            call('a', 30, transcript: {'text': 'other context'}),
            call('b', 20, transcript: {'text': 'fire on main'}),
          ];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.enterText(find.byType(TextField), 'fire');
          await tester.pumpAndSettle();
          expect(find.text('fire on main'), findsOneWidget);
          expect(find.text('other context'), findsNothing);

          await tester.longPress(find.text('fire on main'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key('call-action-open-timeline')));
          await tester.pumpAndSettle();

          expect(tester.widget<TextField>(find.byType(TextField)).controller!.text,
              isEmpty);
          expect(find.text('other context'), findsOneWidget);
          expect(
              find.descendant(
                  of: find.byKey(ValueKey('highlighted-call')),
                  matching: find.text('fire on main')),
              findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('search stops after its page limit and can continue',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = calls(40, 10000)
          ..olderPages = [
            for (var i = 1; i <= 18; i++) calls(5, 9000 - i * 10)
          ];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(api.calls, hasLength(1));

          await tester.enterText(find.byType(TextField), 'nothing matches');
          await tester.pumpAndSettle();
          expect(api.calls, hasLength(1 + 12));
          expect(find.text('Search Further Back'), findsOneWidget);

          await tester.tap(find.text('Search Further Back'));
          await tester.pumpAndSettle();
          // Six pages remain, then one empty page marks the end of history.
          expect(api.calls, hasLength(1 + 12 + 6 + 1));
          expect(find.text('No older calls.'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a reconnect after a long gap leaves no hole in the list',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = calls(40, 1000)
          ..olderPages = [];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          api.latestCalls = calls(40, 9000); // Nothing overlaps with 961-1000.
          await reconnectByResuming(tester);
          expect(api.streams, hasLength(2));

          final state = tester.state(find.byType(ListenerPage)) as dynamic;
          final ids = (state.callData as List).map((c) => c['id']);
          expect(ids, contains('c9000'));
          expect(ids, isNot(contains('c1000')));
          expect(state.hasMoreCalls, isTrue);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a reconnect after a short gap keeps what is loaded',
          (tester) async {
        final api = FakeApi()..latestCalls = calls(40, 1000);
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));

          api.latestCalls = calls(40, 1010); // Overlaps, and adds ten new calls.
          await reconnectByResuming(tester);

          final state = tester.state(find.byType(ListenerPage)) as dynamic;
          expect(state.callData, hasLength(50));

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('returning to the app reconnects at once and catches up',
          (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          final fetches = api.calls.length;

          api.latestCalls = [
            call('missed', 500, transcript: {'text': 'while asleep'})
          ];
          await reconnectByResuming(tester);

          expect(api.streams, hasLength(2));
          expect(api.calls.length, greaterThan(fetches));
          expect(find.text('while asleep'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('favorites are reachable from the stream page',
          (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.tap(find.byIcon(Icons.favorite_border));
          await tester.pump();
          expect(find.text('No favorites yet.'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.favorite));
          await tester.pump();
          expect(find.text('Search Calls'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('opening a favorite from a stream closes that stream',
          (tester) async {
        final api = FakeApi();
        SharedPreferences.setMockInitialValues({
          'favorites': jsonEncode([
            {
              'systemId': 'sys',
              'talkgroups': [talkgroup(2, 'Fire')]
            }
          ]),
        });
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.tap(find.byIcon(Icons.favorite_border));
          await tester.pump();
          await tester.tap(find.text('Fire'));
          await tester.pumpAndSettle();

          expect(find.byType(ListenerPage), findsOneWidget);
          expect(api.streams, hasLength(2));
          expect(api.streams.first.hasListener, isFalse);
          expect(api.streams.last.hasListener, isTrue);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('the call a notification was about is highlighted',
          (tester) async {
        final api = FakeApi()..latestCalls = [call('a', 20), call('b', 10)];
        await http.runWithClient(() async {
          await pumpApp(
              tester,
              ListenerPage(
                selectedTalkgroups: selected,
                currentSystem: 'sys',
                highlightCallId: 'b',
              ));
          final card = tester.widget<Card>(
              find.byKey(ValueKey('highlighted-call')));
          expect(card.shape, isA<RoundedRectangleBorder>());
          expect(find.byKey(ValueKey('highlighted-call')), findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      // Enough calls that most are off screen.
      List<Map<String, dynamic>> manyCalls(String prefix, int newest) => [
            for (var i = 0; i < 30; i++)
              call('$prefix$i', newest - i * 10, transcript: {'text': '$prefix$i'})
          ];

      testWidgets('a notification for an older call loads back and scrolls to it',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = manyCalls('new', 10000)
          ..olderPages = [manyCalls('old', 9000), manyCalls('older', 8000)];
        await http.runWithClient(() async {
          await pumpApp(
              tester,
              ListenerPage(
                selectedTalkgroups: selected,
                currentSystem: 'sys',
                highlightCallId: 'old25',
                highlightStartTime: 9000 - 250,
              ));
          await tester.pumpAndSettle();

          // Being near the end of the list then loads the next page as
          // usual, but the call stays in view.
          final card = find.byKey(ValueKey('highlighted-call'));
          expect(card, findsOneWidget);
          final screen = tester.getRect(find.byType(ListView));
          final rect = tester.getRect(card);
          expect(rect.top, greaterThanOrEqualTo(screen.top));
          expect(rect.bottom, lessThanOrEqualTo(screen.bottom));
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a notification call that is gone stops the search once past it',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = manyCalls('new', 10000)
          ..olderPages = [manyCalls('old', 9000), manyCalls('older', 8000)];
        await http.runWithClient(() async {
          await pumpApp(
              tester,
              ListenerPage(
                selectedTalkgroups: selected,
                currentSystem: 'sys',
                highlightCallId: 'missing',
                highlightStartTime: 8950,
              ));
          await tester.pumpAndSettle();

          expect(find.text("Couldn't find the call from that notification."),
              findsOneWidget);
          expect(
              api.calls.where(
                  (c) => c.url.queryParameters.containsKey('before_ts')),
              hasLength(1));
          // Still at the top, where the user left it.
          expect(find.text('new0'), findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('call cards are labeled for screen readers', (tester) async {
        final semantics = tester.ensureSemantics();
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'hello'})];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.byTooltip('More actions'), findsNothing);
          expect(find.byTooltip('Play call'), findsOneWidget);
          expect(
              tester.getSemantics(find.text('hello')),
              isSemantics(
                  hasLongPressAction: true,
                  onLongPressHint: 'show call actions'));

          await tester.tap(find.byTooltip('Play call'));
          await tester.pump();
          expect(find.byTooltip('Stop call'), findsOneWidget);
          await leave(tester);
        }, () => api.client);
        semantics.dispose();
      });

      testWidgets('a failed load offers a working retry', (tester) async {
        final api = FakeApi()..failCalls = true;
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.text("Couldn't load calls."), findsOneWidget);

          api
            ..failCalls = false
            ..latestCalls = [call('a', 10, transcript: {'text': 'back'})];
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
          expect(find.text('back'), findsOneWidget);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('the favorites button goes away once favorited',
          (tester) async {
        final api = FakeApi();
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.tap(find.text('Add to Favorites'));
          await tester.pump();
          expect(find.text('Add to Favorites'), findsNothing);

          await leave(tester);
        }, () => api.client);
      });

      testWidgets('tapping or choosing Open in Timeline highlights a stream call',
          (tester) async {
        useTallScreen(tester);
        final api = FakeApi()
          ..latestCalls = [call('a', 20, transcript: {'text': 'older call'}),
            call('b', 30, transcript: {'text': 'newer call'})];
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          expect(find.byKey(ValueKey('highlighted-call')), findsNothing);

          await tester.tap(find.text('older call'));
          await tester.pumpAndSettle();
          expect(
              find.descendant(
                  of: find.byKey(ValueKey('highlighted-call')),
                  matching: find.text('older call')),
              findsOneWidget);

          await tester.longPress(find.text('newer call'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(Key('call-action-open-timeline')));
          await tester.pumpAndSettle();
          expect(
              find.descendant(
                  of: find.byKey(ValueKey('highlighted-call')),
                  matching: find.text('newer call')),
              findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a long press copies the call ID', (tester) async {
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'hello'})];
        String? copied;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform,
            (methodCall) async {
          if (methodCall.method == 'Clipboard.setData') {
            copied = (methodCall.arguments as Map)['text'];
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(
            SystemChannels.platform, null));
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.longPress(find.text('hello'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Copy Call ID'));
          await tester.pumpAndSettle();
          expect(copied, 'a');
          expect(find.text('Call ID copied.'), findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a long press copies the audio link', (tester) async {
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'hello'})];
        String? copied;
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform,
            (methodCall) async {
          if (methodCall.method == 'Clipboard.setData') {
            copied = (methodCall.arguments as Map)['text'];
          }
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(
            SystemChannels.platform, null));
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.longPress(find.text('hello'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Copy Audio Link'));
          await tester.pumpAndSettle();
          expect(copied, 'https://audio.clearcutradio.app/sys/1/a.m4a');
          expect(find.text('Audio link copied.'), findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a long press downloads the audio to a chosen file',
          (tester) async {
        final api = FakeApi()
          ..latestCalls = [call('a', 10, transcript: {'text': 'hello'})];
        final files = FakeAudioFiles();
        await http.runWithClient(() async {
          await pumpApp(
              tester,
              ListenerPage(
                selectedTalkgroups: selected,
                currentSystem: 'sys',
                audioFiles: files,
              ));
          await tester.longPress(find.text('hello'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Download Audio'));
          await tester.pumpAndSettle();
          expect(files.saved['a.m4a'], [1, 2, 3]);
          expect(files.types['a.m4a'], 'audio/mp4');
          expect(find.text('Audio saved.'), findsOneWidget);

          files.saved.clear();
          api.audioMissing = true;
          await tester.longPress(find.text('hello'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Download Audio'));
          await tester.pumpAndSettle();
          expect(files.saved, isEmpty);
          expect(find.text("Couldn't download that call's audio."),
              findsOneWidget);
          await leave(tester);
        }, () => api.client);
      });

      testWidgets('a long press saves a corrected transcript', (tester) async {
        final api = FakeApi()
          ..latestCalls = [
            call('a', 10, transcript: {'text': 'engine for to scene'})
          ];
        TranscriptCorrections.url = 'https://relay.test/v1/corrections';
        addTearDown(() => TranscriptCorrections.url = correctionsUrl);
        await http.runWithClient(() async {
          await pumpApp(tester,
              ListenerPage(selectedTalkgroups: selected, currentSystem: 'sys'));
          await tester.longPress(find.text('engine for to scene'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Correct Transcript'));
          await tester.pumpAndSettle();

          // Nothing to submit until the transcript is changed.
          final submit = find.widgetWithText(TextButton, 'Submit');
          expect(tester.widget<TextButton>(submit).onPressed, isNull);
          await tester.enterText(
              find.byType(TextField).last, 'engine four to scene');
          await tester.pump();
          await tester.tap(submit);
          await tester.pumpAndSettle();
          expect(find.text('Correction submitted'), findsOneWidget);

          // Sent without an access key, and no longer waiting on the phone.
          final request = api.correctionRequests.single;
          expect(request.headers['Authorization'], isNull);
          final sent = jsonDecode(request.body);
          expect(sent['installId'], startsWith('i'));
          expect(sent['callId'], 'a');
          expect(sent['systemId'], 'sys');
          expect(sent['talkgroupId'], 1);
          expect(sent['audioFile'], 'audio/sys/1/a.m4a');
          expect(sent['originalTranscript'], 'engine for to scene');
          expect(sent['correctedTranscript'], 'engine four to scene');
          expect(await TranscriptCorrections.pending(), isEmpty);
          await leave(tester);
        }, () => api.client);
      });
    });
  });

  group('advanced search', () {
    Future<void> pumpSearch(WidgetTester tester) async {
      await tester.pumpWidget(ChangeNotifierProvider(
        create: (_) => MyAppState(),
        child: MaterialApp(home: Scaffold(body: AdvancedSearch())),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> chooseDispatch(WidgetTester tester) async {
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test System').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dispatch'));
      await tester.pumpAndSettle();
    }

    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(SizedBox());
      await tester.pump(Duration(seconds: 1));
    }

    test('picked times keep their minutes, and a reversed range is rejected',
        () {
      final start = DateTime(2026, 11, 1, 14, 30);
      final end = DateTime(2026, 11, 1, 16, 0);
      final range = searchRange(start, end, DateTime(2026, 11, 5));
      expect(range.start, start.millisecondsSinceEpoch ~/ 1000);
      expect(range.end, end.millisecondsSinceEpoch ~/ 1000 + 60);

      final endOnly = searchRange(null, end, DateTime(2026, 11, 5));
      expect(endOnly.start,
          end.subtract(Duration(days: 1)).millisecondsSinceEpoch ~/ 1000);
      expect(endOnly.end, end.millisecondsSinceEpoch ~/ 1000 + 60);

      final now = DateTime(2026, 11, 5, 12, 0);
      final recent = searchRange(null, null, now);
      expect(recent.end, now.millisecondsSinceEpoch ~/ 1000);
      expect(recent.start, recent.end - 24 * 60 * 60);

      expect(() => searchRange(end, start, now), throwsArgumentError);
    });

    testWidgets('shows transcript text and pages through the range',
        (tester) async {
      useTallScreen(tester);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [call('a', now - 60, transcript: {'text': 'fire on main'})],
          [call('b', now - 120, transcript: 'smoke visible')],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        expect(find.text('fire on main'), findsOneWidget);
        expect(find.text('smoke visible'), findsOneWidget);
        expect(find.textContaining('{text:'), findsNothing);

        final requests = api.calls
            .where((r) => r.url.queryParameters.containsKey('after_ts'))
            .toList();
        expect(requests, hasLength(3));
        final first = requests.first.url.queryParameters;
        expect(first['system'], 'sys');
        expect(first['talkgroup'], '1');
        expect(int.parse(first['before_ts']!),
            greaterThan(int.parse(first['after_ts']!)));
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('a keyword filters the results', (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [
            call('a', now - 60, transcript: {'text': 'engine 12 responding'}),
            call('b', now - 120, transcript: {'text': 'nothing here'}),
          ],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.enterText(find.byType(TextField).last, 'engine');
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        expect(find.text('engine 12 responding'), findsOneWidget);
        expect(find.text('nothing here'), findsNothing);
        expect(find.textContaining('1 call matching "engine"'), findsOneWidget);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('a keyword does not match other transcript fields',
        (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [
            call('a', now - 60, transcript: {
              'text': 'engine 12 responding',
              'audioFile': 'audio/a.m4a',
            }),
          ],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.enterText(find.byType(TextField).last, 'm4a');
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        expect(find.textContaining('No calls match'), findsOneWidget);
        expect(find.textContaining('engine 12'), findsNothing);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('tapping a result opens that call in the timeline and back returns',
        (tester) async {
      useTallScreen(tester);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final matched = call('a', now - 60, transcript: {'text': 'fire on main'});
      final api = FakeApi()
        ..latestCalls = [matched]
        ..rangePages = [
          [matched],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('fire on main'));
        await tester.pumpAndSettle();
        expect(find.byType(ListenerPage), findsOneWidget);
        expect(find.byKey(ValueKey('highlighted-call')), findsOneWidget);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ListenerPage), findsNothing);
        expect(find.text('fire on main'), findsOneWidget);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('results play and long-press for the call actions',
        (tester) async {
      useTallScreen(tester);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [call('a', now - 60, transcript: {'text': 'fire on main'})],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Play call'));
        await tester.pump();
        expect(find.byTooltip('Stop call'), findsOneWidget);

        await tester.longPress(find.text('fire on main'));
        await tester.pumpAndSettle();
        expect(find.text('Copy Call ID'), findsOneWidget);
        expect(find.text('Copy Audio Link'), findsOneWidget);
        expect(find.text('Download Audio'), findsOneWidget);
        expect(find.text('Correct Transcript'), findsOneWidget);

        await tester.tapAt(const Offset(400, 50));
        await tester.pumpAndSettle();
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('the parameters collapse to show the results',
        (tester) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [call('a', now - 60, transcript: {'text': 'fire on main'})],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        expect(find.text('Search parameters'), findsOneWidget);
        expect(find.text('Search talkgroups'), findsNothing);
        expect(find.byType(DropdownButtonFormField<String>), findsNothing);
        expect(find.text('fire on main'), findsOneWidget);

        await tester.tap(find.text('Search parameters'));
        await tester.pumpAndSettle();
        expect(find.text('Search talkgroups'), findsOneWidget);
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('results sort newest or oldest first', (tester) async {
      useTallScreen(tester);
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final api = FakeApi()
        ..rangePages = [
          [
            call('old', now - 120, transcript: {'text': 'older call'}),
            call('new', now - 60, transcript: {'text': 'newer call'}),
          ],
          [],
        ];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await chooseDispatch(tester);
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();

        // The API order isn't trusted: the default is newest first.
        expect(tester.getTopLeft(find.text('newer call')).dy,
            lessThan(tester.getTopLeft(find.text('older call')).dy));

        await tester.tap(find.text('Newest first'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Oldest first'));
        await tester.pumpAndSettle();
        expect(find.text('Oldest first'), findsOneWidget);
        expect(tester.getTopLeft(find.text('older call')).dy,
            lessThan(tester.getTopLeft(find.text('newer call')).dy));
        await leave(tester);
      }, () => api.client);
    });

    testWidgets('a favorite fills its system and talkgroups', (tester) async {
      SharedPreferences.setMockInitialValues({
        'favorites': jsonEncode([
          favoriteOf(1),
          {
            'systemId': 'other',
            'talkgroups': [talkgroup(9, 'Elsewhere')]
          },
        ]),
      });
      final api = FakeApi()
        ..systems = [
          {'id': 'sys', 'name': 'Test System'},
          {'id': 'other', 'name': 'Other System'},
        ]
        ..talkgroupsBySystem['other'] = [talkgroup(9, 'Elsewhere')];
      await http.runWithClient(() async {
        await pumpSearch(tester);
        await tester.tap(find.text('Choose from favorites'));
        await tester.pumpAndSettle();
        expect(find.text('Favorites'), findsOneWidget);
        await tester.tap(find.text('Elsewhere'));
        await tester.pumpAndSettle();

        expect(find.text('Other System'), findsOneWidget);
        expect(find.text('Talkgroups (1 chosen)'), findsOneWidget);
        expect(find.text('Elsewhere'), findsWidgets);
        expect(find.byType(Checkbox), findsOneWidget);
        expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
        await leave(tester);
      }, () => api.client);
    });
  });

  group('app', () {
    testWidgets('back at the root asks before exiting', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform,
          (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final api = FakeApi();
      await http.runWithClient(() async {
        await tester.pumpWidget(MyApp());
        await tester.pumpAndSettle();

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.text('Exit app?'), findsOneWidget);
        expect(calls.where((c) => c.method == 'SystemNavigator.pop'), isEmpty);

        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.text('Exit app?'), findsNothing);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Exit'));
        await tester.pumpAndSettle();
        expect(
            calls.where((c) => c.method == 'SystemNavigator.pop'), hasLength(1));
      }, () => api.client);
    });
  });
}
