import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'indoor_map.dart';

enum IndoorTurn { straight, left, right, around, arrival }

/// Coordinates are map metres, x right and y up. Bearings are clockwise radians
/// from map-up. This class does not own a sensor subscription or the UI camera.
class IndoorGuidance {
  IndoorGuidance({
    required this.map,
    required IndoorFeature start,
    required this.destination,
    required List<Offset> route,
  }) : position = start.arrival {
    _setRoute(route);
  }

  final IndoorMap map;
  final IndoorFeature destination;
  Offset position;
  late List<Offset> route;
  late List<double> _lengths;
  int _leg = 0;
  double _along = 0;
  double? _frameToMap, _rawPhone;
  double? phoneBearing, courseBearing;
  double progressMetres = 0, remainingMetres = 0;
  double walkedMetres = 0;
  double? _walkingSpeed;
  double _movingSeconds = 0, _stillSeconds = 0;
  bool moving = false;
  bool get paused => _stillSeconds >= 3;
  Duration get etaDuration =>
      Duration(seconds: (remainingMetres / (_walkingSpeed ?? 1.25)).ceil());
  int _version = 0;
  Offset? nextWaypoint;
  double? get guidanceBearing {
    final target = nextWaypoint;
    if (target == null || needsAnchor || (target - position).distance < 0.05)
      return null;
    return _bearing(target - position);
  }

  bool arrived = false, needsAnchor = false;
  int reroutes = 0;
  String? trackingNotice;
  int? _lastPacket, _lastVelocity, _epoch, _goodSince, _badSince;
  int? _offRouteSince;
  double _blockedMetres = 0, _detourMetres = 0, _unorientedMetres = 0;
  bool _manual = false;
  final _phoneAge = Stopwatch();

  bool get aligned => _frameToMap != null;
  bool get canAlignManually =>
      _rawPhone != null &&
      _phoneAge.isRunning &&
      _phoneAge.elapsedMilliseconds < 500;

  static double _wrap(double angle) =>
      math.atan2(math.sin(angle), math.cos(angle));
  static double _bearing(Offset v) => math.atan2(v.dx, v.dy);
  static double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
  static double? _finite(dynamic value) =>
      value is num && value.isFinite ? value.toDouble() : null;

  void _setRoute(List<Offset> points) {
    // A zero-length route is possible when two named Spots share a doorway.
    final clean = <Offset>[];
    for (final point in points) {
      if (clean.isEmpty || (point - clean.last).distance > 0.00001)
        clean.add(point);
    }
    if (clean.isEmpty)
      throw ArgumentError('A walking route needs a starting point.');
    route = List.unmodifiable(clean);
    _version++;
    _lengths = [0];
    for (var i = 1; i < clean.length; i++) {
      _lengths.add(_lengths.last + (clean[i] - clean[i - 1]).distance);
    }
    _leg = 0;
    _along = 0;
    progressMetres = 0;
    remainingMetres = _lengths.last;
    arrived = clean.length == 1;
    nextWaypoint = clean.length > 1 ? clean[1] : null;
    _offRouteSince = null;
    _detourMetres = _blockedMetres = 0;
    _unorientedMetres = 0;
  }

  /// Angular change at a route waypoint, positive for a right turn.
  double _turnAt(int index) => _wrap(
    _bearing(route[index + 1] - route[index]) -
        _bearing(route[index] - route[index - 1]),
  );

  int get _cue {
    for (var i = _leg + 1; i < route.length - 1; i++) {
      if (_turnAt(i).abs() >= math.pi / 6) return i;
    }
    return route.length - 1;
  }

  double get distanceToCueMetres => arrived
      ? 0
      : math.max(0, remainingMetres - (_lengths.last - _lengths[_cue]));

  String get maneuverKey => '$_version/$_cue';
  IndoorTurn get turn {
    if (arrived) return IndoorTurn.arrival;
    if (_cue == route.length - 1) return IndoorTurn.straight;
    final angle = _turnAt(_cue);
    if (angle.abs() > 5 * math.pi / 6) return IndoorTurn.around;
    return angle > 0 ? IndoorTurn.right : IndoorTurn.left;
  }

  String get instruction {
    if (arrived) return 'Are you at ${destination.name}?';
    if (needsAnchor) return 'Confirm your current Spot';
    if (!aligned) return 'Align your direction';
    final metres = math.max(1, distanceToCueMetres.round());
    if (_cue == route.length - 1) return 'Continue to ${destination.name}';
    final turn = _turnAt(_cue);
    final action = turn.abs() > 5 * math.pi / 6
        ? 'Turn around'
        : turn > 0
        ? 'Turn right'
        : 'Turn left';
    return distanceToCueMetres <= 1.2 ? action : '$action in $metres m';
  }

