import 'dart:io';
import 'package:flutter/material.dart';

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
    await tester.tap(find.text('From'));
    await tester.pumpAndSettle();
    Future<void> choose(String name) async {
      final card = find.descendant(
        of: find.byType(ListView),
        matching: find.text(name),
      );
      await tester.tap(card);
      await tester.pumpAndSettle();
      await tester.tap(card);
      await tester.pumpAndSettle();
    }

    await choose('Main entrance');
    await tester.tap(find.text('To'));
    await tester.pumpAndSettle();
    await choose('Reception');
    expect(calls, isEmpty);
    await tester.tap(find.text('Start guidance'));
    await tester.pumpAndSettle();
    expect(find.text('End navigation'), findsOneWidget);
    expect(calls.single.method, 'listen');
    expect(calls.single.arguments['indoor'], true);

    for (var i = 0; i < 38; i++) {
      final t = 1000000000 + i * 100000000;
      await messenger.handlePlatformMessage(
        walk.name,
        const StandardMethodCodec().encodeSuccessEnvelope([
          t, 0, 1.0, 0.2, null, 0.0, true, true, t,
        ]),
        (_) {},
      );
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Are you at Reception?'), findsOneWidget);
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(find.text('Walk complete'), findsOneWidget);
    expect(find.text('Navigate again'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Start walk'), findsOneWidget);
    expect(calls.last.method, 'cancel');
  });
}
