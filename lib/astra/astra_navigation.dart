import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../indoor_guidance.dart';
import '../indoor_map.dart';

class AstraSettings extends ChangeNotifier {
  static const channel = MethodChannel('astra/control');
  bool gps = false, recovery = true, learning = false;
  String review = 'No walks reviewed';
  Future<void> load() async {
    try {
      final v = await channel.invokeMapMethod<String, dynamic>('settings');
      if (v == null) return;
      gps = v['gps'] == true;
      recovery = v['recovery'] != false;
      learning = v['learning'] == true;
      review = v['review'] as String? ?? review;
      notifyListeners();
    } on MissingPluginException {
      /* Desktop route preview has no native GPS. */
    }
  }

  Future<void> change({bool? gpsAssist, bool? mapRecovery, bool? learn}) async {
    gps = gpsAssist ?? gps;
    recovery = mapRecovery ?? recovery;
    learning = learn ?? learning;
    notifyListeners();
    await channel.invokeMethod<void>('configure', {
      'gps': gps,
      'recovery': recovery,
      'learning': learning,
    });
  }
}

/// Validates the exported reference independently of the existing map parser.
List<double>? astraGeographic(IndoorMap map) {
  try {
    final g = map.geographic;
    if (g == null || g['datum'] != 'WGS84') return null;
    final values = <double>[
      (g['origin']['lat'] as num).toDouble(),
      (g['origin']['lon'] as num).toDouble(),
      (g['rotation']['cos'] as num).toDouble(),
      (g['rotation']['sin'] as num).toDouble(),
      (g['translationMetres']['east'] as num).toDouble(),
      (g['translationMetres']['north'] as num).toDouble(),
      (g['rmsMetres'] as num? ?? 2).toDouble(),
    ];
    if (values.any((v) => !v.isFinite) ||
        values[0].abs() > 90 ||
        values[1].abs() > 180 ||
        (values[2] * values[2] + values[3] * values[3] - 1).abs() > .001 ||
        values[6] < 0)
      return null;
    return values;
  } catch (_) {
    return null;
  }
}

class AstraGuidance extends IndoorGuidance {
  AstraGuidance({
    required super.map,
    required super.start,
    required super.destination,
    required super.route,
    required this.settings,
    required this.onChange,
  });
  final AstraSettings settings;
  final VoidCallback onChange;
  StreamSubscription<dynamic>? _estimates;
  Future<void> _ready = Future.value();
  Future<void>? _closing;
  bool _closed = false, recovering = false, ready = false;
  String? error;
  String _gpsStatus = 'Waiting for fix';
  double uncertaintyMetres = .5;
  double? trueMapUp, _rawPhone;
  double _time = 0, _speed = 0;
  final _phoneAge = Stopwatch();
  double? _stableSince;
  Offset? gpsPosition;
  double gpsAccuracy = 0;
  int correctionCount = 0;
  int _gpsCode = 1;

  String get gpsStatus => !settings.gps
      ? 'Off'
      : astraGeographic(map) == null
      ? 'Map reference missing'
      : _gpsStatus != 'Waiting for fix'
      ? _gpsStatus
      : switch (_gpsCode) {
          2 =>
            aligned
                ? 'Position + direction active'
                : 'Position active · direction pending',
          3 => 'Weak · corrections paused',
          4 => 'Fix disagrees with current position',
          _ => 'Waiting for fix',
        };
  String get recoveryStatus => !settings.recovery
      ? 'Off'
      : recovering
      ? 'Recovering'
      : needsAnchor
      ? 'Position uncertain'
      : 'Ready';
  String get statusDetail =>
      error ??
      (!aligned
          ? 'Direction pending · destination retained'
          : needsAnchor
          ? 'Precise guidance paused · destination retained'
          : 'Toward ${destination.name}');
  @override
  String get instruction => error != null
      ? 'Navigation unavailable'
      : !aligned
      ? 'Aligning direction'
      : needsAnchor
      ? (recovering ? 'Refining location' : 'Position uncertain')
      : super.instruction;
  @override
  bool get canAlignManually =>
      _rawPhone != null &&
      _phoneAge.isRunning &&
      _phoneAge.elapsedMilliseconds < 500;

  Future<void> start() {
    _ready = _start();
    return _ready;
  }

