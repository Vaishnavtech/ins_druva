import 'dart:math' as math;
import 'package:vector_math/vector_math_64.dart' show Vector3;
export 'package:vector_math/vector_math_64.dart' show Vector3;

// Hamilton quaternion, active body-to-navigation rotation.
class Attitude {
  final double w;
  final Vector3 v;
  Attitude(this.w, this.v);
  factory Attitude.identity() => Attitude(1, Vector3.zero());
  Attitude unit() {
    final norm = math.sqrt(w * w + v.length2);
    return Attitude(w / norm, v / norm);
  }

  Attitude operator *(Attitude b) =>
      Attitude(w * b.w - v.dot(b.v), b.v * w + v * b.w + v.cross(b.v));
  Vector3 rotate(Vector3 a) {
    final t = v.cross(a) * 2;
    return a + t * w + v.cross(t);
  }

  // Apply body angular rate for a signed interval (also used to time-align samples).
  Attitude advance(Vector3 rate, double seconds) {
    final speed = rate.length;
    if (speed == 0 || seconds == 0) return this;
    final half = speed * seconds / 2;
    return (this * Attitude(math.cos(half), rate * (math.sin(half) / speed)))
        .unit();
  }

  // Shortest rotation that maps measured gravity (device up) onto world +Z.
  factory Attitude.level(Vector3 gravity) {
    final up = gravity.normalized();
    if (up.z < -0.99999999) return Attitude(0, Vector3(1, 0, 0));
    return Attitude(1 + up.z, Vector3(up.y, -up.x, 0)).unit();
  }
  double get yaw =>
      math.atan2(2 * (w * v.z + v.x * v.y), 1 - 2 * (v.y * v.y + v.z * v.z));
  double get pitch => math.asin((2 * (w * v.y - v.z * v.x)).clamp(-1, 1));
  double get roll =>
      math.atan2(2 * (w * v.x + v.y * v.z), 1 - 2 * (v.x * v.x + v.y * v.y));
}

class Samples {
  int count = 0;
  var mean = Vector3.zero();
  double squared = 0;
  void add(Vector3 value) {
    final delta = value - mean;
    mean = mean + delta * (1 / (++count));
    squared += delta.dot(value - mean);
  }

  double get noise => math.sqrt(squared / math.max(1, count - 1));
}

enum Phase { standby, calibrating, tracking, paused, review }

class NavigatorEngine {
  final double calibrationSeconds;
  final bool restUpdates;
  NavigatorEngine({
    this.calibrationSeconds = 4,
    this.restUpdates = true,
    this.stepLength,
  });
  final double? stepLength;
  double? walkHeading;
  final headingWindow = <(int, double)>[];
  bool topEdgeReliable = false;
  int steps = 0;
  int? trough, lastFootfall, calibrationReset;
  double gaitSignal = 0;
  double get calibrationProgress => startTime == null
      ? 0
      : (((math.max(times[1] ?? 0, times[4] ?? 0) - startTime!) * 1e-9) /
                calibrationSeconds)
            .clamp(0, 1);
  double peakAcceleration = 0;
  int? lastStepPulse;
  Vector3? quietGravity;
  Vector3 gyroRate = Vector3.zero();

  Vector3 gyroAdjustment = Vector3.zero();
  Vector3? quietReference;
  double quietSeconds = 0;
  bool get resting => quietSeconds >= 0.4;

  void resetQuiet() {
    quietSeconds = 0;
    quietReference = null;
    quietGravity = null;
  }

  Phase phase = Phase.standby;
  var accelerometer = Samples(), gyroscope = Samples();
  var attitude = Attitude.identity();
  var position = Vector3.zero(),
      velocity = Vector3.zero(),
      linear = Vector3.zero();
  final times = <int, int>{}, raw = <int, Vector3>{}, rates = <int, double>{};
  int? startTime, lastIntegration;
  double elapsed = 0, distance = 0, groundDistance = 0, gravity = 9.81;
  int gaps = 0;
  void resetGait() {
    trough = null;
    lastFootfall = null;
    gaitSignal = 0;
    if (stepLength != null) velocity = Vector3.zero();
  }

