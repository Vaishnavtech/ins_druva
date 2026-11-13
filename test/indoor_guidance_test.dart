import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ins_druva/indoor_feedback.dart';
import 'package:ins_druva/indoor_guidance.dart';
import 'package:ins_druva/indoor_map.dart';

IndoorGuidance walk(List<Offset> path, {double north = 0}) {
  Map<String, double> pt(Offset p) => {'x': p.dx, 'y': p.dy};
  final map = IndoorMap.parse(
    jsonEncode({
      'format': 'druvamap',
      'version': 1,
      'id': 'floor',
      'name': 'Floor',
      'calibration': {
        'metresPerDrawingUnit': 1,
        'mapUpMagneticBearingDegrees': north,
      },
      'coordinateSystem': {'units': 'metres', 'x': 'right', 'y': 'up'},
      'levels': [
        {
          'id': 'level',
          'name': 'Level',
          'features': [
            for (final (id, point) in [('from', path.first), ('to', path.last)])
              {
                'id': id,
                'type': 'spot',
                'name': id,
                'points': [pt(point)],
              },
          ],
          'mesh': {
            'winding': 'counterclockwise',
            'vertices': [
              for (final p in const [
                Offset.zero,
                Offset(40, 0),
                Offset(40, 40),
                Offset(0, 40),
              ])
                pt(p),
            ],
            'triangles': [
              {
                'vertices': [0, 1, 2],
                'neighbours': [-1, -1, 1],
              },
              {
                'vertices': [0, 2, 3],
                'neighbours': [0, -1, -1],
              },
            ],
          },
        },
      ],
    }),
  );
  return IndoorGuidance(
    map: map,
    start: map.spots.first,
    destination: map.spots.last,
    route: path,
  );
}

class Feed {
  final IndoorGuidance g;
  int ns = 0;
  Feed(this.g);
  void samples(
    int count,
    double east,
    double north, {
    double phone = 0,
    bool magnetic = true,
    void Function()? sample,
  }) {
    for (var i = 0; i < count; i++) {
      ns += 100000000;
      g.update([ns, 0, east, north, null, phone, true, magnetic, ns]);
      sample?.call();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'magnetic alignment rotates the velocity once; rotating only the phone leaves the marker fixed',
    () {
      final g = walk(const [Offset(3, 3), Offset(3, 34)], north: 90);
      final f = Feed(g)
        ..samples(7, 0, 0)
        ..samples(30, 1, 0, phone: math.pi / 2);
      expect(g.position.dx, closeTo(3, 1e-8));
      expect(g.position.dy, closeTo(6, 1e-8));
      expect(g.phoneBearing, closeTo(0, 1e-8));
      f.samples(30, 0, 0, phone: 0);
      expect(g.phoneBearing, closeTo(-math.pi / 2, 1e-8));
      expect(g.walkedMetres, closeTo(3, 1e-8));
    },
  );
  test(
    'walking, standing, pace and interruption preserve real accepted displacement',
    () {
      final g = walk(const [Offset(3, 3), Offset(38, 3)]);
      final f = Feed(g)
        ..samples(7, 0, 0)
        ..samples(65, .6, 0);
      final slow = g.remainingMetres / g.etaDuration.inSeconds;
      expect(g.moving, true);
      f.samples(10, 0, 0);
      expect(g.moving, true);
      f.samples(23, 0, 0);
      expect(g.paused, true);
      expect(g.moving, false);
      final before = g.walkedMetres;
      f.samples(65, 1.8, 0);
      expect(g.paused, false);
      expect(g.remainingMetres / g.etaDuration.inSeconds, greaterThan(slow));
      expect(g.walkedMetres - before, closeTo(11.7, .00001));
      final accepted = g.position;
      f.ns += 2000000000;
      f.samples(1, 1, 0);
      expect(g.needsAnchor, true);
      expect(g.position, accepted);
      expect(g.reanchor(g.map.spots.first), true);
      expect(g.walkedMetres, closeTo(15.6, .00001));
    },
  );
  test(
    'targets the next corner and asks for arrival on the reachable final approach',
    () {
      final g = walk(const [Offset(5, 5), Offset(5, 15), Offset(20, 15)]);
      final f = Feed(g)
        ..samples(7, 0, 0)
        ..samples(100, 0, 1);
      expect(g.turn, IndoorTurn.right);
      expect(g.nextWaypoint, const Offset(5, 15));
      f.samples(101, 1, 0);
      expect(g.arrived, true);
      expect(g.remainingMetres, closeTo(4.9, .00001));
      f.samples(30, -1, 0);
      expect(g.arrived, false);
      expect(g.walkedMetres, closeTo(23.1, .00001));
    },
  );
  test(
    'foreground cues fire once at the turn, with voice optional, until a new session',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('druva/indoorFeedback');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'setVoice' ? true : null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final feedback = IndoorFeedback(onNotice: fail);
      for (final sign in [1, -1]) {
        feedback.reset();
        final g = walk([
          const Offset(20, 5),
          const Offset(20, 15),
          Offset(20 + sign * 15.0, 15),
        ]);
        final f = Feed(g)..samples(7, 0, 0, sample: () => feedback.observe(g));
        if (sign < 0) expect(await feedback.setVoice(true), true);
        f.samples(100, 0, 1, sample: () => feedback.observe(g));
        f.samples(150, sign.toDouble(), 0, sample: () => feedback.observe(g));
        for (var i = 0; i < 25; i++) {
          feedback.observe(g);
        }
        await Future<void>.delayed(Duration.zero);
        final messages = calls
            .where((c) => c.method == 'cue')
            .map((c) => c.arguments as Map)
            .toList();
        expect(messages.map((m) => m['pulse']).whereType<String>(), [
          sign > 0 ? 'right' : 'left',
          'arrival',
        ]);
        expect(
          messages.where((m) => m['speech'] != null).length,
          sign > 0 ? 0 : 4,
        );
        calls.clear();
      }
      feedback.dispose();
    },
  );
}