  Future<void> _start() async {
    try {
      _estimates = const EventChannel('astra/estimates')
          .receiveBroadcastStream()
          .listen(
            _accept,
            onError: (Object e) {
              if (!_closed) {
                error = 'Estimator interrupted';
                needsAnchor = true;
                onChange();
              }
            },
          );
      final geo = astraGeographic(map), mesh = map.astraMesh;
      await AstraSettings.channel.invokeMethod<void>('start', <double>[
        position.dx,
        position.dy,
        map.magneticUpDegrees ?? double.nan,
        geo == null ? 0 : 1,
        ...geo ?? [0, 0, 1, 0, 0, 0, 2],
        settings.gps ? 1 : 0,
        settings.recovery ? 1 : 0,
        mesh.length / 9,
        ...mesh,
      ]);
      if (!_closed) {
        ready = true;
        onChange();
      }
    } catch (_) {
      if (!_closed) {
        error = 'ASTRA is available on an Android build with the native engine';
        needsAnchor = true;
        onChange();
      }
    }
  }

  Future<void> _send(String method, dynamic value) async {
    await _ready;
    if (_closed || !ready) return;
    try {
      await AstraSettings.channel.invokeMethod<void>(method, value);
    } catch (_) {
      if (!_closed) {
        error = 'Estimator interrupted';
        needsAnchor = true;
        onChange();
      }
    }
  }

  @override
  bool update(dynamic event) {
    if (_closed ||
        event is! List ||
        event.length < 6 ||
        event[0] is! int ||
        event[1] is! int)
      return false;
    double number(dynamic v) =>
        v is num && v.isFinite ? v.toDouble() : double.nan;
    _time = (event[0] as int) * 1e-9;
    final vx = number(event[2]), vy = number(event[3]);
    _speed = vx.isFinite && vy.isFinite ? math.sqrt(vx * vx + vy * vy) : 0;
    final stamp = event.length > 8 ? event[8] : event[0];
    final fresh =
        stamp is int && event[0] >= stamp && event[0] - stamp <= 125000000;
    final raw = number(event[5]);
    _rawPhone = fresh && raw.isFinite ? raw : null;
    if (_rawPhone != null) {
      _phoneAge.reset();
      _phoneAge.start();
    }
    unawaited(
      _send('motion', [
        _time,
        (event[1] as int).toDouble(),
        vx,
        vy,
        _rawPhone ?? double.nan,
        event.length > 6 && event[6] == true ? 1.0 : 0.0,
        event.length > 7 && event[7] == true ? 1.0 : 0.0,
      ]),
    );
    return false; // Native estimates, not packets, drive route progress and UI.
  }

  void _accept(dynamic message) {
    if (_closed || message is! Map) return;
    _gpsStatus = message['gpsStatus'] as String? ?? _gpsStatus;
    final a = message['estimate'];
    if (a is List && a.length >= 15) {
      double n(int i) => (a[i] as num).toDouble();
      final isUncertain = a[3] == 1 || a[2] != 1;
      if (isUncertain) {
        _stableSince = null;
      } else {
        _stableSince ??= _time;
      }
      final pause = isUncertain || _time - (_stableSince ?? _time) < 1.5;
      uncertaintyMetres = n(4);
      recovering = a[13] == 1;
      correctionCount = n(12).toInt();
      trueMapUp = (a[14] as num?)?.toDouble();
      gpsPosition = Offset(n(8), n(9));
      gpsAccuracy = n(10);
      _gpsCode = n(11).toInt();
      acceptNavigationEstimate(
        pose: Offset(n(0), n(1)),
        hasAlignment: a[2] == 1,
        uncertain: pause,
        walked: n(5),
        timestamp: _time,
        speed: _speed,
        phone: (a[6] as num?)?.toDouble(),
        course: (a[7] as num?)?.toDouble(),
      );
    }
    onChange();
  }

  @override
  bool alignManually(double targetMapBearingRadians) {
    if (!canAlignManually || !targetMapBearingRadians.isFinite) return false;
    unawaited(_send('align', [targetMapBearingRadians - _rawPhone!]));
    return true;
  }

  @override
  bool reanchor(IndoorFeature spot) {
    if (!super.reanchor(spot)) return false;
    unawaited(_send('anchor', [spot.arrival.dx, spot.arrival.dy]));
    return true;
  }

  @override
  void interrupt() {
    needsAnchor = true;
    _stableSince = null;
    unawaited(_send('interrupt', null));
  }

  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    try {
      await AstraSettings.channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      /* Preview. */
    } finally {
      await _estimates?.cancel();
    }
  }
}
