import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/main.dart';
import 'package:ins_druva/trace_map.dart';

void main() {
  testWidgets('Map and switchable instruments fit phone orientations', (
    tester,
  ) async {
    for (final size in [const Size(360, 720), const Size(720, 360)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(const MaterialApp(home: Console()));
      await tester.pump();
      expect(
        tester.getRect(find.byType(TraceMap)).width,
        greaterThan(size.width * 0.65),
      );
      expect(find.text('From origin'), findsOneWidget);
      await tester.tap(find.text('Use km/h'));
      await tester.pump();
      expect(find.text('km/h'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
    await tester.binding.setSurfaceSize(null);
  });
}
