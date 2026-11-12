import 'dart:math' as math;
import 'dart:ui';

typedef _V3 = (double, double, double);

/// Perspective camera for maps in metres, with y up and clockwise bearings.
class MapCamera {
  MapCamera({
    required this.tx,
    required this.ty,
    required this.heading,
    required this.tilt,
    this.roll = 0,
    required this.ppm,
    required this.anchor,
  }) : _sh = math.sin(heading),
       _ch = math.cos(heading),
       _sp = math.sin(tilt),
       _cp = math.cos(tilt),
       dist = 560 / ppm;

  static const double focal = 560, near = 1.0;
  final double tx, ty, heading, tilt, roll, ppm, dist;
  late final cr = math.cos(roll), sr = math.sin(roll);
  final Offset anchor;
  final double _sh, _ch, _sp, _cp;

  _V3 toCam(double wx, double wy, double wz) {
    final dx = wx - tx, dy = wy - ty;
    final a = dx * _ch - dy * _sh; // right
    final b = dx * _sh + dy * _ch; // forward
    return (a, b * _cp + wz * _sp, b * _sp - wz * _cp + dist);
  }

  Offset _scr(_V3 c) => Offset(
    anchor.dx + focal * (cr * c.$1 + sr * c.$2) / c.$3,
    anchor.dy + focal * (sr * c.$1 - cr * c.$2) / c.$3,
  );

  Offset? project(double wx, double wy, double wz) {
    final c = toCam(wx, wy, wz);
    return c.$3 < near ? null : _scr(c);
  }

  Offset groundAt(Offset screen) {
    final delta = screen - anchor;
    final v = sr * delta.dx - cr * delta.dy;
    final forward = v * dist / math.max(focal * _cp - v * _sp, focal * .08);
    final right =
        (cr * delta.dx + sr * delta.dy) * (dist + forward * _sp) / focal;
    return Offset(
      tx + right * _ch + forward * _sh,
      ty - right * _sh + forward * _ch,
    );
  }

  _V3 _clip(_V3 bad, _V3 good) {
    final t = (near - bad.$3) / (good.$3 - bad.$3);
    return (
      bad.$1 + (good.$1 - bad.$1) * t,
      bad.$2 + (good.$2 - bad.$2) * t,
      near,
    );
  }

  (Offset, Offset)? line(
    double x1,
    double y1,
    double z1,
    double x2,
    double y2,
    double z2,
  ) {
    var p = toCam(x1, y1, z1), q = toCam(x2, y2, z2);
    if (p.$3 < near && q.$3 < near) return null;
    if (p.$3 < near) {
      p = _clip(p, q);
    } else if (q.$3 < near) {
      q = _clip(q, p);
    }
    return (_scr(p), _scr(q));
  }

  /// Clips a floor polygon to the near plane before projecting it.
  Path? polygon(List<Offset> points, [double z = 0]) {
    if (points.length < 3) return null;
    final path = Path();
    var count = 0;
    void add(_V3 v) {
      final p = _scr(v);
      if (count++ == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    var prev = toCam(points.last.dx, points.last.dy, z);
    for (final p in points) {
      final next = toCam(p.dx, p.dy, z);
      if ((prev.$3 >= near) != (next.$3 >= near)) {
        add(prev.$3 < near ? _clip(prev, next) : _clip(next, prev));
      }
      if (next.$3 >= near) add(next);
      prev = next;
    }
    if (count < 3) return null;
    return path..close();
  }
}
