import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/scheduler.dart';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'indoor_page.dart';
import 'map_camera.dart';

part 'trail_view.dart';

const _mint = Color(0xff91cfff);
const _canvas = Color(0xff101a20);

enum _Phase { ready, walking, paused, summary }

class _Fix {
  const _Fix(
    this.point,
    this.seconds,
    this.speed,
    this.heading,
    this.distance,
    this.segment, [
    this.phone,
  ]);
  final Offset point;
  final double seconds, speed, distance;
  final double? heading, phone;
  final int segment;
  List<num?> get json => [
    point.dx,
    point.dy,
    seconds,
    speed,
    heading,
    distance,
    segment,
    phone,
  ];
  factory _Fix.read(List v) => _Fix(
    Offset(v[0].toDouble(), v[1].toDouble()),
    v[2].toDouble(),
    v[3].toDouble(),
    (v[4] as num?)?.toDouble(),
    v[5].toDouble(),
    v[6] as int,
    v.length > 7 ? (v[7] as num?)?.toDouble() : null,
  );
}

const _origin = _Fix(Offset.zero, 0, 0, 0, 0, 0);
String _meters(double m) => m < 1000
    ? '${m.toStringAsFixed(0)} m'
    : '${(m / 1000).toStringAsFixed(2)} km';
String _time(double seconds) =>
    '${seconds ~/ 60}:${(seconds.toInt() % 60).toString().padLeft(2, '0')}';

class WalkPage extends StatefulWidget {
  const WalkPage({super.key, required this.instruments});
  final WidgetBuilder instruments;
  @override
  State<WalkPage> createState() => _WalkPageState();
}

class _WalkPageState extends State<WalkPage> with TickerProviderStateMixin {
  static const channel = EventChannel('druva/walk');
  final fixes = <_Fix>[];
  final clock = Stopwatch();
  StreamSubscription<dynamic>? stream;
  Timer? tick, replay;
  final bearing = ValueNotifier<double?>(null);
  var phase = _Phase.ready;
  var chord = false, speedColors = false, details = false;
  int pathHz = 10, headingHz = 10, fitRequest = 0, sceneId = 0;
  bool recordThisWalk = false;
  bool bodyMode = false, followBody = false, heatmap = false, capture = false;
  double movingTime = 0;
  bool bodyReady = false;
  double? phoneHeading, bodyHeading;
  int lastHud = 0;
  var generation = 0, segment = 0, index = 0;
  int? timestamp, epoch, interruptedAt, lastPacketNs;
  int missingNs = 0;
  double totalTime = 0;

  String? error;
  Directory? folder;
  File? latest;
  bool saving = false;
  DateTime started = DateTime.now();
  _Fix get fix => fixes.isEmpty
      ? _origin
      : phase == _Phase.summary
      ? fixes[index]
      : fixes.last;