  void updateWalkHeading(Attitude pose, double dt, int ns) {
    final top = pose.rotate(Vector3(0, 1, 0));
    topEdgeReliable = top.x * top.x + top.y * top.y >= 0.09;
    headingWindow.removeWhere((p) => ns - p.$1 > 220000000);
    if (topEdgeReliable) {
      final angle = math.atan2(top.y, top.x);
      headingWindow.add((ns, angle));
      // Median over a short time window rejects isolated wrist excursions.
      final offsets =
          headingWindow
              .map(
                (p) =>
                    math.atan2(math.sin(p.$2 - angle), math.cos(p.$2 - angle)),
              )
              .toList()
            ..sort();
      final target = angle + offsets[offsets.length ~/ 2];
      // Circular smoothing avoids a jump at +/- pi and damps brief wrist turns.
      final error = target - (walkHeading ?? target);
      walkHeading =
          (walkHeading ?? target) +
          math.atan2(math.sin(error), math.cos(error)) *
              (1 - math.exp(-dt / 0.30));
    }
  }

  void updateWalk(double magnitude, double dt, int ns) {
    // Require unloading followed by a load peak. Rotation alone produces neither.
    gaitSignal +=
        (magnitude - gravity - gaitSignal) * (1 - math.exp(-dt / 0.045));
    if (gaitSignal < -0.36) trough = ns;
    final previous = lastFootfall;
    if (previous == null || ns - previous > 1500000000)
      velocity = Vector3.zero();
    if (gaitSignal < 0.65 ||
        trough == null ||
        ns - trough! > 700000000 ||
        (previous != null && ns - previous < 280000000) ||
        walkHeading == null)
      return;
    trough = null;
    lastFootfall = ns;
    final delta =
        Vector3(math.cos(walkHeading!), math.sin(walkHeading!), 0) *
        stepLength!;
    position += delta;
    groundDistance += stepLength!;
    distance += stepLength!;
    steps++;
    if (previous != null && ns - previous <= 1500000000) {
      velocity = delta / ((ns - previous) * 1e-9);
    }
  }

  void pause() {
    resetQuiet();
    resetGait();
    phase = Phase.paused;
    lastIntegration = null;
  }

  bool magneticFrame = false;
  int? lastCompassUpdate;
  bool _validField = false;

  bool _correctHeading(Vector3 field, double gain) {
    final local = attitude.rotate(field);
    if (local.x * local.x + local.y * local.y < 25) return false;
    // In the east/north/up frame magnetic north points along +Y.
    final error = math.atan2(local.x, local.y);
    if (magneticFrame && error.abs() > math.pi / 4) return false;
    final half = error * gain / 2;
    attitude =
        (Attitude(math.cos(half), Vector3(0, 0, math.sin(half))) * attitude)
            .unit();
    return true;
  }

