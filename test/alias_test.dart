import 'package:clearcut_core/call_utils.dart';
import 'package:clearcut_mobile/pages/call_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _call(List<Map<String, dynamic>> sources) => {
      'id': 'call-1',
      'talkgroup': 1,
      'startTime': 100,
      'endTime': 102,
      'audioFile': 'audio/sys/1/call-1.m4a',
      'transcript': 'Engine 12 responding.',
      'sourceList': sources,
    };

void main() {
  test('manual aliases take precedence over OTA aliases and IDs', () {
    final labels = callSourceLabels(
      _call([
        {
          'source': 2271217,
          'otaAlias': 'AMR17',
          'position': 0,
        },
        {
          'source': 2241020,
          'otaAlias': null,
          'position': 1,
        },
        {
          'source': 2271193,
          'otaAlias': 'AMR093',
          'position': 2,
        },
        {
          'source': 0,
          'otaAlias': 'GATE_DO',
          'position': 3,
        },
        {
          'source': 0,
          'otaAlias': null,
          'position': 4,
        },
      ]),
      aliases: {
        '2271217': 'Contact 1',
        '2241020': 'Contact 2',
        '2271193': 'AMR093',
      },
    );

    expect(labels, [
      'Contact 1 - AMR17 (ID 2271217)',
      'Contact 2 (ID 2241020)',
      'AMR093 (ID 2271193)',
      'GATE_DO',
    ]);
  });

  test('aliases of source 0 are ignored', () {
    expect(
      callSourceLabels(
        _call([
          {'source': 0, 'otaAlias': null, 'position': 0},
        ]),
        aliases: {'0': 'Do not show'},
      ),
      isEmpty,
    );
  });

  testWidgets('call card uses the manual alias through its aliases map',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CallCard(
          call: _call([
            {'source': 2271217, 'otaAlias': 'AMR17', 'position': 0},
          ]),
          talkgroupName: 'Dispatch',
          aliases: const {'2271217': 'Contact 1'},
          onPlay: () {},
          onTranscribe: () {},
          onLongPress: () {},
        ),
      ),
    ));

    expect(find.text('Contact 1 - AMR17 (ID 2271217)'), findsOneWidget);
  });
}