  @override
  void initState() {
    super.initState();
    _storage();
    const MethodChannel('druva/info')
        .invokeListMethod<int>('walkRates')
        .then((rates) {
          if (mounted && rates != null && phase == _Phase.ready) {
            setState(() {
              pathHz = rates[0];
              headingHz = rates[1];
              followBody = rates.length > 2 && rates[2] == 1;
              heatmap = rates.length > 3 && rates[3] == 1;
            });
          }
        })
        .catchError((Object _) {});
    tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (phase == _Phase.walking && mounted) setState(() {});
    });
  }

  Future<void> _storage() async {
    try {
      final path = await const MethodChannel(
        'druva/info',
      ).invokeMethod<String>('recordDirectory');
      if (path == null) return;
      folder = await Directory('$path/walks').create(recursive: true);
      final files = await _files();
      if (mounted) setState(() => latest = files.firstOrNull);
    } on MissingPluginException {
      return;
    } catch (_) {
      if (mounted) setState(() => error = 'Walk history is unavailable.');
    }
  }

  Future<List<File>> _files() async {
    final dir = folder;
    if (dir == null) return [];
    final list = await dir
        .list()
        .where((f) => f is File && f.path.endsWith('.json'))
        .cast<File>()
        .toList();
    return list..sort((a, b) => b.path.compareTo(a.path));
  }

  void _start({bool resume = false}) {
    replay?.cancel();
    if (!resume) {
      fixes.clear();
      clock.reset();
      started = DateTime.now();
      sceneId++;
      chord = false;
      recordThisWalk = capture;
      capture = false;
      bodyMode = followBody && headingHz > 0;
      details = false;
      totalTime = 0;
      missingNs = 0;
      segment = 0;
    }
    final id = ++generation;
    setState(() {
      phase = _Phase.walking;
      timestamp = null;
      interruptedAt = null;
      lastPacketNs = null;
      epoch = null;
      movingTime = 0;
      bodyReady = false;
      phoneHeading = null;
      bodyHeading = null;
      bearing.value = null;
      lastHud = 0;
      error = null;
      segment++;
    });
    clock.start();
    stream = channel
        .receiveBroadcastStream({
          'pathHz': pathHz,
          'headingHz': headingHz,
          if (recordThisWalk) 'captureId': started.millisecondsSinceEpoch,
        })
        .listen(
          (dynamic event) {
            if (!mounted || id != generation) return;
            if (event is Map && event['traceWarning'] is String) {
              setState(() => error = event['traceWarning'] as String);
              return;
            }
            final e = event as List;
            final t = e[0] as int;
            final sourceEpoch = e[1] as int;
            lastPacketNs = t;
            if (epoch != sourceEpoch) {
              interruptedAt ??= timestamp;
              timestamp = null;
              if (epoch != null) segment++;
              epoch = sourceEpoch;
              movingTime = 0;
              bodyReady = false;
            }
            bodyHeading = (e[4] as num?)?.toDouble();
            phoneHeading = (e[5] as num?)?.toDouble();
            bearing.value = bodyMode
                ? (bodyReady ? bodyHeading : null)
                : phoneHeading;
            if (e[2] == null) return;
            final previousOutput = timestamp ?? interruptedAt;
            if (previousOutput != null && t <= previousOutput) return;
            final same = timestamp != null && t - timestamp! <= 300000000;
            final dt = same ? (t - timestamp!) / 1e9 : 0.0;
            if (!same && previousOutput != null) {
              missingNs += t - previousOutput;
            }
            if (!same && timestamp != null) segment++;
            interruptedAt = null;
            timestamp = t;
            epoch = e[1] as int;
            final velocity = Offset(e[2] as double, -(e[3] as double));
            final previous = fix;
            final point = previous.point + velocity * dt;
            if (!bodyReady) {
              movingTime = velocity.distance >= .25 ? movingTime + dt : 0;
              bodyReady = movingTime >= 2;
            }
            fixes.add(
              _Fix(
                point,
                previousOutput == null
                    ? clock.elapsedMilliseconds / 1000
                    : previous.seconds + (t - previousOutput) / 1e9,
                velocity.distance,
                bodyReady ? bodyHeading : null,
                previous.distance + velocity.distance * dt,
                segment,
                phoneHeading,
              ),
            );
            if (t - lastHud >= 90000000 || fixes.length == 1) {
              lastHud = t;
              setState(() {});
            }
          },
          onError: (Object e) {
            if (id == generation && mounted) {
              if (e is PlatformException &&
                  e.code == 'walk' &&
                  e.details is int) {
                missingNs += math.max(0, e.details as int);
                interruptedAt = null;
              }
              _pause();
              setState(
                () => error = e is PlatformException
                    ? e.message
                    : 'Motion tracking is unavailable.',
              );
            }
          },
          onDone: () {
            if (id == generation && mounted) _pause();
          },
        );
  }

  void _pause() {
    // The user can finish during model warm-up following an observed interruption.
    if (interruptedAt != null && lastPacketNs != null) {
      missingNs += math.max(0, lastPacketNs! - interruptedAt!);
      interruptedAt = null;
    }
    generation++;
    clock.stop();
    unawaited(stream?.cancel());
    stream = null;
    setState(() {
      phase = _Phase.paused;
      timestamp = null;
    });
  }

  Future<void> _finish() async {
    if (phase == _Phase.walking) _pause();
    totalTime = clock.elapsedMilliseconds / 1000;
    if (fixes.isEmpty) {
      setState(() => phase = _Phase.ready);
      return;
    }
    setState(() {
      phase = _Phase.summary;
      index = fixes.length - 1;
      details = true;
      saving = true;
    });
    _fit();
    try {
      if (folder == null) await _storage();
      if (folder == null) throw const FileSystemException();
      final file = File(
        '${folder!.path}/${started.millisecondsSinceEpoch}.json',
      );
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(
        jsonEncode({
          'duration': totalTime,
          if (missingNs > 0) 'missingNs': missingNs,
          if (recordThisWalk) 'traceId': started.millisecondsSinceEpoch,
          'headingMode': bodyMode ? 'body' : 'phone',
          'pathHz': pathHz,
          'headingHz': headingHz,
          'points': fixes.map((f) => f.json).toList(),
        }),
        flush: true,
      );
      await temp.rename(file.path);
      if (mounted) setState(() => latest = file);
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Could not save this walk on the device.');
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _open(File file) async {
    try {
      final data = jsonDecode(await file.readAsString());
      final rows = (data['points'] as List)
          .map((v) => _Fix.read(v as List))
          .toList();
      if (!mounted || rows.isEmpty) return;
      setState(() {
        fixes
          ..clear()
          ..addAll(rows);
        sceneId++;
        bodyMode = data['headingMode'] != 'phone';
        totalTime = (data['duration'] as num).toDouble();
        missingNs = (data['missingNs'] as int?) ?? 0;
        index = rows.length - 1;
        phase = _Phase.summary;
        details = true;
        error = null;
      });
      _fit();
    } catch (_) {
      if (mounted) {
        setState(() => error = 'This saved walk could not be opened.');
      }
    }
  }

  void _fit() {
    fitRequest++;
  }

  Future<void> _settings() async {
    var path = pathHz, heading = headingHz;
    var body = followBody, pace = heatmap, record = capture;
    final apply = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Walk settings',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Text('Rates apply to your next walk.'),
                const SizedBox(height: 16),
                const Text('Path updates · ResNet'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final hz in [10, 20, 40])
                      ChoiceChip(
                        label: Text('$hz Hz'),
                        selected: path == hz,
                        onSelected: (_) => update(() => path = hz),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('Body facing and turn assistance · LSTM'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final hz in [0, 10, 20, 40])
                      ChoiceChip(
                        label: Text(hz == 0 ? 'Off' : '$hz Hz'),
                        selected: heading == hz,
                        onSelected: (_) => update(() => heading = hz),
                      ),
                  ],
                ),
                SwitchListTile(
                  title: const Text('Follow body facing'),
                  subtitle: const Text(
                    'Changes the arrow and camera direction.',
                  ),
                  value: body && heading != 0,
                  onChanged: heading == 0
                      ? null
                      : (v) => update(() => body = v),
                ),
                SwitchListTile(
                  title: const Text('Pace heatmap'),
                  value: pace,
                  onChanged: (v) => update(() => pace = v),
                ),
                SwitchListTile(
                  title: const Text('Record sensor trace'),
                  subtitle: const Text(
                    'Save local samples for the next walk only.',
                  ),
                  value: record,
                  onChanged: (v) => update(() => record = v),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(sheet, true),
                  child: const Text('Save settings'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (apply == true && mounted) {
      setState(() {
        pathHz = path;
        headingHz = heading;
        followBody = body && heading != 0;
        heatmap = pace;
        capture = record;
      });
      try {
        await const MethodChannel('druva/info').invokeMethod('saveWalkRates', [
          path,
          heading,
          followBody ? 1 : 0,
          heatmap ? 1 : 0,
        ]);
      } on MissingPluginException {
        return;
      }
    }
  }

  void _play() {
    if (replay?.isActive == true) {
      replay?.cancel();
      setState(() {});
      return;
    }
    if (index == fixes.length - 1) index = 0;
    final start = fixes[index].seconds;
    final timer = Stopwatch()..start();
    replay = Timer.periodic(const Duration(milliseconds: 50), (t) {
      final target = start + timer.elapsedMilliseconds / 1000 * 2;
      while (index < fixes.length - 1 && fixes[index + 1].seconds <= target) {
        index++;
      }
      if (index == fixes.length - 1) t.cancel();
      setState(() {});
    });
    setState(() {});
  }

  @override
  void dispose() {
    generation++;
    stream?.cancel();
    tick?.cancel();
    replay?.cancel();
    bearing.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final summary = phase == _Phase.summary, ready = phase == _Phase.ready;
    final active = phase == _Phase.walking;
    final title = switch (phase) {
      _Phase.ready => 'Walk',
      _Phase.walking => timestamp == null ? 'Finding motion' : 'Walking',
      _Phase.paused => 'Paused',
      _Phase.summary => 'Walk summary',
    };
    return Scaffold(
      backgroundColor: _canvas,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = bounds.maxHeight < 480;
            final panel = Padding(
              padding: EdgeInsets.fromLTRB(18, compact ? 2 : 10, 18, 8),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!ready && fixes.isNotEmpty)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onVerticalDragEnd: (d) {
                        final v = d.primaryVelocity ?? 0;
                        if (v.abs() > 60) setState(() => details = v < 0);
                      },
                      onTap: () => setState(() => details = !details),
                      child: Semantics(
                        button: true,
                        label: 'Expand or collapse walk insights',
                        child: SizedBox(
                          height: 18,
                          width: double.infinity,
                          child: Center(
                            child: Container(
                              width: 36,
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.white38,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (error != null)
                    Text(
                      error!,
                      style: const TextStyle(color: Colors.amberAccent),
                    ),
                  if (!ready)
                    Row(
                      children: [
                        _metric(
                          'Speed',
                          phase == _Phase.paused ||
                                  (active && timestamp == null)
                              ? '—'
                              : '${(fix.speed * 3.6).toStringAsFixed(1)} km/h',
                          () => setState(() => speedColors = !speedColors),
                        ),
                        _metric(
                          'Walked',
                          _meters(fix.distance),
                          () => setState(() => details = !details),
                        ),
                        _metric(
                          'From start',
                          _meters(fix.point.distance),
                          () => setState(() {
                            chord = !chord;
                            if (chord) _fit();
                          }),
                        ),
                      ],
                    ),
                  if (!ready && fixes.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => setState(() => details = !details),
                      icon: Icon(
                        details ? Icons.expand_less : Icons.expand_more,
                      ),
                      label: Text(details ? 'Hide insights' : 'Walk insights'),
                    ),
                  if (summary && missingNs > 0)
                    Text(
                      'Motion tracking interrupted for ${(missingNs / 1e9).toStringAsFixed(1)} s.',
                    ),
                  if (details && fixes.isNotEmpty && !ready) _insights(summary),
                  if (ready)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        'Your walking route, drawn as you move.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  Row(
                    children: [
                      if (!summary)
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: _mint,
                              foregroundColor: _canvas,
                            ),
                            onPressed: active
                                ? _pause
                                : () => _start(resume: phase == _Phase.paused),
                            icon: Icon(
                              active ? Icons.pause : Icons.directions_walk,
                            ),
                            label: Text(
                              active
                                  ? 'Pause'
                                  : ready
                                  ? 'Start walk'
                                  : 'Resume',
                            ),
                          ),
                        ),
                      if (ready) ...[
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(builder: (_) => const IndoorPage()),
                            ),
                            icon: const Icon(Icons.near_me_outlined, size: 18),
                            label: const Text('Indoor navigation', textAlign: TextAlign.center),
                          ),
                        ),
                      ],
                      if (!ready && !summary) ...[
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: _finish,
                          child: const Text('Finish'),
                        ),
                      ],
                      if (summary) ...[
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: _play,
                            icon: Icon(
                              replay?.isActive == true
                                  ? Icons.pause
                                  : Icons.play_arrow,
                            ),
                            label: const Text('Replay 2×'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        OutlinedButton(
                          onPressed: saving
                              ? null
                              : () {
                                  replay?.cancel();
                                  setState(() {
                                    phase = _Phase.ready;
                                    details = false;
                                    fixes.clear();
                                    sceneId++;
                                    chord = false;
                                    bearing.value = null;
                                  });
                                },
                          child: const Text('Done'),
                        ),
                      ],
                    ],
                  ),
                  if (ready && latest != null)
                    TextButton(
                      onPressed: () => _open(latest!),
                      child: const Text('Open last walk'),
                    ),
                ],
              ),
            );
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Row(
                    children: [
                      const Icon(Icons.explore_outlined, color: _mint),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      if (!ready)
                        Text(
                          _time(
                            summary
                                ? totalTime
                                : clock.elapsedMilliseconds / 1000,
                          ),
                        ),
                      if (ready)
                        PopupMenuButton<String>(
                          onSelected: (v) async {
                            if (v == 'settings') {
                              await _settings();
                              return;
                            }
                            if (v == 'tools') {
                              await Navigator.of(context).push(
                                MaterialPageRoute(builder: widget.instruments),
                              );
                              return;
                            }
                            final files = await _files();
                            if (!context.mounted) return;
                            final selected = await showModalBottomSheet<File>(
                              context: context,
                              builder: (c) => files.isEmpty
                                  ? const Center(
                                      child: Text(
                                        'Your saved walks will appear here.',
                                      ),
                                    )
                                  : ListView(
                                      children: files.map((f) {
                                        final id = int.tryParse(
                                          f.uri.pathSegments.last
                                              .split('.')
                                              .first,
                                        );
                                        return ListTile(
                                          leading: const Icon(Icons.route),
                                          title: Text(
                                            id == null
                                                ? 'Walk'
                                                : DateTime.fromMillisecondsSinceEpoch(
                                                        id,
                                                      )
                                                      .toLocal()
                                                      .toString()
                                                      .split('.')
                                                      .first,
                                          ),
                                          onTap: () => Navigator.pop(c, f),
                                        );
                                      }).toList(),
                                    ),
                            );
                            if (selected != null) await _open(selected);
                          },
                          itemBuilder: (_) => const [
                            PopupMenuItem(
                              value: 'settings',
                              child: Text('Walk settings'),
                            ),
                            PopupMenuItem(
                              value: 'history',
                              child: Text('Walk history'),
                            ),
                            PopupMenuItem(
                              value: 'tools',
                              child: Text('Instruments'),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: _TrailView(
                    key: ValueKey(sceneId),
                    fixes: fixes,
                    index: summary ? index : fixes.length - 1,
                    liveHeading: bearing,
                    live: active,
                    chord: chord,
                    fitRequest: fitRequest,
                    legend: speedColors,
                    heatmap: heatmap,
                    body: bodyMode,
                    review: summary,
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: bounds.maxHeight * (compact ? 0.54 : 0.48),
                  ),
                  child: SingleChildScrollView(child: panel),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _metric(String label, String value, VoidCallback tap) => Expanded(
    child: InkWell(
      onTap: tap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            Text(label, style: const TextStyle(color: Colors.white70)),
            FittedBox(
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 21,
                  fontFeatures: [ui.FontFeature.tabularFigures()],
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _insights(bool summary) {
    final current = summary ? index : fixes.length - 1;
    final duration = fix.seconds;
    var moving = 0.0, still = 0.0, far = 0.0, peak = 0.0;
    double lastSplitTime = 0;
    final splitTimes = <double>[];
    final splitLength = fixes.last.distance >= 2000 ? 1000 : 100;
    for (var i = 0; i <= current; i++) {
      final f = fixes[i];
      far = math.max(far, f.point.distance);
      peak = math.max(peak, f.speed);
      if (i > 0 && f.segment == fixes[i - 1].segment) {
        final prev = fixes[i - 1];
        final dt = f.seconds - prev.seconds;
        if (f.speed >= .25) {
          moving += dt;
        } else {
          still += dt;
        }
        final milestone = (splitTimes.length + 1) * splitLength;
        if (f.distance >= milestone && f.distance > prev.distance) {
          final crossed =
              prev.seconds +
              dt * (milestone - prev.distance) / (f.distance - prev.distance);
          splitTimes.add(crossed - lastSplitTime);
          lastSplitTime = crossed;
        }
      }
    }
    final pace = fix.distance > 0 ? duration * 1000 / fix.distance : 0.0;
    return Column(
      children: [
        Semantics(
          label: 'Speed over time',
          child: SizedBox(
            height: 40,
            width: double.infinity,
            child: CustomPaint(painter: _SpeedPainter(fixes, current)),
          ),
        ),
        if (summary && fixes.length > 1)
          Slider(
            semanticFormatterCallback: (v) => _time(fixes[v.round()].seconds),
            value: index.toDouble(),
            max: (fixes.length - 1).toDouble(),
            onChanged: (v) {
              replay?.cancel();
              setState(() => index = v.round());
            },
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 16,
            runSpacing: 3,
            children: [
              Text('Pace  ${pace > 0 ? _time(pace) : '—'} /km'),
              Text('Moving  ${_time(moving)}'),
              Text('Still  ${_time(still)}'),
              Text(
                'Average  ${(duration > 0 ? fix.distance / duration * 3.6 : 0).toStringAsFixed(1)} km/h',
              ),
              Text('Farthest  ${_meters(far)}'),
              Text('Peak  ${(peak * 3.6).toStringAsFixed(1)} km/h'),
            ],
          ),
        ),
        if (splitTimes.isNotEmpty) ...[
          Text('$splitLength m splits'),
          for (
            var i = math.max(0, splitTimes.length - 5);
            i < splitTimes.length;
            i++
          )
            Row(
              children: [
                SizedBox(
                  width: 65,
                  child: Text(_meters((i + 1) * splitLength.toDouble())),
                ),
                Expanded(
                  child: LinearProgressIndicator(
                    value: splitTimes[i] / splitTimes.reduce(math.max),
                    color: _mint,
                  ),
                ),
                SizedBox(
                  width: 50,
                  child: Text(_time(splitTimes[i]), textAlign: TextAlign.end),
                ),
              ],
            ),
        ],
      ],
    );
  }
}

class _SpeedPainter extends CustomPainter {
  _SpeedPainter(this.fixes, this.index);
  final List<_Fix> fixes;
  final int index;
  @override
  void paint(Canvas c, Size s) {
    if (fixes.length < 2) return;
    final maxSpeed = fixes.fold(0.5, (double m, f) => math.max(m, f.speed));
    Offset p(int i) => Offset(
      s.width * fixes[i].seconds / math.max(.1, fixes.last.seconds),
      s.height - 3 - (s.height - 6) * fixes[i].speed / maxSpeed,
    );
    final path = Path();
    for (var i = 0; i < fixes.length; i++) {
      final a = p(i);
      if (i == 0 || fixes[i].segment != fixes[i - 1].segment) {
        path.moveTo(a.dx, a.dy);
      } else {
        path.lineTo(a.dx, a.dy);
      }
    }
    c.drawPath(
      path,
      Paint()
        ..color = _mint
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    c.drawCircle(p(index), 4, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_SpeedPainter old) => true;
}
