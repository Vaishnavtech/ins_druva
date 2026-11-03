import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/engine.dart';

void main() {
  test('Offset accelerometer timestamps preserve rotation and translation', () {
    for (final forward in [0.0, 1.0]) {
      final engine = NavigatorEngine(calibrationSeconds: 1, restUpdates: false)
        ..phase = Phase.calibrating;
      var ns = 0;
      for (int i = 0; i < 150; i++) {
        ns += 10000000;
        engine.add(4, ns, Vector3.zero());
        engine.add(1, ns + 4000000, Vector3(0, 0, 9.81));
      }
      for (int i = 1; i <= 100; i++) {
        ns += 10000000;
        engine.add(4, ns, Vector3(0, 1, 0));
        final angle = i * 0.01 + 0.004;
        engine.add(
          1,
          ns + 4000000,
          Vector3(
            forward * math.cos(angle) - 9.81 * math.sin(angle),
            0,
            forward * math.sin(angle) + 9.81 * math.cos(angle),
          ),
        );
      }
      expect(engine.position.x, closeTo(forward * 0.5, 1e-8));
      expect(engine.position.z, closeTo(0, 1e-8));
    }
  });
  test(
    'Vehicle retains cruise speed through a turn and stops after braking',
    () {
      final e = NavigatorEngine(calibrationSeconds: 1, restUpdates: false)
        ..phase = Phase.calibrating;
      var ns = 0;
      void run(int samples, double acceleration, double yawRate) {
        for (int i = 0; i < samples; i++) {
          ns += 10000000;
          e.add(4, ns, Vector3(0, 0, yawRate));
          e.add(1, ns, Vector3(acceleration, 0, 9.81));
        }
      }

      run(150, 0, 0);
      run(100, 1, 0);
      run(300, 0, 0);
      expect(e.velocity.x, closeTo(1, 1e-8));
      expect(e.position.x, closeTo(3.5, 1e-8));
      expect(e.peakAcceleration, closeTo(1, 1e-8));
      // Rotate the device as the vehicle coasts, then brake in world -X.
      run(100, 0, math.pi);
      run(100, 1, 0);
      expect(e.velocity.length, closeTo(0, 1e-8));
      expect(e.position.x, closeTo(5, 1e-8));
    },
  );
  test("Stationary tilt correction recovers across mounting orientations", () {
    for (final up in [
      Vector3(1, 2, 3),
      Vector3(-2, 1, -3),
      Vector3(0, 0, -1),
    ]) {
      final gravity = up.normalized() * 9.81;
      final e = NavigatorEngine(calibrationSeconds: 1)
        ..phase = Phase.calibrating;
      var ns = 0;
      void sample() {
        ns += 10000000;
        e.add(4, ns, Vector3.zero());
        e.add(1, ns, gravity);
      }

      for (var i = 0; i < 120; i++) {
        sample();
      }
      // Inject three degrees of roll error while the device remains stationary.
      final halfAngle = math.pi / 120;
      e.attitude =
          Attitude(math.cos(halfAngle), Vector3(math.sin(halfAngle), 0, 0)) *
          e.attitude;
      for (var i = 0; i < 1000; i++) {
        sample();
      }
      expect(e.resting, isTrue);
      expect(e.groundDistance, lessThan(0.05));
      expect(e.linear.length, lessThan(0.003));
      expect(e.velocity.length, 0);
    }
  });
  test(
    'Compass aligns tilted phone and corrects yaw without moving origin',
    () {
      final e = NavigatorEngine(calibrationSeconds: 1)
        ..phase = Phase.calibrating;
      var ns = 0;
      void sample(Vector3 field, {int accuracy = 3}) {
        ns += 10000000;
        e.add(2, ns, field, accuracy: accuracy);
        e.add(4, ns, Vector3.zero());
        e.add(1, ns, Vector3(0, 9.81, 0));
      }

      final north = Vector3(25, -40, 0);
      for (var i = 0; i < 120; i++) {
        sample(north);
      }
      expect(e.magneticFrame, isTrue);
      expect(e.attitude.yaw, closeTo(math.pi / 2, 1e-8));
      final last = e.lastCompassUpdate;
      sample(Vector3(0, -40, 25));
      sample(north, accuracy: 0);
      expect(e.lastCompassUpdate, last);
      for (var i = 0; i < 400; i++) {
        sample(Vector3(24, -40, 5));
      }
      expect((e.attitude.yaw - math.pi / 2).abs(), inExclusiveRange(0.05, 0.2));
      expect(e.position.length, closeTo(0, 1e-8));
    },
  );
  test('Same out-and-back stream compares bias drift at both stops', () {
    final aided = NavigatorEngine()..phase = Phase.calibrating;
    final raw = NavigatorEngine(restUpdates: false)..phase = Phase.calibrating;
    var ns = 0;
    void run(int count, double acceleration, double bias) {
      for (var i = 0; i < count; i++) {
        ns += 10000000;
        for (final e in [raw, aided]) {
          e.add(4, ns, Vector3(0, bias, 0));
          e.add(1, ns, Vector3(acceleration, 0, 9.81));
        }
      }
    }

    run(450, 0, 0);
    run(400, 0, 0.004);
    expect(aided.resting, isTrue);
    expect(aided.attitude.pitch.abs(), lessThan(raw.attitude.pitch.abs()));
    expect(aided.gyroAdjustment.y, greaterThan(0));
    run(100, 1, 0.004);
    expect(aided.resting, isFalse);
    run(100, -1, 0.004);
    run(200, 0, 0.004);
    expect((aided.position.x - 1).abs(), lessThan((raw.position.x - 1).abs()));
    run(100, -1, 0.004);
    run(100, 1, 0.004);
    run(300, 0, 0.004);
    expect(aided.velocity.length, 0);
    expect(aided.position.length, lessThan(raw.position.length));
    expect(aided.position.length, greaterThan(0));
  });
  test('Rotating in place preserves the origin under ideal measurements', () {
    final e = NavigatorEngine(calibrationSeconds: 3)..phase = Phase.calibrating;
    var ns = 0;
    for (var i = 0; i < 320; i++) {
      ns += 10000000;
      e.add(4, ns, Vector3.zero());
      e.add(1, ns, Vector3(0, 0, 9.81));
    }
    for (var i = 1; i <= 100; i++) {
      ns += 10000000;
      final angle = i * math.pi / 200;
      e.add(4, ns, Vector3(0, math.pi / 2, 0));
      e.add(1, ns, Vector3(-9.81 * math.sin(angle), 0, 9.81 * math.cos(angle)));
    }
    expect(e.position.length, closeTo(0, 1e-8));
    expect(e.attitude.pitch, closeTo(math.pi / 2, 1e-6));
  });
  test(
    'A vertical mount levels gravity and integrates horizontal acceleration',
    () {
      final e = NavigatorEngine(calibrationSeconds: 3)
        ..phase = Phase.calibrating;
      var time = 0;
      void sample(Vector3 accel) {
        time += 10000000;
        e.add(4, time, Vector3(0.01, 0, 0));
        e.add(1, time, accel);
      }

      for (var i = 0; i < 320; i++) {
        sample(Vector3(9.81, 0, 0));
      }
      expect(e.phase, Phase.tracking);
      for (var i = 0; i < 100; i++) {
        sample(Vector3(9.81, 1, 0));
      }
      expect(e.velocity.y, closeTo(1, 1e-8));
      expect(e.position.y, closeTo(0.5, 1e-8));
      expect(e.position.z, closeTo(0, 1e-8));
      time += 1000000000;
      sample(Vector3(9.81, 1, 0));
      expect(e.position.y, closeTo(0.5, 1e-8));
    },
  );
}
