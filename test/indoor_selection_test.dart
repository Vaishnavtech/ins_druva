import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/indoor_files.dart';
import 'package:ins_druva/indoor_map.dart';
import 'package:ins_druva/indoor_selection.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late IndoorMap map;
  late IndoorSelection selection;
  IndoorFeature place(String id) => map.spots.firstWhere((f) => f.id == id);
  setUp(() {
    map = IndoorMap.parse(File(IndoorFiles.sampleAsset).readAsStringSync());
    selection = IndoorSelection(map);
  });
  tearDown(() => selection.dispose());

  test('Back restores both confirmed locations for a correction', () {
    final entrance = place('entrance'),
        gallery = place('gallery'),
        cafe = place('cafe');
    selection.pick(entrance);
    expect(selection.start, isNull);
    expect(selection.candidate, entrance);
    selection.pick(entrance);
    selection.pick(entrance); // Cannot select the start as the destination.
    expect(selection.candidate, isNull);
    selection.pick(gallery);
    selection.pick(cafe);
    expect(selection.destination, isNull);
    selection.pick(cafe);
    final original = selection.route;
    expect(original!.last, cafe.arrival);
    selection.back();
    expect(selection.candidate, cafe);
    selection.back();
    expect(selection.candidate, entrance);
    selection.pick(entrance);
    expect(selection.candidate, cafe);
    selection.pick(cafe);
    expect(selection.route, same(original));
    selection.back();
    selection.back();
    selection.pick(cafe);
    selection.pick(cafe);
    expect(selection.start, cafe);
    expect(selection.destination, isNull);
    expect(selection.route, isNull);
  });

  testWidgets(
    'a map preview and a card confirm the same choice, even after a delay',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 740));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      var started = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: IndoorSelectionDock(
                selection: selection,
                onStart: () => started = true,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('From'));
      await tester.pumpAndSettle();
      final entrance = place('entrance');
      selection.pick(
        entrance,
      ); // First tap on the map highlights the same card.
      await tester.pump(const Duration(seconds: 10));
      final entranceCard = find.descendant(
        of: find.byType(ListView),
        matching: find.text(entrance.name),
      );
      expect(
        tester
            .getSize(
              find
                  .ancestor(of: entranceCard, matching: find.byType(InkWell))
                  .first,
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(entranceCard);
      await tester.pumpAndSettle();
      expect(selection.step, IndoorSelectionStep.to);
      expect(selection.trayOpen, false);
      await tester.tap(find.text('To'));
      await tester.pumpAndSettle();
      final lecture = place('lecture');
      final lectureCard = find.descendant(
        of: find.byType(ListView),
        matching: find.text(lecture.name),
      );
      await tester.dragUntilVisible(
        lectureCard,
        find.byType(ListView),
        const Offset(-125, 0),
      );
      await tester.pumpAndSettle();
      await tester.tap(lectureCard);
      await tester.pumpAndSettle();
      expect(selection.destination, isNull);
      selection.pick(lecture); // Confirm on the map.
      await tester.pumpAndSettle();
      expect(find.text('30 m · about 1 min walk'), findsOneWidget);
      await tester.tap(find.text('Start guidance'));
      expect(started, true);
      expect(tester.takeException(), isNull);
    },
  );
}
