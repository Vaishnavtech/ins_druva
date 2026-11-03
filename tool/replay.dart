import 'dart:io';

import 'package:ins_druva/engine.dart';

// Run with dart run tool/replay.dart recording.csv [walking|vehicle|inertial] [calibration seconds].
Future<void> main(List<String> args) async {
  if (args.isEmpty ||
      args.length > 3 ||
      (args.length > 1 &&
          !['walking', 'vehicle', 'inertial'].contains(args[1]))) {
    stderr.writeln(
      'Usage: replay recording.csv [walking|vehicle|inertial] [calibration seconds]',
    );
    exitCode = 64;
    return;
  }
  final rows = (await File(args.first).readAsLines()).skip(1);
  final meta = rows.first.split(',');
  final hasMeta = meta.first == '#session';
  final recordedStep = hasMeta && meta.length > 3 ? double.parse(meta[3]) : 0.0;
  // Older walking recordings used acceleration integration unless explicitly overridden.
  final mode = args.length > 1
      ? args[1]
      : hasMeta && meta[1] == 'vehicle'
      ? 'vehicle'
      : recordedStep > 0
      ? 'walking'
      : 'inertial';
  final engine = NavigatorEngine(
    stepLength: mode == 'walking'
        ? (recordedStep > 0 ? recordedStep : 0.70)
        : null,
    restUpdates: mode != 'vehicle',
    calibrationSeconds: args.length > 2
        ? double.parse(args[2])
        : hasMeta
        ? double.parse(meta[2])
        : 4,
  )..phase = Phase.calibrating;
  stdout.writeln('time_ns,x_m,y_m,peak_acceleration_m_s2');
  for (final row in rows) {
    if (row.startsWith('#')) {
      if (row == '#pause') engine.pause();
      if (row == '#resume') engine.phase = Phase.tracking;
      if (row == '#standstill') engine.velocity = Vector3.zero();
      continue;
    }
    final fields = row.split(',');
    final type = int.parse(fields[0]);
    engine.add(
      type,
      int.parse(fields[1]),
      Vector3(
        double.parse(fields[2]),
        double.parse(fields[3]),
        double.parse(fields[4]),
      ),
      accuracy: int.parse(fields[5]),
    );
    if (type == 1 && engine.phase == Phase.tracking) {
      stdout.writeln(
        '${fields[1]},${engine.position.x},${engine.position.y},${engine.peakAcceleration}',
      );
    }
  }
}