  void add(int type, int ns, Vector3 value, {int accuracy = 3}) {
    final previous = times[type];
    if (previous != null && ns <= previous) return;
    final dt = previous == null ? 0.0 : (ns - previous) * 1e-9;
    times[type] = ns;
    raw[type] = value;
    if (dt > 0) rates[type] = (rates[type] ?? 1 / dt) * 0.95 + 0.05 / dt;
    // Magnetometer updates rotate about world Z, correcting heading only.
    if (type == 2) {
      final strength = value.length;
      _validField = accuracy >= 2 && strength >= 20 && strength <= 75;
      if ((phase == Phase.tracking || phase == Phase.paused) &&
          magneticFrame &&
          _validField &&
          dt > 0 &&
          dt <= 0.2 &&
          (ns - times[4]!).abs() <= 100000000 &&
          _correctHeading(value, 1 - math.exp(-dt / 4))) {
        lastCompassUpdate = ns;
      }
      return;
    }
    // Average still samples to establish local gravity and gyro bias.
    if (phase == Phase.calibrating) {
      final moved = type == 4
          ? value.length > 0.1
          : (value.length - 9.81).abs() > 0.8 ||
                (accelerometer.count > 0 &&
                    (value - accelerometer.mean).length > 0.4);
      if (moved || dt > 0.2) {
        calibrationReset = ns;
        startTime = null;
        accelerometer = Samples();
        gyroscope = Samples();
        return;
      }
      startTime ??= ns;
      (type == 4 ? gyroscope : accelerometer).add(value);
      if ((ns - startTime!) * 1e-9 >= calibrationSeconds &&
          accelerometer.count >= 10 &&
          gyroscope.count >= 10 &&
          (times[1]! - times[4]!).abs() < 100000000) {
        gravity = accelerometer.mean.length;
        attitude = Attitude.level(accelerometer.mean);
        if (_validField && (ns - times[2]!).abs() <= 200000000) {
          magneticFrame = _correctHeading(raw[2]!, 1);
          if (magneticFrame) lastCompassUpdate = ns;
        }
        phase = Phase.tracking;
      }
      return;
    }
    if (phase != Phase.tracking && phase != Phase.paused) return;
    if (dt <= 0 ||
        dt > 0.2 ||
        (ns - (times[type == 4 ? 1 : 4] ?? 0)).abs() > 100000000) {
      gaps++;
      resetGait();
      resetQuiet();
      lastIntegration = null;
      return;
    }
    if (type == 4) {
      // Integrate bias-corrected angular rate in the rotating device frame.
      final omega = value - gyroscope.mean - gyroAdjustment;
      if (restUpdates && omega.length > 0.02) resetQuiet();
      attitude = attitude.advance(omega, dt);
      gyroRate = omega;
      return;
    }
    // Project to this accelerometer timestamp without advancing the gyro clock.
    final lag = (ns - times[4]!) * 1e-9;
    Attitude sampleAttitude() => attitude.advance(gyroRate, lag);
    linear = sampleAttitude().rotate(value) - Vector3(0, 0, gravity);
    if (phase == Phase.paused) return;
    peakAcceleration = math.max(peakAcceleration, linear.length);
    if (stepLength != null) updateWalkHeading(sampleAttitude(), dt, ns);
    if (restUpdates) {
      final spin = raw[4]! - gyroscope.mean - gyroAdjustment;
      final tolerance = (3 * accelerometer.noise).clamp(0.04, 0.12);
      // A gait-like pulse is evidence of motion, never a prerequisite for travel.
      if ((value.length - gravity) > 1.2) lastStepPulse = ns;
      final recentPulse =
          lastStepPulse != null && ns - lastStepPulse! < 500000000;
      quietReference ??= value.clone();
      if (recentPulse ||
          spin.length > 0.02 ||
          (value.length - gravity).abs() > tolerance ||
          // Allow a modest tilt error to recover while measurements are quiet.
          linear.length > 0.6 ||
          (value - quietReference!).length > tolerance) {
        resetQuiet();
      } else {
        quietSeconds += dt;
        quietGravity ??= value.clone();
        quietGravity =
            quietGravity! +
            (value - quietGravity!) * (1 - math.exp(-dt / 0.15));
      }
      if (resting) {
        // Correct roll/pitch in the navigation frame with a gradual rotation
        // toward vertical. Gravity supplies no absolute heading information.
        final correction = Attitude.level(
          sampleAttitude().rotate(quietGravity!),
        );
        final gain = 1 - math.exp(-dt / 1.5);
        attitude =
            (Attitude(
                      1 + gain * (correction.w - 1),
                      correction.v * gain,
                    ).unit() *
                    attitude)
                .unit();
        gyroAdjustment += spin * (1 - math.exp(-dt / 5));
        linear = sampleAttitude().rotate(value) - Vector3(0, 0, gravity);
        resetGait();
        velocity = Vector3.zero();
        if (lastIntegration != null) elapsed += dt;
        lastIntegration = ns;
        return;
      }
    }
    if (stepLength != null) {
      updateWalk(value.length, dt, ns);
      elapsed += dt;
      lastIntegration = ns;
      return;
    }
    if (lastIntegration != null) {
      // Integrate world-frame acceleration. The map uses only X and Y.
      final step = velocity * dt + linear * (0.5 * dt * dt);
      position = position + step;
      distance += step.length;
      groundDistance += math.sqrt(step.x * step.x + step.y * step.y);
      velocity = velocity + linear * dt;

      elapsed += dt;
    }
    lastIntegration = ns;
  }
}
