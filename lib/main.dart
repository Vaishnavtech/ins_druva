import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'engine.dart';
import 'trace_map.dart';

void main() => runApp(const DruvaApp());

class DruvaApp extends StatelessWidget {
  const DruvaApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'INS DRUVA',
    theme: ThemeData.dark(useMaterial3: true),
    home: const Console(),
  );
}

class Console extends StatefulWidget {
  const Console({super.key});
  @override
  State<Console> createState() => _ConsoleState();
}

class _ConsoleState extends State<Console> with WidgetsBindingObserver {
  var engine = NavigatorEngine(),
      baseline = NavigatorEngine(restUpdates: false);
  String? turnaround;
  final points = <Offset>[], accuracy = <int, int>{};
  List sensors = [];
  String status = 'Checking sensors';
  bool ready = false;
  int tab = 0, lastPoint = 0;
  double duration = 4;
  double? truth, forward;
  String experiment = 'Unspecified';
  StreamSubscription<dynamic>? stream;
  Timer? refresh, watchdog;
  final lastSeen = <int, int>{};
  final clock = Stopwatch()..start();
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    probe();
  }

  Future<void> probe() async {
    try {
      final list = await const MethodChannel(
        'druva/info',
      ).invokeListMethod('sensors');
      if (!mounted) return;
      sensors = list ?? [];
      final types = sensors.map((s) => s['type']).toSet();
      ready = types.containsAll({1, 2, 4});
      status = ready
          ? 'Accelerometer and gyroscope ready'
          : 'Accelerometer, gyroscope, and magnetometer required';
    } catch (_) {
      status = 'Android motion sensors unavailable';
    }
    if (mounted) setState(() {});
  }

  void start() {
    engine = NavigatorEngine(calibrationSeconds: duration)
      ..phase = Phase.calibrating;
    baseline = NavigatorEngine(calibrationSeconds: duration, restUpdates: false)
      ..phase = Phase.calibrating;
    turnaround = null;
    points.clear();
    accuracy.clear();
    lastSeen.clear();
    forward = null;
    truth = null;
    experiment = 'Unspecified';
    lastPoint = 0;
    status = 'Receiving motion sensors';
    final began = clock.elapsedMilliseconds;
    stream = const EventChannel('druva/imu').receiveBroadcastStream().listen(
      (data) {
        final e = data as List;
        final type = e[0] as int, time = e[1] as int;
        lastSeen[type] = clock.elapsedMilliseconds;
        accuracy[type] = e[5];
        final sample = Vector3(e[2], e[3], e[4]);
        if (type != 2) baseline.add(type, time, sample);
        engine.add(type, time, sample, accuracy: e[5]);
        if (engine.phase == Phase.tracking && points.isEmpty) {
          points.add(Offset.zero);
        }
        if (type == 1 &&
            engine.phase == Phase.tracking &&
            time - lastPoint >= 50000000) {
          points.add(Offset(engine.position.x, engine.position.y));
          lastPoint = time;
        }
      },
      onError: (Object e) => stop('Sensor error: $e'),
      onDone: () {
        if (stream != null) stop('Sensor stream ended');
      },
    );
    refresh = Timer.periodic(
      const Duration(milliseconds: 100),
      (_) => setState(() {}),
    );
    watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if ([1, 4].any(
        (type) => clock.elapsedMilliseconds - (lastSeen[type] ?? began) > 2500,
      )) {
        stop('Stopped · sensor data interrupted');
      }
    });
    setState(() {});
  }

  void stop(String message) {
    final subscription = stream;
    stream = null;
    subscription?.cancel();
    refresh?.cancel();
    watchdog?.cancel();
    if (points.isNotEmpty) {
      points.add(Offset(engine.position.x, engine.position.y));
    }
    engine.phase = points.isEmpty ? Phase.standby : Phase.review;
    setState(() => status = message);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && stream != null) {
      stop('Stopped · app in background');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    stream?.cancel();
    refresh?.cancel();
    watchdog?.cancel();
    super.dispose();
  }

  String f(double n) => n.toStringAsFixed(2);
  String vec(Vector3 v) => [v.x, v.y, v.z].map(f).join('   ');
  String deg(double n) => '${f(n * 180 / math.pi)}°';
  String get headingStatus {
    if (!engine.magneticFrame) return 'Relative heading · gyro only';
    final recent = (engine.times[4]! - engine.lastCompassUpdate!) < 500000000;
    final bearing = engine.attitude.pitch.abs() < 1.48
        ? deg((math.pi / 2 - engine.attitude.yaw) % (2 * math.pi))
        : '—';
    return 'Phone +X · $bearing magnetic · ${recent ? "compass aided" : "gyro only"}';
  }

  Widget diagnostics() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(status),
      const Divider(),
      for (final s in sensors)
        ListTile(
          title: Text(s['name']),
          subtitle: Text(
            'Type ${s['type']}  ·  Range ${s['range']}  ·  Resolution ${s['resolution']}\nMinimum interval ${s['minDelayUs']} µs\nXYZ ${engine.raw[s['type']] == null ? '—' : vec(engine.raw[s['type']]!)}  ·  ${f(engine.rates[s['type']] ?? 0)} Hz\nTimestamp ${engine.times[s['type']] ?? '—'} ns  ·  Accuracy ${accuracy[s['type']] ?? '—'}',
          ),
        ),
      Text('Stationary calibration  ${duration.round()} s'),
      Slider(
        value: duration,
        min: 3,
        max: 5,
        divisions: 2,
        onChanged: stream == null ? (v) => setState(() => duration = v) : null,
      ),
      Text(
        'Gyro bias (rad/s)   ${vec(engine.gyroscope.mean + engine.gyroAdjustment)}\nStationary RMS noise   ${f(engine.accelerometer.noise)} m/s²   ·   ${f(engine.gyroscope.noise)} rad/s\nSkipped timing intervals   ${engine.gaps}',
      ),
      const Divider(),
      Text(
        'Velocity (m/s)   ${vec(engine.velocity)}\nLinear acceleration (m/s²)   ${vec(engine.linear)}\n$headingStatus\nFrame yaw   ${deg(engine.attitude.yaw)}\nRoll   ${deg(engine.attitude.roll)}     Pitch   ${deg(engine.attitude.pitch)}',
      ),
      TextButton(
        onPressed:
            engine.phase == Phase.tracking && engine.attitude.pitch.abs() < 1.48
            ? () => setState(() => forward = engine.attitude.yaw)
            : null,
        child: const Text('Align forward to projected phone +X'),
      ),
      Text(
        forward == null
            ? 'Vehicle forward unaligned. Point the right edge along travel before aligning.'
            : 'Forward acceleration   ${f(engine.linear.x * math.cos(forward!) + engine.linear.y * math.sin(forward!))} m/s² (initial travel axis)',
      ),
    ],
  );
  Widget review() => Wrap(
    spacing: 12,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      DropdownButton<String>(
        value: experiment,
        items: [
          'Unspecified',
          'Stationary',
          'Closed loop',
          'Straight line',
          'Rotation only',
          'Mounted vehicle',
        ].map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
        onChanged: (v) => setState(() {
          experiment = v!;
          truth = null;
        }),
      ),
      if (experiment == 'Straight line')
        SizedBox(
          width: 135,
          child: TextField(
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Measured metres'),
            onChanged: (v) => setState(() => truth = double.tryParse(v)),
          ),
        ),
      if (['Stationary', 'Rotation only', 'Closed loop'].contains(experiment))
        Text('Assuming end at origin · error ${f(engine.position.length)} m'),
      if (experiment == 'Straight line' &&
          truth != null &&
          truth!.isFinite &&
          truth! > 0)
        Text(
          'Displacement magnitude error ${f(engine.position.length - truth!)} m',
        ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final p = engine.phase;
    return Scaffold(
      appBar: AppBar(
        title: const Text('INS DRUVA'),
        actions: const [
          Padding(padding: EdgeInsets.only(right: 12), child: Text('Overhead INS')),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.timeline), label: 'Navigate'),
          NavigationDestination(
            icon: Icon(Icons.sensors),
            label: 'Diagnostics',
          ),
        ],
      ),
      body: SafeArea(
        child: IndexedStack(
          index: tab,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text('${p.name.toUpperCase()}  ·  $status'),
                ),
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      TraceMap(points, engine.attitude.yaw),
                      if (p == Phase.calibrating)
                        const Center(
                          child: Card(
                            child: Padding(
                              padding: EdgeInsets.all(16),
                              child: Text('Keep your phone steady.'),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Flexible(
                  fit: FlexFit.loose,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('X / Y / Z   ${vec(engine.position)} m'),
                        Text(
                          'Ground speed ${f(math.sqrt(engine.velocity.x * engine.velocity.x + engine.velocity.y * engine.velocity.y))} m/s   ·   ${f(engine.elapsed)} s',
                        ),
                        Text(
                          'From start ${f(Offset(engine.position.x, engine.position.y).distance)} m   ·   Ground path ${f(engine.groundDistance)} m',
                        ),
                        Text(
                          '$headingStatus\n${engine.magneticFrame ? "Magnetic east / north / up" : "Relative frame"} · Position accumulates drift.',
                          style: const TextStyle(color: Colors.amber),
                        ),
                        if (p == Phase.tracking || p == Phase.review) ...[
                          Text(
                            engine.resting
                                ? 'Rest detected · velocity held at zero'
                                : 'Rest-aided INS · motion integration',
                          ),
                          Text(
                            'Distance from start: aided ${f(engine.position.length)} m · raw ${f(baseline.position.length)} m',
                          ),
                          if (turnaround != null) Text(turnaround!),
                          if (p == Phase.tracking && turnaround == null)
                            TextButton(
                              onPressed: () => setState(() {
                                turnaround =
                                    'At turnaround: aided ${f(engine.position.length)} m · raw ${f(baseline.position.length)} m';
                              }),
                              child: const Text('Mark turnaround'),
                            ),
                        ],
                        if (p == Phase.review) review(),
                        Wrap(
                          spacing: 8,
                          children: [
                            if (stream == null)
                              FilledButton(
                                onPressed: ready ? start : null,
                                child: const Text('START INS'),
                              ),
                            if (p == Phase.tracking || p == Phase.paused)
                              OutlinedButton(
                                onPressed: () => setState(() {
                                  if (p == Phase.tracking) {
                                    baseline.pause();
                                    engine.pause();
                                  } else {
                                    baseline.phase = Phase.tracking;
                                    engine.phase = Phase.tracking;
                                  }
                                }),
                                child: Text(
                                  p == Phase.paused ? 'RESUME' : 'PAUSE',
                                ),
                              ),
                            if (stream != null)
                              FilledButton(
                                onPressed: () => stop('Run ended'),
                                child: const Text('STOP'),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            diagnostics(),
          ],
        ),
      ),
    );
  }
}
