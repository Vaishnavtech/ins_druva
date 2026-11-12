import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/indoor_files.dart';
import 'package:ins_druva/main.dart';

void main() {
  testWidgets('Walk opens indoor guidance and Back stops its sensor stream', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final floor = File(IndoorFiles.sampleAsset).readAsBytesSync();
    messenger.setMockMethodCallHandler(IndoorFiles.channel, (call) async {
      expect(call.method, 'last');
      return floor;
    });
    const walk = MethodChannel('druva/walk');
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(walk, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(IndoorFiles.channel, null);
      messenger.setMockMethodCallHandler(walk, null);
    });

    await tester.pumpWidget(const DruvaApp());
    await tester.tap(find.text('Indoor navigation'));
    await tester.pumpAndSettle();
    expect(find.text('Courtyard Pavilion'), findsOneWidget);
    final startGuidance = find.text('Start guidance');
    await tester.scrollUntilVisible(find.text('Preview route'), 120);
    await tester.tap(find.text('Preview route'));
    await tester.pumpAndSettle();
    expect(find.text('Route preview'), findsOneWidget);
    expect(calls, isEmpty);
    await tester.scrollUntilVisible(find.text('Edit route'), 120);
    await tester.tap(find.text('Edit route'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(startGuidance, 120);
    await tester.tap(startGuidance);
    await tester.pumpAndSettle();
    expect(find.text('End guidance'), findsOneWidget);
    expect(calls.single.method, 'listen');
    expect(calls.single.arguments['indoor'], true);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Start walk'), findsOneWidget);
    expect(calls.last.method, 'cancel');
  });
}
