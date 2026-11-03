import 'dart:async';
import 'dart:io';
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
  bool stepWalking = true, vehicle = false, kmh = false, record = false;
  double savedPeak = 0;
  String? recordDirectory, lastRecording;
  IOSink? recording;
  static const info = MethodChannel('druva/info');
  int tab = 0, lastPoint = 0;
  double duration = 5, stepLength = 0.70;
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
      savedPeak = await info.invokeMethod<double>('peak') ?? 0;
      stepLength = await info.invokeMethod<double>('stride') ?? 0.70;
      recordDirectory = await info.invokeMethod<String>('recordDirectory');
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

  Future<void> confirmStart() async {
    if (!vehicle && stepWalking) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          icon: const Icon(Icons.arrow_upward),
          title: const Text('Confirm walking direction'),
          content: const Text(
            'Hold the phone in portrait with the top edge pointing where you will walk. Keep it still for calibration.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Top edge forward'),
            ),
          ],
        ),
      );
      if (!mounted || ok != true) return;
    }
    start();
  }

  void start() {
    engine = NavigatorEngine(
      calibrationSeconds: duration,
      restUpdates: !vehicle,
      stepLength: vehicle || !stepWalking ? null : stepLength,
    )..phase = Phase.calibrating;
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
    if (record && recordDirectory != null) {
      lastRecording =
          '$recordDirectory/ins-${DateTime.now().millisecondsSinceEpoch}.csv';
      final sink = File(lastRecording!).openWrite();
      recording = sink;
      sink.writeln('type,time_ns,x,y,z,accuracy');
      sink.writeln(
        '#session,${vehicle ? 'vehicle' : 'walking'},$duration,${stepWalking && !vehicle ? stepLength : 0}',
      );
      sink.done.catchError((Object error) {
        if (identical(recording, sink)) recording = null;
        if (mounted) setState(() => status = 'Recording failed: $error');
      });
    }
    final began = clock.elapsedMilliseconds;
    stream = const EventChannel('druva/imu').receiveBroadcastStream().listen(
      (data) {
        final e = data as List;
        recording?.writeln(e.join(','));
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
    final sink = recording;
    recording = null;
    if (sink != null) unawaited(sink.close().catchError((Object _) {}));
    if (engine.peakAcceleration > savedPeak) {
      savedPeak = engine.peakAcceleration;
      unawaited(
        info.invokeMethod<void>('savePeak', savedPeak).catchError((Object e) {
          if (mounted) setState(() => status = 'Peak storage failed: $e');
        }),
      );
    }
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
    if (engine.stepLength != null)
      return 'Top edge · ${engine.topEdgeReliable ? 'heading available' : 'projection weak'} · ${engine.magneticFrame ? 'magnetic frame' : 'relative frame'}';
    if (!engine.magneticFrame) return 'Relative heading · gyro only';
    final recent = (engine.times[4]! - engine.lastCompassUpdate!) < 500000000;
    final bearing = engine.attitude.pitch.abs() < 1.48
        ? deg((math.pi / 2 - engine.attitude.yaw) % (2 * math.pi))
        : '—';
    return 'Phone +X · $bearing magnetic · ${recent ? "compass aided" : "gyro only"}';
  }

  Widget _instrumentRail() {
    Widget meter(String title, String value, String unit) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 11, color: Colors.white70),
          ),
          Text(
            value,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w600,
              color: Color(0xff70e3e4),
            ),
          ),
          Text(unit, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
    final speed = Offset(engine.velocity.x, engine.velocity.y).distance;
    return Container(
      width: 104,
      color: const Color(0xff10202d),
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            meter(
              'Ground speed',
              f(speed * (kmh ? 3.6 : 1)),
              kmh ? 'km/h' : 'm/s',
            ),
            TextButton(
              onPressed: () => setState(() => kmh = !kmh),
              child: Text(kmh ? 'Use m/s' : 'Use km/h'),
            ),
            const Divider(),
            meter(
              'From origin',
              f(Offset(engine.position.x, engine.position.y).distance),
              'm',
            ),
            meter('Ground path', f(engine.groundDistance), 'm'),
            meter('Acceleration', f(engine.linear.length), 'm/s² · linear'),
            meter('Peak this run', f(engine.peakAcceleration), 'm/s²'),
            meter(
              'Highest',
              f(math.max(savedPeak, engine.peakAcceleration)),
              'm/s² · all runs',
            ),
          ],
        ),
      ),
    );
  }

  Widget diagnostics() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(status),
      SwitchListTile(
        title: const Text('Record sensor CSV'),
        value: record,
        onChanged: stream == null ? (v) => setState(() => record = v) : null,
      ),
      SwitchListTile(
        title: const Text('Top-edge step tracking'),
        subtitle: const Text(
          'Walking mode · disable for the previous inertial estimate',
        ),
        value: stepWalking,
        onChanged: stream == null && !vehicle
            ? (v) => setState(() => stepWalking = v)
            : null,
      ),
      if (lastRecording != null) SelectableText(lastRecording!),
      Text('Position (m)   ${vec(engine.position)}'),
      Text(
        'From origin (3D): aided ${f(engine.position.length)} m · raw ${f(baseline.position.length)} m',
      ),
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
        max: 10,
        divisions: 7,
        onChanged: stream == null ? (v) => setState(() => duration = v) : null,
      ),
      Text(
        'Gyro bias (rad/s)   ${vec(engine.gyroscope.mean + engine.gyroAdjustment)}\nStationary RMS noise   ${f(engine.accelerometer.noise)} m/s²   ·   ${f(engine.gyroscope.noise)} rad/s\nSkipped timing intervals   ${engine.gaps}',
      ),
      const Divider(),
      Text(
        'Velocity (m/s)   ${vec(engine.velocity)}\nLinear acceleration (m/s²)   ${vec(engine.linear)}\n$headingStatus\nFrame yaw   ${deg(engine.attitude.yaw)}\nRoll   ${deg(engine.attitude.roll)}     Pitch   ${deg(engine.attitude.pitch)}',
      ),
      if (vehicle)
        TextButton(
          onPressed:
              engine.phase == Phase.tracking &&
                  engine.attitude.pitch.abs() < 1.48
              ? () => setState(() => forward = engine.attitude.yaw)
              : null,
          child: const Text('Align forward to projected phone +X'),
        ),
      if (vehicle)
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
        Text(
          'Horizontal error from origin · ${f(Offset(engine.position.x, engine.position.y).distance)} m',
        ),
      if (experiment == 'Straight line' &&
          engine.stepLength != null &&
          engine.steps > 0 &&
          truth != null &&
          truth!.isFinite &&
          truth! / engine.steps >= 0.15 &&
          truth! / engine.steps <= 1.8)
        TextButton(
          onPressed: () async {
            final length = truth! / engine.steps;
            await info.invokeMethod<void>('saveStride', length);
            if (mounted)
              setState(() {
                stepLength = length;
                status = 'Saved ${f(length)} m per step for future walks';
              });
          },
          child: Text('Calibrate with ${engine.steps} steps'),
        ),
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
          Padding(
            padding: EdgeInsets.only(right: 12),
            child: Text('Overhead INS'),
          ),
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
                  child: Text(
                    '${p.name.toUpperCase()}  ·  ${p == Phase.tracking && engine.stepLength != null ? '${engine.steps} steps · $headingStatus' : status}',
                  ),
                ),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            TraceMap(
                              points,
                              engine.stepLength == null
                                  ? engine.attitude.yaw
                                  : engine.walkHeading ?? math.pi / 2,
                            ),
                            if (p == Phase.calibrating)
                              Center(
                                child: Card(
                                  child: Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        LinearProgressIndicator(
                                          value: engine.calibrationProgress,
                                        ),
                                        Text(
                                          '${(100 * engine.calibrationProgress).round()}% · ${(duration * (1 - engine.calibrationProgress)).ceil()} s remaining',
                                        ),
                                        Text(
                                          engine.calibrationReset != null &&
                                                  (engine.times[1] ?? 0) -
                                                          engine
                                                              .calibrationReset! <
                                                      1000000000
                                              ? 'Movement detected — hold still'
                                              : 'Keep your phone steady.',
                                        ),
                                        Text(
                                          'Noise ${f(engine.accelerometer.noise)} m/s²',
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      _instrumentRail(),
                    ],
                  ),
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    if (turnaround != null) Text(turnaround!),
                    if (p == Phase.tracking && turnaround == null)
                      TextButton(
                        onPressed: () => setState(
                          () => turnaround =
                              'At turnaround: aided ${f(engine.position.length)} m · raw ${f(baseline.position.length)} m',
                        ),
                        child: const Text('Mark turnaround'),
                      ),
                    if (p == Phase.review) review(),
                    if (stream == null)
                      DropdownButton<bool>(
                        value: vehicle,
                        items: const [
                          DropdownMenuItem(
                            value: false,
                            child: Text('Walking'),
                          ),
                          DropdownMenuItem(value: true, child: Text('Vehicle')),
                        ],
                        onChanged: (v) => setState(() => vehicle = v!),
                      ),
                    if (vehicle && p == Phase.tracking)
                      TextButton(
                        onPressed: () => setState(() {
                          engine.velocity = Vector3.zero();
                          recording?.writeln('#standstill');
                        }),
                        child: const Text('At standstill'),
                      ),
                    if (stream == null)
                      FilledButton(
                        onPressed: ready ? confirmStart : null,
                        child: const Text('START INS'),
                      ),
                    if (p == Phase.tracking || p == Phase.paused)
                      OutlinedButton(
                        onPressed: () => setState(() {
                          if (p == Phase.tracking) {
                            baseline.pause();
                            engine.pause();
                            recording?.writeln('#pause');
                          } else {
                            baseline.phase = Phase.tracking;
                            engine.phase = Phase.tracking;
                            recording?.writeln('#resume');
                          }
                        }),
                        child: Text(p == Phase.paused ? 'RESUME' : 'PAUSE'),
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
            diagnostics(),
          ],
        ),
      ),
    );
  }
}
