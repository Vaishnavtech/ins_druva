import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'indoor_feedback.dart';
import 'indoor_files.dart';
import 'indoor_guidance.dart';
import 'indoor_hud.dart';
import 'indoor_map.dart';
import 'indoor_scene.dart';
import 'indoor_selection.dart';
import 'astra/astra_navigation.dart';
import 'astra/astra_assists.dart';

class IndoorPage extends StatefulWidget {
  const IndoorPage({super.key});
  @override
  State<IndoorPage> createState() => _IndoorPageState();
}

class _IndoorPageState extends State<IndoorPage> with WidgetsBindingObserver {
  IndoorSelection? _selection;
  IndoorMap? _map;
  IndoorGuidance? _guide;
  final _astraSettings = AstraSettings();
  bool _northUp = false;
  late final IndoorFeedback _feedback;
  StreamSubscription<dynamic>? _motion;
  StreamSubscription<double?>? _compass;
  Future<void> _shutdown = Future.value();
  final _clock = Stopwatch(), _paintClock = Stopwatch()..start();
  Timer? _tick, _overviewReturn, _hideControls;
  bool _busy = true,
      _voice = false,
      _voiceBusy = false,
      _summary = false,
      _following = true,
      _extra = false,
      _interrupted = false,
      _autoOverview = true;
  int _camera = 0, _lastOverview = 0, _session = 0;
  double? _previewHeading;
  double _webProgress = 0;
  bool _webPreview = false;
  String? _fileError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _astraSettings.addListener(_refresh);
    unawaited(_astraSettings.load());
    _feedback = IndoorFeedback(onNotice: _notice);
    _feedback.loadVoice().then((on) {
      if (mounted) setState(() => _voice = on);
    });
    _load(
      () async =>
          await IndoorFiles.last() ?? await IndoorFiles.open(sample: true),
    );
  }

  void _notice(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load(Future<IndoorMap?> Function() read) async {
    setState(() {
      _busy = true;
      _fileError = null;
    });
    try {
      final map = await read();
      if (!mounted || map == null) return;
      _selection?.dispose();
      _map = map;
      _selection = IndoorSelection(map)..addListener(_refresh);
      _following = true;
      _camera++;
      await _startCompass();
    } catch (e) {
      if (mounted) {
        _fileError =
            'Could not open this map. ${e is PlatformException ? e.message : e}';
        if (_map != null) _notice(_fileError!);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _startCompass() async {
    await _compass?.cancel();
    _compass = null;
    _previewHeading = null;
    if (!mounted || _guide != null || kIsWeb || _map?.magneticUpDegrees == null)
      return;
    _compass = IndoorFeedback.magneticHeadings.listen((raw) {
      if (!mounted || _guide != null) return;
      if (raw == null) return;
      final heading = raw - _map!.magneticUpDegrees! * math.pi / 180;
      final d = heading - (_previewHeading ?? heading);
      if (_previewHeading == null ||
          math.atan2(math.sin(d), math.cos(d)).abs() > .025)
        setState(() => _previewHeading = heading);
    }, onError: (Object _) {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_guide != null) return;
    if (state == AppLifecycleState.paused) {
      _compass?.cancel();
      _compass = null;
    }
    if (state == AppLifecycleState.resumed && !_busy)
      unawaited(_startCompass());
  }

  void _begin() {
    final s = _selection!;
    if (s.route == null ||
        s.start == null ||
        s.destination == null ||
        _guide != null)
      return;
    if (kIsWeb) {
      setState(() {
        _webPreview = true;
        _webProgress = 0;
      });
      return;
    }
    _feedback.reset();
    _guide = AstraGuidance(
      map: _map!,
      start: s.start!,
      destination: s.destination!,
      route: s.route!,
      settings: _astraSettings,
      onChange: () {
        if (!mounted || _summary) return;
        final g = _guide;
        if (g != null && g.aligned && !g.needsAnchor) _feedback.observe(g);
        setState(() {});
      },
    );
    unawaited((_guide as AstraGuidance).start());
    _clock
      ..reset()
      ..start();
    _following = true;
    _camera++;
    _extra = false;
    _autoOverview = true;
    _lastOverview = 0;
    _compass?.cancel();
    _compass = null;
    _listen();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      final g = _guide;
      if (!mounted || g == null || _summary) return;
      if (_autoOverview &&
          _following &&
          g.moving &&
          g.aligned &&
          !g.needsAnchor &&
          g.distanceToCueMetres > 24 &&
          _clock.elapsed.inSeconds - _lastOverview >= 150) {
        _lastOverview = _clock.elapsed.inSeconds;
        _following = false;
        _camera++;
        _overviewReturn = Timer(const Duration(seconds: 3), () {
          if (mounted && !_summary && _autoOverview)
            setState(() {
              _following = true;
              _camera++;
            });
        });
      }
      setState(() {});
    });
    setState(() {});
  }

  Future<void> _listen() async {
    final g = _guide!;
    final token = ++_session;
    await _shutdown;
    if (!mounted || token != _session) return;
    _interrupted = false;
    _motion = const EventChannel('druva/walk')
        .receiveBroadcastStream({'indoor': true, 'pathHz': 10, 'headingHz': 10})
        .listen(
          (event) {
            if (!mounted || token != _session || !g.update(event)) return;
            _feedback.observe(g);
            if (_paintClock.elapsedMilliseconds >= 65) {
              _paintClock.reset();
              setState(() {});
            }
          },
          onError: (Object e) {
            if (mounted && token == _session)
              _interrupt(e is PlatformException ? e.message : null);
          },
          onDone: () {
            if (mounted && token == _session) _interrupt(null);
          },
        );
  }

  void _disconnect() {
    _session++;
    final sub = _motion;
    _motion = null;
    if (sub != null) _shutdown = sub.cancel();
  }

  void _interrupt(String? message) {
    _disconnect();
    _guide?.interrupt();
    _interrupted = true;
    if (message != null) _notice(message);
    setState(() {});
  }

  void _finish() {
    if (_guide case final AstraGuidance g)
      unawaited(g.close().then((_) => _astraSettings.load()));
    _disconnect();
    _feedback.reset();
    _clock.stop();
    _tick?.cancel();
    _overviewReturn?.cancel();
    _hideControls?.cancel();
    setState(() {
      _summary = true;
      _following = false;
      _camera++;
    });
  }

  void _again() {
    _selection!.reset();
    setState(() {
      _guide = null;
      _summary = false;
      _extra = false;
      _following = true;
      _camera++;
    });
    _startCompass();
  }

  Future<void> _voiceTap() async {
    if (_voiceBusy) return;
    _voiceBusy = true;
    try {
      final enabled = await _feedback.setVoice(!_voice);
      if (mounted) setState(() => _voice = enabled);
    } finally {
      _voiceBusy = false;
    }
  }

  void _cameraTap() {
    _overviewReturn?.cancel();
    _autoOverview = false;
    setState(() {
      _following = !_following;
      _camera++;
    });
  }

  void _explore() {
    _overviewReturn?.cancel();
    _autoOverview = false;
    if (_following) setState(() => _following = false);
  }

  void _controls() {
    _hideControls?.cancel();
    setState(() => _extra = !_extra);
    if (_extra)
      _hideControls = Timer(const Duration(seconds: 8), () {
        if (mounted) setState(() => _extra = false);
      });
  }

  Future<void> _chooseLocation({required bool align}) async {
    final g = _guide;
    if (g == null) return;
    final points = _map!.spots
        .where((s) => !align || (s.points.first - g.position).distance > 0.5)
        .toList();
    final choice = await showModalBottomSheet<IndoorFeature>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                align
                    ? 'Point the top of your phone toward a visible location, then tap its name.'
                    : 'Where are you standing?',
                style: Theme.of(c).textTheme.titleMedium,
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final s in points)
                    ListTile(
                      title: Text(s.name),
                      subtitle: s.hint.isEmpty ? null : Text(s.hint),
                      onTap: () => Navigator.pop(c, s),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null || _guide != g || _summary) return;
    if (align) {
      final d = choice.points.first - g.position;
      if (!g.alignManually(math.atan2(d.dx, d.dy)))
        _notice(
          'Hold your phone level and try again when a fresh heading is available.',
        );
    } else {
      if (!g.reanchor(choice)) {
        _notice(
          'No walkable route connects this location to your destination.',
        );
        return;
      }
      if (_interrupted) unawaited(_listen());
      _feedback.observe(g);
    }
    setState(() {});
  }

  Future<void> _details() async {
    final g = _guide!;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text('${_selection!.start!.name} → ${g.destination.name}'),
              subtitle: Text(
                '${indoorDistance(_selection!.distanceMetres!)} planned · ${indoorDistance(g.walkedMetres)} walked · ${elapsedTime(_clock.elapsed)}',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.my_location),
              title: const Text('Adjust location'),
              onTap: () => Navigator.pop(c, 'anchor'),
            ),
            ListTile(
              leading: const Icon(Icons.explore_outlined),
              title: const Text('Align direction'),
              onTap: () => Navigator.pop(c, 'align'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || action == null || g != _guide || _summary) return;
    await _chooseLocation(align: action == 'align');
  }

  @override
  void dispose() {
    if (_guide case final AstraGuidance g) unawaited(g.close());
    _astraSettings.removeListener(_refresh);
    WidgetsBinding.instance.removeObserver(this);
    _disconnect();
    _compass?.cancel();
    _feedback.dispose();
    _selection?.dispose();
    _tick?.cancel();
    _overviewReturn?.cancel();
    _hideControls?.cancel();
    _clock.stop();
    super.dispose();
  }

  Widget _header() {
    return IndoorGlass(
      child: Row(
        children: [
          if (_selection?.canGoBack != true && !_webPreview)
            IconButton(
              tooltip: 'Return to walk',
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.maybePop(context),
            )
          else
            const SizedBox(width: 14),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _map?.name ?? 'ASTRA navigation',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (_map != null)
                    Text(
                      'ASTRA · ${_map!.levelName}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xffbad0ca),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (!_busy && !kIsWeb && !_summary && !_webPreview)
            PopupMenuButton<bool>(
              tooltip: 'Choose floor map',
              icon: const Icon(Icons.folder_open_outlined),
              onSelected: (demo) => _load(() => IndoorFiles.open(sample: demo)),
              itemBuilder: (_) => const [
                PopupMenuItem(value: false, child: Text('Import map')),
                PopupMenuItem(value: true, child: Text('Use sample map')),
              ],
            ),
        ],
      ),
    );
  }

  Widget _side(
    IconData icon,
    String name,
    VoidCallback tap, {
    bool back = false,
  }) {
    return IndoorGlass(
      radius: 14,
      child: Tooltip(
        message: name,
        child: TextButton(
          style: TextButton.styleFrom(
            minimumSize: const Size(52, 48),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: Colors.white,
          ),
          onPressed: tap,
          child: back ? const Text('‹ Back') : Icon(icon, semanticLabel: name),
        ),
      ),
    );
  }

  Widget _summaryStrip(IndoorGuidance g) => IndoorGlass(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                g.arrived ? 'Walk complete' : 'Navigation ended',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                '${indoorDistance(g.walkedMetres)} walked · ${elapsedTime(_clock.elapsed)}',
              ),
            ],
          ),
          TextButton(onPressed: _again, child: const Text('Navigate again')),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    ),
  );

  Offset? _previewPoint(List<Offset> path) {
    if (path.isEmpty) return null;
    var distance = IndoorMap.pathLength(path) * _webProgress;
    for (var i = 1; i < path.length; i++) {
      final leg = (path[i] - path[i - 1]).distance;
      if (leg > 0 && distance <= leg)
        return Offset.lerp(path[i - 1], path[i], distance / leg);
      distance -= leg;
    }
    return path.last;
  }

  Future<void> _assists() async {
    if (_map == null) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .7,
      ),
      builder: (_) => AstraAssists(
        settings: _astraSettings,
        map: _map!,
        guidance: _guide as AstraGuidance?,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final g = _guide, s = _selection, m = _map;
    final live = g != null && !_summary;
    final tray = s?.trayOpen ?? false;
    final back = s?.canGoBack == true && g == null;
    final safe = MediaQuery.paddingOf(context);
    final short = MediaQuery.sizeOf(context).height < 500;
    final dockHeight = live
        ? 72.0
        : short
        ? 78.0
        : 104.0;
    final route = g?.route ?? s?.route ?? const <Offset>[];
    return PopScope(
      canPop: !back && !_webPreview,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_webPreview) {
          setState(() => _webPreview = false);
        } else {
          s?.back();
        }
      },
      child: Scaffold(
        backgroundColor: indoorInk,
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (m != null && s != null)
              IndoorScene(
                key: ObjectKey(m),
                map: m,
                route: route,
                start: s.start,
                destination: s.destination,
                candidate: g == null ? s.candidate : null,
                position:
                    g?.position ?? (_webPreview ? _previewPoint(route) : null),
                phoneBearing: g == null ? _previewHeading : g.phoneBearing,
                navigationBearing: g is AstraGuidance
                    ? (_northUp ? -(g.trueMapUp ?? 0) : g.courseBearing)
                    : null,
                uncertaintyMetres: g is AstraGuidance ? g.uncertaintyMetres : 0,
                constrainUncertainty: _astraSettings.recovery,
                correctionVersion: g is AstraGuidance ? g.correctionCount : 0,
                courseBearing: g?.courseBearing,
                progressMetres:
                    g?.progressMetres ??
                    (_webPreview
                        ? IndoorMap.pathLength(route) * _webProgress
                        : 0),
                navigating: live,
                arrived: g?.arrived ?? false,
                finished: _summary && g!.arrived,
                following: _following,
                cameraRequest: _camera,
                onExplore: _explore,
                onSelect: g == null && !_webPreview ? s.pick : null,
                nextWaypoint: g?.nextWaypoint,
                cueKey: g?.maneuverKey,
                padding: EdgeInsets.fromLTRB(
                  16 + safe.left,
                  76 + safe.top,
                  16 + safe.right,
                  dockHeight + (tray && g == null ? 64 : 0) + safe.bottom,
                ),
              ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: Stack(
                  children: [
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: live ? TurnBanner(guidance: g) : _header(),
                    ),
                    if (_busy) const Center(child: CircularProgressIndicator()),
                    if (m != null && !_summary && !_busy)
                      Positioned(
                        top: live ? 104 : 76,
                        left: 0,
                        right: 0,
                        child: IndoorGlass(
                          radius: 12,
                          child: Row(
                            children: [
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Text(
                                    g is AstraGuidance
                                        ? 'GPS ${g.gpsStatus} · ${_astraSettings.recovery ? 'Map ${g.recoveryStatus}' : 'Recovery off'}'
                                        : 'ASTRA · ${_astraSettings.gps ? 'GPS requested' : 'GPS off'} · ${_astraSettings.recovery ? 'Map recovery' : 'Motion only'}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12),
                                  ),
                                ),
                              ),
                              TextButton.icon(
                                onPressed: _assists,
                                icon: const Icon(Icons.tune, size: 18),
                                label: const Text('Assists'),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (!_busy && m == null)
                      Center(
                        child: IndoorGlass(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _fileError ??
                                      'Open a floor map from Map Studio.',
                                ),
                                FilledButton(
                                  onPressed: () =>
                                      _load(() => IndoorFiles.open()),
                                  child: const Text('Import map'),
                                ),
                                TextButton(
                                  onPressed: () => _load(
                                    () => IndoorFiles.open(sample: true),
                                  ),
                                  child: const Text('Use sample map'),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (s != null && !_busy)
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: _summary
                            ? _summaryStrip(g!)
                            : live
                            ? TripStrip(
                                guidance: g,
                                onDetails: _details,
                                onEnd: _finish,
                              )
                            : _webPreview
                            ? IndoorGlass(
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Slider(
                                        value: _webProgress,
                                        onChanged: (v) =>
                                            setState(() => _webProgress = v),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          setState(() => _webPreview = false),
                                      child: const Text('Edit route'),
                                    ),
                                  ],
                                ),
                              )
                            : IndoorSelectionDock(
                                selection: s,
                                onStart: _begin,
                              ),
                      ),
                    if (back &&
                        !_webPreview &&
                        s!.step == IndoorSelectionStep.review &&
                        !kIsWeb)
                      Positioned(
                        right: 0,
                        bottom: dockHeight + 54,
                        child: _side(
                          _voice
                              ? Icons.volume_up_outlined
                              : Icons.volume_off_outlined,
                          _voice ? 'Mute voice' : 'Enable voice',
                          _voiceTap,
                        ),
                      ),
                    if (back && !_webPreview)
                      Positioned(
                        right: 0,
                        bottom: dockHeight + (tray ? 64 : 0),
                        child: _side(
                          Icons.chevron_left,
                          'Previous selection',
                          s!.back,
                          back: true,
                        ),
                      ),
                    if (live)
                      Positioned(
                        right: 0,
                        bottom: 65,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (!g.moving || _extra) ...[
                              _side(
                                Icons.explore_outlined,
                                _northUp ? 'Travel up' : 'North up',
                                () {
                                  setState(() {
                                    _northUp = !_northUp;
                                    _camera++;
                                  });
                                },
                              ),
                              const SizedBox(height: 6),
                              _side(
                                _voice
                                    ? Icons.volume_up_outlined
                                    : Icons.volume_off_outlined,
                                _voice ? 'Mute voice' : 'Enable voice',
                                _voiceTap,
                              ),
                              const SizedBox(height: 6),
                              _side(
                                _following
                                    ? Icons.zoom_out_map
                                    : Icons.my_location,
                                _following ? 'Whole map' : 'Follow me',
                                _cameraTap,
                              ),
                            ] else
                              _side(
                                Icons.tune,
                                'Navigation controls',
                                _controls,
                              ),
                          ],
                        ),
                      ),
                    if (live && !g.arrived && (g.needsAnchor || !g.aligned))
                      Positioned(
                        left: 0,
                        bottom: 65,
                        right: 65,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: IndoorGlass(
                            child: TextButton.icon(
                              icon: Icon(
                                g.needsAnchor
                                    ? Icons.my_location
                                    : Icons.explore_outlined,
                              ),
                              onPressed: () =>
                                  _chooseLocation(align: !g.needsAnchor),
                              label: Text(
                                g.needsAnchor
                                    ? 'Adjust location'
                                    : 'Align direction',
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
