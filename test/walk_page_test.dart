import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/main.dart';

void main() {
  testWidgets(
    'Walk integrates sensor time, shows displacement and handles pause gaps',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const codec = StandardMethodCodec();
      const motion = MethodChannel('druva/walk');
      messenger.setMockMethodCallHandler(motion, (_) async => null);
      Future<void> sample(int t, double vx) async {
        await messenger.handlePlatformMessage(
          motion.name,
          codec.encodeSuccessEnvelope([t, 0, vx, 0.0, 0.0, 1.0]),
          (_) {},
        );
        await tester.pump();
      }

      await tester.binding.setSurfaceSize(const Size(390, 800));
      await tester.pumpWidget(const DruvaApp());
      expect(find.text('Start walk'), findsOneWidget);
      await tester.tap(find.text('Start walk'));
      await tester.pump();
      for (var i = 0; i < 11; i++) {
        await sample(100000000 * i, 2);
      }
      expect(find.text('7.2 km/h'), findsOneWidget);
      expect(find.text('2 m'), findsNWidgets(2));
      await tester.tap(find.text('Pause'));
      await tester.pump();
      await tester.tap(find.text('Resume'));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await sample(30000000000 + 100000000 * i, -2);
      }
      expect(find.text('3 m'), findsOneWidget);
      expect(find.text('1 m'), findsOneWidget);
      await tester.tap(find.text('From start'));
      await tester.pump();
      await tester.tap(find.text('Finish'));
      await tester.pump();
      expect(find.text('Walk summary'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      messenger.setMockMethodCallHandler(motion, null);
      await tester.binding.setSurfaceSize(null);
    },
  );
}