  /// The walker points their phone toward a visible landmark on this map.
  bool alignManually(double targetMapBearingRadians) {
    if (!targetMapBearingRadians.isFinite || !canAlignManually) return false;
    _frameToMap = _wrap(targetMapBearingRadians - _rawPhone!);
    _manual = true;
    trackingNotice = null;
    _lastVelocity = null;
    courseBearing = null;
    phoneBearing = _wrap(targetMapBearingRadians);
    return true;
  }

  bool reanchor(IndoorFeature spot) {
    final fresh = map.route(spot.arrival, destination.arrival);
    if (fresh == null || fresh.isEmpty) return false;
    position = spot.arrival;
    _setRoute(fresh);
    needsAnchor = false;
    trackingNotice = null;
    _lastVelocity = null;
    courseBearing = null;
    return true;
  }

  /// A sensor session can restart in a different relative yaw frame.
  void interrupt() {
    _lastVelocity = _lastPacket = _epoch = _goodSince = _badSince = null;
    _offRouteSince = null;
    _frameToMap = _rawPhone = phoneBearing = courseBearing = null;
    _phoneAge.stop();
    _stillSeconds = _movingSeconds = 0;
    moving = false;
    _manual = false;
    needsAnchor = true;
    trackingNotice = 'Tracking was interrupted. Confirm your current Spot.';
  }

  bool update(dynamic event) {
    if (event is! List ||
        event.length < 6 ||
        event[0] is! int ||
        event[1] is! int)
      return false;
    final int t = event[0], epoch = event[1];
    if (_lastPacket != null && t <= _lastPacket!) return false;
    if (_epoch != null && (_epoch != epoch || t - _lastPacket! > 1000000000))
      interrupt();
    _lastPacket = t;
    _epoch = epoch;
    final raw = _finite(event[5]);
    final measuredAt = event.length > 8 ? event[8] : null;
    // Old walk packets lack direction-reference metadata. They still support
    // a manual alignment when a newly supplied phone direction is available.
    final fresh =
        event.length <= 6 ||
        (measuredAt is int && t >= measuredAt && t - measuredAt <= 125000000);
    _rawPhone = fresh ? raw : null;
    if (_rawPhone != null) {
      _phoneAge
        ..reset()
        ..start();
    }
    final magnetic = event.length >= 8 && event[6] == true && event[7] == true;
    final mapNorth = map.magneticUpDegrees;
    if (!_manual) {
      if (magnetic && mapNorth != null) {
        _goodSince ??= t;
        _badSince = null;
        if (t - _goodSince! >= 350000000) {
          _frameToMap = -mapNorth * math.pi / 180;
          if (!needsAnchor) trackingNotice = null;
        }
      } else {
        _goodSince = null;
        _badSince ??= t;
        if (!needsAnchor) {
          trackingNotice = mapNorth == null
              ? 'This map needs a landmark alignment.'
              : 'Compass reference unavailable. Point toward a known Spot.';
        }
        if (t - _badSince! >= 750000000) _frameToMap = null;
      }
    }
    final angle = _frameToMap;
    phoneBearing = angle != null && _rawPhone != null
        ? _wrap(_rawPhone! + angle)
        : null;
    final vx = _finite(event[2]), vy = _finite(event[3]);
    if (vx == null || vy == null) return true;
    final last = _lastVelocity;
    if (last != null && t - last > 300000000) {
      needsAnchor = true;
      trackingNotice = 'Movement readings paused. Confirm your current Spot.';
    }
    _lastVelocity = t;
    if (last == null) return true;
    final dt = (t - last) * 1e-9;
    final speed = math.sqrt(vx * vx + vy * vy);
    if (dt <= .3) _observeMovement(speed, dt);
    if (needsAnchor || route.length < 2) return true;
    if (angle == null || (!_manual && !magnetic)) {
      if (speed >= .25) _unorientedMetres += speed * dt;
      if (_unorientedMetres > 1.5) {
        needsAnchor = true;
        trackingNotice =
            'Movement was detected before direction was reliable. Confirm your current location.';
      }
      return true;
    }
    _unorientedMetres = 0;
    final c = math.cos(angle), s = math.sin(angle);
    final velocity = Offset(vx * c + vy * s, -vx * s + vy * c);
    if (velocity.distance < 0.05) return true;
    final delta = velocity * dt;
    final candidate = position + delta;
    if (!map.canWalkStraight(position, candidate)) {
      _blockedMetres += delta.distance;
      if (_blockedMetres >= 0.9) {
        needsAnchor = true;
        trackingNotice =
            'The estimated path crosses a wall. Confirm your current Spot.';
      }
      return true;
    }
    _blockedMetres = 0;
    position = candidate;
    walkedMetres += delta.distance;
    if (velocity.distance >= 0.25) courseBearing = _bearing(velocity);
    _advance(t, delta);
    return true;
  }

