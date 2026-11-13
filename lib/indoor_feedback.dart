import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'indoor_guidance.dart';

/// Records which route decisions have already sounded. Refreshing the banner or
/// oscillating at a threshold must never repeat a pocket cue.
class IndoorFeedback {
  IndoorFeedback({required this.onNotice});
  final ValueChanged<String> onNotice;
  static const _channel = MethodChannel('druva/indoorFeedback');
  static const _heading = EventChannel('druva/indoorHeading');
  static Stream<double?> get magneticHeadings => _heading
      .receiveBroadcastStream()
      .map((dynamic event) => (event as num?)?.toDouble());

  bool _voice = false, _closed = false;
  final _spoken = <String>{}, _pulsed = <String>{}, _notices = <String>{};
  int _revision = 0;

  void _notice(String message) {
    if (!_closed && _notices.add(message)) onNotice(message);
  }

  static bool get _supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> loadVoice() async {
    if (!_supported) return false;
    final revision = _revision;
    try {
      final enabled =
          await _channel.invokeMethod<bool>('voiceEnabled') ?? false;
      if (_closed || revision != _revision) return _voice;
      return enabled ? setVoice(true) : false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (e) {
      _notice(e.message ?? 'Voice settings are unavailable.');
      return false;
    }
  }

  Future<bool> setVoice(bool enable) async {
    final revision = ++_revision;
    if (!_supported) {
      if (enable) _notice('Voice guidance is available on Android.');
      return false;
    }
    try {
      final result = await _channel.invokeMethod<bool>('setVoice', enable);
      if (!_closed && revision == _revision) {
        _voice = result ?? false;
        if (_voice) _spoken.clear();
      }
    } on PlatformException catch (e) {
      if (revision == _revision) {
        _voice = false;
        _notice(e.message ?? 'Voice guidance is unavailable.');
      }
    } on MissingPluginException {
      _notice('Voice guidance is unavailable on this device.');
    }
    return _voice;
  }

  void observe(IndoorGuidance g) {
    if (!_supported || _closed || g.needsAnchor || (!g.aligned && !g.arrived))
      return;
    final id = g.maneuverKey;
    final now = g.distanceToCueMetres <= 1.2;
    final turn = g.turn;
    final key = turn == IndoorTurn.arrival
        ? 'arrival'
        : '$id/${now ? 'now' : 'approach'}';
    String? pulse;
    if ((turn == IndoorTurn.arrival ||
            (now && (turn == IndoorTurn.left || turn == IndoorTurn.right))) &&
        _pulsed.add(key))
      pulse = turn.name;
    String? speech;
    final speechKey = turn == IndoorTurn.straight ? '$id/straight' : key;
    if (_voice && _spoken.add(speechKey)) speech = g.instruction;
    if (speech != null || pulse != null) unawaited(_deliver(speech, pulse));
  }

  Future<void> _deliver(String? speech, String? pulse) async {
    try {
      final error = await _channel.invokeMethod<String>('cue', {
        if (speech != null) 'speech': speech,
        if (pulse != null) 'pulse': pulse,
      });
      if (error != null) _notice(error);
    } on PlatformException catch (e) {
      _notice(e.message ?? 'Audio or vibration could not be played.');
    } on MissingPluginException {
      _notice('Audio and vibration are unavailable on this device.');
    }
  }

  void reset() {
    _spoken.clear();
    _pulsed.clear();
    if (_supported)
      unawaited(_channel.invokeMethod<void>('stop').catchError((Object _) {}));
  }

  void dispose() {
    _closed = true;
    ++_revision;
    if (_supported)
      unawaited(
        _channel.invokeMethod<void>('release').catchError((Object _) {}),
      );
  }
}
