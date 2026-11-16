import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/astra/astra_navigation.dart';
import 'package:ins_druva/astra/astra_assists.dart';
import 'package:ins_druva/indoor_files.dart';
import 'package:ins_druva/indoor_map.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sample = File(IndoorFiles.sampleAsset).readAsStringSync();
  test(
    'geographic adapter rejects malformed rotation and exports metric mesh',
    () {
      final json = jsonDecode(sample) as Map<String, dynamic>;
      expect(astraGeographic(IndoorMap.parse(sample)), isNull);
      json['calibration']['geographic'] = {
        'datum': 'WGS84',
        'origin': {'lat': 11.0, 'lon': 75.0},
        'rotation': {'cos': 0.0, 'sin': -1.0},
        'translationMetres': {'east': 10.0, 'north': 20.0},
        'rmsMetres': .8,
      };
      final map = IndoorMap.parse(jsonEncode(json));
      expect(astraGeographic(map), [11, 75, 0, -1, 10, 20, .8]);
      expect(map.astraMesh.length % 9, 0);
      json['calibration']['geographic']['rotation']['cos'] = 10.0;
      expect(astraGeographic(IndoorMap.parse(jsonEncode(json))), isNull);
    },
  );
  testWidgets(
    'assists sends independent real settings and discloses missing RL',
    (tester) async {
      final messages = <Map<Object?, Object?>>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(AstraSettings.channel, (call) async {
        if (call.method == 'configure')
          messages.add(call.arguments as Map<Object?, Object?>);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(AstraSettings.channel, null),
      );
      final settings = AstraSettings();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AstraAssists(
              settings: settings,
              map: IndoorMap.parse(sample),
            ),
          ),
        ),
      );
      await tester.tap(find.text('GPS assist'));
      await tester.pump();
      expect(messages.last, {'gps': true, 'recovery': true, 'learning': false});
      expect(find.text('Map reference missing'), findsOneWidget);
      await tester.tap(find.text('Map recovery'));
      await tester.pump();
      expect(messages.last['gps'], true);
      expect(messages.last['recovery'], false);
      await tester.tap(find.text('Learning and diagnostics'));
      await tester.pumpAndSettle();
      expect(find.text('RL model unavailable'), findsOneWidget);
      expect(find.textContaining('Which doorway'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
