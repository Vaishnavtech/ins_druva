import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _mint = Color(0xff83f4cd);
const _canvas = Color(0xff101a20);

enum _Phase { ready, walking, paused, summary }

class _Fix {
  const _Fix(
    this.point,
    this.seconds,
    this.speed,
    this.heading,
    this.distance,
    this.segment,
  );
  final Offset point;
  final double seconds, speed, heading, distance;
  final int segment;
  List<num> get json => [
    point.dx,
    point.dy,
    seconds,
    speed,
    heading,
    distance,
    segment,
  ];
  factory _Fix.read(List v) => _Fix(
    Offset(v[0].toDouble(), v[1].toDouble()),
    v[2].toDouble(),
    v[3].toDouble(),
    v[4].toDouble(),
    v[5].toDouble(),
    v[6] as int,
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
  late final followAnimation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 350),
  );
  late final trailAnimation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 110),
  );
  var phase = _Phase.ready;
  var follow = true, chord = false, speedColors = false, details = false;
  var generation = 0, segment = 0, index = 0;
  int? timestamp, epoch;
  double scale = 7, baseScale = 7, totalTime = 0;
  Offset center = Offset.zero, focalWorld = Offset.zero;
  Size view = Size.zero;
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
      center = Offset.zero;
      scale = 7;
      details = false;
      totalTime = 0;
      segment = 0;
    }
    final id = ++generation;
    setState(() {
      phase = _Phase.walking;
      timestamp = null;
      epoch = null;
      follow = true;
      error = null;
      segment++;
    });
    clock.start();
    stream = channel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (!mounted || id != generation) return;
        final e = event as List;
        final t = e[0] as int;
        final same =
            timestamp != null &&
            epoch == e[1] &&
            t > timestamp! &&
            t - timestamp! <= 300000000;
        final dt = same ? (t - timestamp!) / 1e9 : 0.0;
        if (!same && timestamp != null) segment++;
        timestamp = t;
        epoch = e[1] as int;
        final velocity = Offset(e[2] as double, -(e[3] as double));
        final previous = fix;
        final point = previous.point + velocity * dt;
        setState(
          () => fixes.add(
            _Fix(
              point,
              same ? previous.seconds + dt : clock.elapsedMilliseconds / 1000,
              velocity.distance,
              math.atan2(e[4] as double, e[5] as double),
              previous.distance + velocity.distance * dt,
              segment,
            ),
          ),
        );
        trailAnimation.forward(from: 0);
      },
      onError: (Object e) {
        if (id == generation && mounted) {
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
        totalTime = (data['duration'] as num).toDouble();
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
    var box = Rect.fromPoints(Offset.zero, Offset.zero);
    for (final f in fixes) {
      box = box.expandToInclude(Rect.fromPoints(f.point, f.point));
    }
    center = box.center;
    follow = false;
    scale = math
        .min(
          (view.width - 60) / (box.width + 1),
          (view.height - 58) / (box.height + 1),
        )
        .clamp(.02, 24.0);
  }

  void _recenter() {
    final from = center;
    followAnimation.stop();
    final animation = CurvedAnimation(
      parent: followAnimation,
      curve: Curves.easeOutCubic,
    );
    void move() {
      if (mounted) {
        setState(() => center = Offset.lerp(from, fix.point, animation.value)!);
      }
    }

    animation.addListener(move);
    followAnimation
        .forward(from: 0)
        .orCancel
        .then((_) {
          if (mounted) setState(() => follow = true);
        })
        .catchError((Object _) {})
        .whenComplete(() {
          animation.removeListener(move);
          animation.dispose();
        });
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
    followAnimation.dispose();
    trailAnimation.dispose();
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
                          () => setState(() => chord = !chord),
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
                                    center = Offset.zero;
                                    scale = 7;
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
                  child: LayoutBuilder(
                    builder: (context, box) {
                      view = box.biggest;
                      final anchor = view.center(Offset.zero);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          GestureDetector(
                            onScaleStart: (d) {
                              followAnimation.stop();
                              baseScale = scale;
                              focalWorld =
                                  (d.localFocalPoint - anchor) / scale + center;
                            },
                            onScaleUpdate: (d) => setState(() {
                              follow = false;
                              scale = (baseScale * d.scale).clamp(.02, 80.0);
                              center =
                                  focalWorld -
                                  (d.localFocalPoint - anchor) / scale;
                            }),
                            child: AnimatedBuilder(
                              animation: trailAnimation,
                              builder: (context, _) {
                                final live =
                                    active &&
                                    fixes.length > 1 &&
                                    fixes[fixes.length - 2].segment ==
                                        fix.segment;
                                final point = live
                                    ? Offset.lerp(
                                        fixes[fixes.length - 2].point,
                                        fix.point,
                                        trailAnimation.value,
                                      )!
                                    : fix.point;
                                if (follow) {
                                  final delta = point - center;
                                  final margin =
                                      math.min(view.width, view.height) *
                                      .12 /
                                      scale;
                                  if (delta.distance > margin) {
                                    center =
                                        point - delta / delta.distance * margin;
                                  }
                                }
                                return CustomPaint(
                                  painter: _RoutePainter(
                                    fixes,
                                    summary ? index : fixes.length - 1,
                                    center,
                                    point,
                                    scale,
                                    chord,
                                    speedColors,
                                  ),
                                );
                              },
                            ),
                          ),
                          if (!follow && !ready)
                            Positioned(
                              right: 12,
                              top: 8,
                              child: IconButton.filledTonal(
                                tooltip: 'Recenter',
                                onPressed: _recenter,
                                icon: const Icon(Icons.my_location),
                              ),
                            ),
                        ],
                      );
                    },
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

class _RoutePainter extends CustomPainter {
  _RoutePainter(
    this.fixes,
    this.index,
    this.center,
    this.point,
    this.scale,
    this.chord,
    this.speedColors,
  );
  final List<_Fix> fixes;
  final int index;
  final Offset center, point;
  final double scale;
  final bool chord, speedColors;
  @override
  void paint(Canvas c, Size s) {
    c.clipRect(Offset.zero & s);
    final mid = s.center(Offset.zero);
    Offset p(Offset world) => mid + (world - center) * scale;
    final grid = Paint()..color = const Color(0xff203139);
    final step = math.pow(2, (math.log(44 / scale) / math.ln2).round()) * scale;
    final origin = p(Offset.zero);
    for (double x = origin.dx % step; x < s.width; x += step) {
      c.drawLine(Offset(x, 0), Offset(x, s.height), grid);
    }
    for (double y = origin.dy % step; y < s.height; y += step) {
      c.drawLine(Offset(0, y), Offset(s.width, y), grid);
    }
    c.drawCircle(
      origin,
      7,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white60,
    );
    if (index < 0) {
      for (final radius in [23.0, 46.0]) {
        c.drawCircle(
          origin,
          radius,
          Paint()
            ..color = _mint.withValues(alpha: .13)
            ..style = PaintingStyle.stroke,
        );
      }
      c.drawCircle(origin, 3, Paint()..color = _mint);
      final label = TextPainter(
        text: const TextSpan(
          text: 'STARTING POINT',
          style: TextStyle(
            color: Colors.white60,
            fontSize: 10,
            letterSpacing: 2,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(c, origin + Offset(-label.width / 2, 55));
      return;
    }
    final pen = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i <= index; i++) {
      if (fixes[i].segment != fixes[i - 1].segment) continue;
      pen.color = speedColors
          ? Color.lerp(
              const Color(0xff6aa9ff),
              const Color(0xfff4bc67),
              (fixes[i].speed / 2.2).clamp(0, 1),
            )!
          : _mint;
      c.drawLine(
        p(fixes[i - 1].point),
        p(i == index ? point : fixes[i].point),
        pen,
      );
    }
    final tip = p(point);
    if (chord && (tip - origin).distance > 1) {
      final delta = tip - origin;
      final length = delta.distance;
      final visibleStart = math.max(
        0.0,
        length - math.max(s.width, s.height) * 2,
      );
      for (double d = visibleStart; d < length; d += 10) {
        c.drawLine(
          origin + delta * (d / length),
          origin + delta * (math.min(d + 5, length) / length),
          Paint()..color = Colors.white70,
        );
      }
    }
    c.save();
    c.translate(tip.dx, tip.dy);
    c.rotate(fixes[index].heading);
    c.drawPath(
      Path()
        ..moveTo(0, -19)
        ..lineTo(9, -4)
        ..lineTo(-9, -4)
        ..close(),
      Paint()..color = _mint,
    );
    c.drawCircle(Offset.zero, 7, Paint()..color = Colors.white);
    c.restore();
  }

  @override
  bool shouldRepaint(_RoutePainter old) => true;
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
