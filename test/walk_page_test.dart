import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/main.dart';

void main() {
  testWidgets(
    'Backtracking retraces the path while both headings stay forward',
    (tester) async {
      const motion = MethodChannel('druva/walk');
      const info = MethodChannel('druva/info');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        info,
        (call) async => call.method == 'walkRates' ? <int>[40, 40] : null,
      );
      messenger.setMockMethodCallHandler(motion, (_) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(info, null);
        messenger.setMockMethodCallHandler(motion, null);
      });
      await tester.binding.setSurfaceSize(const Size(390, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const DruvaApp());
      await tester.pump();
      await tester.tap(find.text('Start walk'));
      await tester.pump();

      expect(find.text('Arrow · phone pointing'), findsOneWidget);
      expect(find.text('Chevron · travel direction'), findsOneWidget);
      // A signed north velocity reverses abruptly. Neither the phone nor the
      // walker's estimated facing changes, including after body-arrow warm-up.
      for (var i = 0; i <= 320; i++) {
        await messenger.handlePlatformMessage(
          motion.name,
          const StandardMethodCodec().encodeSuccessEnvelope([
            1000000000 + i * 25000000,
            0,
            0.0,
            i <= 160 ? 1.0 : -1.0,
            1.57, // Body facing east while phone remains pointed north.
            0.0,
          ]),
          (_) {},
        );
        if (i == 160) {
          await tester.pump();
          expect(find.text('4 m'), findsNWidgets(2));
        }
      }
      await tester.pump();
      expect(find.text('8 m'), findsOneWidget);
      expect(find.text('0 m'), findsOneWidget);
      expect(find.text('3.6 km/h'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'A recovered sensor gap is measured once across warm-up packets',
    (tester) async {
      const channel = MethodChannel('druva/walk');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(const DruvaApp());
      await tester.tap(find.text('Start walk'));
      await tester.pump();
      Future<void> send(int milliseconds, int epoch, double? velocity) async {
        await messenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeSuccessEnvelope([
            milliseconds * 1000000,
            epoch,
            velocity,
            velocity == null ? null : 0.0,
            null,
            0.0,
          ]),
          (_) {},
        );
      }

      await send(1000, 0, 1);
      await send(1100, 0, 1);
      await send(4200, 1, null);
      await send(4400, 1, null);
      await send(5100, 1, 1);
      await send(5200, 1, 1);
      await tester.pump();
      await tester.tap(find.text('Finish'));
      await tester.pump();
      expect(
        find.text('Motion tracking interrupted for 4.0 s.'),
        findsOneWidget,
      );
      expect(find.text('0 m'), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Walk integrates sensor time, shows displacement and handles pause gaps',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const codec = StandardMethodCodec();
      const motion = MethodChannel('druva/walk');
      final starts = <Map>[];
      messenger.setMockMethodCallHandler(motion, (call) async {
        if (call.method == 'listen') starts.add(call.arguments as Map);
        return null;
      });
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
      await tester.tap(find.byTooltip('Show menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Walk settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('40 Hz').first);
      await tester.pump();
      await tester.tap(find.text('Pace heatmap'));
      await tester.tap(find.text('Record sensor trace'));
      await tester.tap(find.text('Save settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Start walk'));
      await tester.pump();
      final traceId = starts.single['captureId'];
      expect(traceId, isA<int>());
      expect(starts.single, {
        'pathHz': 40,
        'headingHz': 10,
        'captureId': traceId,
      });
      await messenger.handlePlatformMessage(
        motion.name,
        codec.encodeSuccessEnvelope([1, 0, null, null, null, 1.57]),
        (_) {},
      );
      await tester.pump();
      expect(find.text('0 m'), findsNWidgets(2));
      await tester.tap(find.text('Speed'));
      await tester.pump();
      expect(find.textContaining('Amber 11 km/h'), findsOneWidget);
      await tester.tap(find.text('Overhead'));
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('3D Trail'));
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
      expect(starts.last['captureId'], traceId);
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
      expect(find.textContaining('Motion tracking interrupted'), findsNothing);
      expect(find.byType(Slider), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      messenger.setMockMethodCallHandler(motion, null);
      await tester.binding.setSurfaceSize(null);
    },
  );
}
