import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/engine.dart';

void main() {
  test('Top-edge steps smooth wrist turns and follow a sustained corner', () {
    final e = NavigatorEngine(stepLength: 0.7, calibrationSeconds: 1)
      ..phase = Phase.calibrating;
    var ns = 0;
    void sample(double vertical, [double spin = 0]) {
      ns += 10000000;
      e.add(4, ns, Vector3(0, 0, spin));
      e.add(1, ns, Vector3(0, 0, 9.81 + vertical));
    }

    void step({bool wrist = false}) {
      for (var i = 0; i < 50; i++) {
        sample(
          -2 * math.sin(i * math.pi / 25),
          wrist && i >= 23 && i < 33 ? (i < 28 ? 5 : -5) : 0,
        );
      }
    }

    for (var i = 0; i < 160; i++) {
      sample(0);
    }
    for (var i = 0; i < 6; i++) {
      step(wrist: true);
    }
    expect(e.steps, 6);
    expect(e.position.x.abs(), lessThan(0.15));
    expect(e.position.y, closeTo(4.2, 0.02));
    final corner = e.position.clone();
    for (var i = 0; i < 50; i++) {
      sample(0, math.pi);
    }
    for (var i = 0; i < 60; i++) {
      sample(0);
    }
    expect(e.position, corner);
    for (var i = 0; i < 4; i++) {
      step();
    }
    expect(e.steps, 10);
    expect(e.position.x - corner.x, closeTo(-2.8, 0.03));
    for (var i = 0; i < 200; i++) {
      sample(0);
    }
    expect(e.velocity.length, 0);
  });
  test('A four-sided walk closes and a vertical top edge holds heading', () {
    final e = NavigatorEngine(stepLength: 0.7);
    for (var side = 0; side < 4; side++) {
      final pose = Attitude.identity().advance(Vector3(0,0,1), side * math.pi / 2);
      for (var tick = 0; tick < 380; tick++) {
        final ns = (side * 380 + tick) * 10000000;
        e.updateWalkHeading(pose, 0.01, ns);
        final pulse = tick < 180 ? 0 : -2 * math.sin((tick - 180) * math.pi / 25);
        e.updateWalk(e.gravity + pulse, 0.01, ns);
      }
    }
    expect(e.steps, 16);
    expect(e.groundDistance, closeTo(11.2, 0.001));
    expect(e.position.length, lessThan(0.025));
    final heading = e.walkHeading;
    e.updateWalkHeading(Attitude.identity().advance(Vector3(1,0,0), math.pi / 2), 0.01, 16000000000);
    expect(e.topEdgeReliable, isFalse);
    expect(e.walkHeading, heading);
  });
}