  void _observeMovement(double speed, double dt) {
    if (speed >= .35) {
      _stillSeconds = 0;
      _movingSeconds += dt;
      if (_movingSeconds >= 2) moving = true;
      // Time-weighted smoothing produces the same ETA at different inference rates.
      if (speed <= 3.5) {
        final prior = _walkingSpeed ?? 1.25;
        _walkingSpeed = prior + (speed - prior) * (1 - math.exp(-dt / 5));
      }
    } else if (speed <= .2) {
      _movingSeconds = 0;
      _stillSeconds += dt;
      if (_stillSeconds >= 3) moving = false;
    }
  }

  void _advance(int t, Offset delta) {
    // Only advance to an adjacent leg, and only on movement along the new leg.
    // A nearby parallel corridor or the far end of a U-shaped route must not
    // take a walker past a doorway they haven't reached.
    while (_leg + 2 < route.length) {
      final corner = route[_leg + 1], next = route[_leg + 2] - corner;
      final forward = next / next.distance;
      final advance = _dot(position - corner, forward);
      final side = ((position - corner) - forward * advance).distance;
      if ((_lengths[_leg + 1] - (_lengths[_leg] + _along)) > 1.45 ||
          advance < 0.12 ||
          side > 1.15 ||
          _dot(delta, forward) <= 0 ||
          !map.canWalkStraight(position, corner) ||
          !map.canWalkStraight(
            position,
            corner + forward * math.min(next.distance, advance),
          ))
        break;
      _leg++;
      _along = 0;
    }
    final a = route[_leg], b = route[_leg + 1], leg = b - a;
    final direction = leg / leg.distance;
    _along = _dot(position - a, direction).clamp(0, leg.distance);
    final projection = a + direction * _along;
    final away = (position - projection).distance;
    progressMetres = _lengths[_leg] + _along;
    remainingMetres =
        (position - b).distance + _lengths.last - _lengths[_leg + 1];
    final visibleNext = map.canWalkStraight(position, b);
    nextWaypoint = visibleNext ? b : null;
    final arrivalRange = math.min(5.0, math.max(.4, _lengths.last * .65));
    arrived =
        _leg == route.length - 2 &&
        remainingMetres <= arrivalRange + (arrived ? .8 : 0) &&
        visibleNext;
    if (arrived) return;
    // An open lobby allows many paths to the same exit. A sustained detour
    // behind a wall needs a route from the user's reachable position.
    if (away < 1.3 ||
        (visibleNext && map.canWalkStraight(position, projection))) {
      _offRouteSince = null;
      _detourMetres = 0;
      return;
    }
    _offRouteSince ??= t;
    _detourMetres += delta.distance;
    if (_detourMetres < 1.0 || t - _offRouteSince! < 800000000) return;
    final newRoute = map.route(position, destination.arrival);
    if (newRoute == null || newRoute.isEmpty) {
      needsAnchor = true;
      trackingNotice =
          'A route from this position is unavailable. Confirm your current Spot.';
      return;
    }
    _setRoute(newRoute);
    reroutes++;
  }

  /// Navigation-only seam: a separate estimator supplies an already integrated
  /// map pose. The original walking/INS pipeline is not changed or reintegrated.
  void acceptNavigationEstimate({
    required Offset pose,
    required bool hasAlignment,
    required bool uncertain,
    required double walked,
    required double timestamp,
    double? phone,
    double? course,
    double speed = 0,
  }) {
    final delta = pose - position;
    position = pose;
    phoneBearing = phone;
    courseBearing = course;
    _frameToMap = hasAlignment ? 0 : null;
    needsAnchor = uncertain;
    walkedMetres = walked;
    _observeMovement(speed, .1);
    if (!uncertain && hasAlignment && route.length > 1) {
      _advance((timestamp * 1e9).round(), delta);
    } else {
      arrived = false;
      nextWaypoint = null;
    }
  }
}
