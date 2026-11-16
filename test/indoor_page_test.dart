import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/indoor_files.dart';
import 'package:ins_druva/indoor_hud.dart';
import 'package:ins_druva/indoor_map.dart';
import 'package:ins_druva/main.dart';

void main() {
  testWidgets('Walk opens indoor guidance and Back stops its sensor stream', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final floor = File(IndoorFiles.sampleAsset).readAsBytesSync();
    final map = IndoorMap.parse(utf8.decode(floor));
    const astra = MethodChannel('astra/control');
    const estimates = MethodChannel('astra/estimates');
    final astraCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(astra, (call) async {
      astraCalls.add(call);
      if (call.method == 'settings')
        return {'gps': false, 'recovery': true, 'learning': false};
      return null;
    });
    messenger.setMockMethodCallHandler(estimates, (_) async => null);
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
      messenger.setMockMethodCallHandler(astra, null);
      messenger.setMockMethodCallHandler(estimates, null);
    });

    await tester.pumpWidget(const DruvaApp());
    await tester.tap(find.text('Indoor navigation'));
    await tester.pumpAndSettle();
    expect(find.text('Courtyard Pavilion'), findsOneWidget);
    expect(
      tester
          .getSize(
            find.ancestor(
              of: find.text('Courtyard Pavilion'),
              matching: find.byType(IndoorGlass),
            ),
          )
          .height,
      lessThan(100),
    );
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
    expect(
      tester.getSize(find.byType(TurnBanner)).height,
      inInclusiveRange(68, 100),
    );
    expect(calls.single.method, 'listen');
    expect(calls.single.arguments['indoor'], true);
    expect(astraCalls.where((c) => c.method == 'start').length, 1);
    expect(find.text('Assists'), findsOneWidget);

    for (var i = 0; i < 38; i++) {
      final t = 1000000000 + i * 100000000;
      await messenger.handlePlatformMessage(
        walk.name,
        const StandardMethodCodec().encodeSuccessEnvelope([
          t,
          0,
          1.0,
          0.2,
          null,
          0.0,
          true,
          true,
          t,
        ]),
        (_) {},
      );
      final point = map.spots
          .firstWhere((s) => s.name == (i < 20 ? 'Main entrance' : 'Reception'))
          .arrival;
      await messenger.handlePlatformMessage(
        estimates.name,
        const StandardMethodCodec().encodeSuccessEnvelope({
          'estimate': [
            point.dx,
            point.dy,
            1,
            0,
            .5,
            i * .1,
            0.0,
            0.0,
            0.0,
            0.0,
            0.0,
            0,
            0,
            0,
            null,
          ],
          'gpsStatus': 'Off',
        }),
        (_) {},
      );
    }
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Destination nearby'), findsWidgets);
    expect(
      tester.getSize(find.byType(TurnBanner)).height,
      inInclusiveRange(68, 100),
    );
    await tester.tap(find.text('Finish'));
    await tester.pumpAndSettle();
    expect(find.text('Walk complete'), findsOneWidget);
    expect(find.text('Navigate again'), findsOneWidget);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Start walk'), findsOneWidget);
    expect(calls.last.method, 'cancel');
    expect(astraCalls.where((c) => c.method == 'stop'), isNotEmpty);
  });
}
