part of 'walk_page.dart';

const _bgTop = Color(0xFF080D18);
const _bgBottom = Color(0xFF131E33);
const _slow = Color(0xFF8FD8FF); // slow  → light blue
const _fast = Color(0xFF1F3FFF); // fast  → deep cobalt
const _navy = Color(0xFF0A1A44); // ribbon side wall

const double _tilt3D = 45 * math.pi / 180; // camera tilt from straight-down
const double _vMax = 3.0; // m/s mapped to the darkest blue
const double _ribbonHalf = 0.7; // ribbon half-width in metres
const double _ribbonTop = 0.22; // ribbon thickness in metres
const double _anchorY3D = 0.60; // arrow sits just below screen middle

Color _speedColor(double speed, bool heat) {
  if (!heat) return Color.lerp(_slow, _fast, (speed / _vMax).clamp(0, 1))!;
  const indigo = Color(0xff5145ba),
      cyan = Color(0xff2ee6e0),
      amber = Color(0xffffad44);
  return speed < 1.4
      ? Color.lerp(indigo, cyan, (speed / 1.4).clamp(0, 1))!
      : Color.lerp(cyan, amber, ((speed - 1.4) / 1.6).clamp(0, 1))!;
}

double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
bool _reverses(Offset a, Offset b) =>
    _dot(a, b) < -.78 * a.distance * b.distance;

class _Knot {
  _Knot(this.point, this.index, this.speed);
  final Offset point;
  final int index;
  final double speed;
}

double _shortest(double a) {
  while (a > math.pi) {
    a -= 2 * math.pi;
  }
  while (a < -math.pi) {
    a += 2 * math.pi;
  }
  return a;
}

class _RibbonPt {
  const _RibbonPt(this.lx, this.ly, this.rx, this.ry, this.speed, this.start);
  final double lx, ly, rx, ry, speed;
  final bool start;

  // Keep corresponding edges on the same side when a walk doubles back.
  Offset alignNormal(Offset n) =>
      (lx - rx) * n.dx + (ly - ry) * n.dy < 0 ? -n : n;
}

class _TrailScene extends ChangeNotifier {
  final ribbon = <_RibbonPt>[];
  final sources = <int>[];
  final samples = <Offset>[];
  final knots = <_Knot>[];
  final stops = <(int, Offset)>[];
  int index = -1;
  double? slowSince;
  bool markedStop = false, heat = false, splitAfterStop = false;
  int tail = 0;
  double roll = 0, travelAlpha = 0;
  Offset travel = Offset.zero;
  int processed = 0, visible = 0, segment = -1;
  Rect bounds = Rect.zero;
  double px = 0,
      py = 0,
      camHeading = 0,
      tilt = _tilt3D,
      ppm = 14,
      panX = 0,
      panY = 0,
      overhead = 0;
  double? devHeading, bodyOverlay;
  double arrowOpacity = 0;
  bool showFromStart = false;
  _RibbonPt? head;
  void notify() => notifyListeners();

  void reset() {
    processed = 0;
    visible = 0;
    segment = -1;
    bounds = Rect.zero;
    ribbon.clear();
    knots.clear();
    stops.clear();
    slowSince = null;
    markedStop = false;
    tail = 0;
    sources.clear();
    samples.clear();
    head = null;
  }

  // Cache render geometry only. Metrics always use the original fixes.
  void ingest(List<_Fix> fixes) {
    while (processed < fixes.length) {
      final i = processed++;
      final f = fixes[i];
      final p = Offset(f.point.dx, -f.point.dy);
      bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
      final newSegment = segment != f.segment;
      if (newSegment) splitAfterStop = false;
      if (!newSegment && markedStop && f.speed >= .18) splitAfterStop = true;
      if (newSegment || f.speed >= .18) {
        slowSince = null;
        markedStop = false;
      }
      if (f.speed < .18) {
        slowSince ??= f.seconds;
        if (!markedStop && f.seconds - slowSince! >= 1.2) {
          stops.add((i, p));
          markedStop = true;
        }
      }
      if (newSegment) {
        knots.clear();
        segment = f.segment;
        _append(p, const Offset(0, 1), i, f.speed, true);
        knots.add(_Knot(p, i, f.speed));
        tail = ribbon.length;
        continue;
      }
      final last = knots.last;
      final step = p - last.point;
      if (step.distance < .35) continue;
      if (splitAfterStop) {
        _append(last.point, step, last.index, last.speed, true);
        knots.clear();
        knots.add(last);
        splitAfterStop = false;
      }
      final next = _Knot(p, i, f.speed);
      if (knots.length >= 2) {
        // Replace the provisional last span once its outgoing tangent is known.
        ribbon.length = tail;
        samples.length = tail;
        sources.length = tail;
        final b = knots[knots.length - 2], c = last;
        final a = knots.length > 2
            ? knots.first.point
            : b.point - (c.point - b.point);
        final bc = c.point - b.point;
        final cusp = _reverses(bc, step);
        final m0 = _tangent(b.point - a, bc, bc.distance);
        final m1 = cusp ? bc : _tangent(bc, step, bc.distance);
        for (var j = 1; j <= 4; j++) {
          final t = j / 4, u = 1 - t;
          // Cubic Hermite with centripetal knot spacing, bounded control arms.
          final pos =
              b.point * (u * u * (1 + 2 * t)) +
              c.point * (t * t * (3 - 2 * t)) +
              m0 * (t * u * u) -
              m1 * (t * t * u);
          _append(
            pos,
            pos - samples.last,
            b.index + ((c.index - b.index) * t).ceil(),
            b.speed + (c.speed - b.speed) * t,
            false,
          );
        }
        if (cusp) {
          _append(c.point, step, c.index, c.speed, true);
          knots.clear();
          knots.add(c);
        }
      }
      tail = ribbon.length;
      _append(p, step, i, f.speed, false);
      knots.add(next);
      if (knots.length > 3) knots.removeAt(0);
    }
  }

  Offset _tangent(Offset left, Offset right, double span) {
    final a = math.sqrt(left.distance), b = math.sqrt(right.distance);
    if (a * b < .0001) return Offset.zero;
    final tangent =
        (left * (b / a) + right * (a / b)) * (math.sqrt(span) / (a + b));
    return tangent.distance > span
        ? tangent * (span / tangent.distance)
        : tangent;
  }

  void _append(Offset p, Offset step, int index, double speed, bool start) {
    var n =
        Offset(-step.dy, step.dx) *
        (_ribbonHalf / math.max(.0001, step.distance));
    if (!start && ribbon.isNotEmpty) {
      final prev = samples.last;
      if (ribbon.last.start) {
        ribbon.last = _RibbonPt(
          prev.dx + n.dx,
          prev.dy + n.dy,
          prev.dx - n.dx,
          prev.dy - n.dy,
          ribbon.last.speed,
          true,
        );
      } else {
        n = ribbon.last.alignNormal(n);
      }
    }
    ribbon.add(
      _RibbonPt(
        p.dx + n.dx,
        p.dy + n.dy,
        p.dx - n.dx,
        p.dy - n.dy,
        speed,
        start,
      ),
    );
    sources.add(index);
    samples.add(p);
  }

  void seek(int index, double speed, Offset endpoint) {
    var lo = 0, hi = sources.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (sources[mid] <= index) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    visible = lo;
    head = null;
    if (lo == 0) return;
    final d = endpoint - samples[lo - 1];
    if (d.distance < .015) return;
    final n = ribbon[lo - 1].alignNormal(
      Offset(-d.dy, d.dx) * (_ribbonHalf / d.distance),
    );
    head = _RibbonPt(
      endpoint.dx + n.dx,
      endpoint.dy + n.dy,
      endpoint.dx - n.dx,
      endpoint.dy - n.dy,
      speed,
      false,
    );
  }
}

// Exact critically damped step; dt is wall time between rendered frames.
class _Spring {
  double velocity = 0;
  double step(
    double current,
    double target,
    double dt,
    double omega,
    bool snap,
  ) {
    if (snap) {
      velocity = 0;
      return target;
    }
    final error = current - target,
        impulse = velocity + omega * error,
        decay = math.exp(-omega * dt);
    velocity = (velocity - omega * impulse * dt) * decay;
    return target + (error + impulse * dt) * decay;
  }
}

typedef _V3 = (double, double, double);

class _Cam {
  _Cam({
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
}

// ───────────────────────── Painter ─────────────────────────
class _TrailPainter extends CustomPainter {
  _TrailPainter(this.scene) : super(repaint: scene);
  final _TrailScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final s = scene;
    final anchor = Offset(
      size.width / 2,
      size.height * ui.lerpDouble(_anchorY3D, 0.5, s.overhead)!,
    );
    final cam = _Cam(
      tx: s.px + s.panX,
      ty: s.py + s.panY,
      heading: s.camHeading,
      tilt: s.tilt,
      roll: s.roll,
      ppm: s.ppm,
      anchor: anchor,
    );

    // Ground base
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(Offset.zero, Offset(0, size.height), [
          _bgTop,
          _bgBottom,
        ]),
    );

    _grid(canvas, cam);
    _ribbon(canvas, cam);
    _startRing(canvas, cam);
    _fromStart(canvas, cam);
    _fog(canvas, size, anchor);
    _movement(canvas, cam);
    if (s.arrowOpacity > 0 && s.arrowOpacity < 1 && s.devHeading != null) {
      canvas.saveLayer(
        null,
        Paint()..color = Colors.white.withValues(alpha: s.arrowOpacity),
      );
      _arrow(canvas, cam);
      canvas.restore();
    } else {
      _arrow(canvas, cam);
    }
  }

  void _grid(Canvas c, _Cam cam) {
    final spacing = math
        .pow(2, (math.log(48 / cam.ppm) / math.ln2).round())
        .toDouble();
    final radius = spacing * 40;
    final minor = Paint()
      ..color = const Color(0x1CFFFFFF)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    final major = Paint()
      ..color = const Color(0x33FFFFFF)
      ..strokeWidth = 1.2
      ..style = PaintingStyle.stroke;
    final x0 = ((cam.tx - radius) / spacing).floor();
    final x1 = ((cam.tx + radius) / spacing).ceil();
    final y0 = ((cam.ty - radius) / spacing).floor();
    final y1 = ((cam.ty + radius) / spacing).ceil();
    for (var i = x0; i <= x1; i++) {
      final wx = i * spacing;
      final l = cam.line(wx, cam.ty - radius, 0, wx, cam.ty + radius, 0);
      if (l != null) c.drawLine(l.$1, l.$2, i % 5 == 0 ? major : minor);
    }
    for (var j = y0; j <= y1; j++) {
      final wy = j * spacing;
      final l = cam.line(cam.tx - radius, wy, 0, cam.tx + radius, wy, 0);
      if (l != null) c.drawLine(l.$1, l.$2, j % 5 == 0 ? major : minor);
    }
  }

  void _startRing(Canvas c, _Cam cam) {
    final path = Path();
    final labelAt = cam.project(0, 0, 0);
    if (labelAt != null) {
      final text = TextPainter(
        text: const TextSpan(
          text: 'Start',
          style: TextStyle(
            color: Colors.white,
            fontSize: 12,
            shadows: [Shadow(blurRadius: 4, color: Colors.black)],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      text.paint(c, labelAt + const Offset(11, 4));
      text.dispose();
    }
    for (var i = 0; i <= 40; i++) {
      final a = i / 40 * 2 * math.pi;
      final o = cam.project(math.cos(a) * 1.6, math.sin(a) * 1.6, 0.02);
      if (o == null) return;
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    c.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..color = _slow.withAlpha(70)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    c.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..color = _slow,
    );
  }

  void _movement(Canvas c, _Cam cam) {
    final body = scene.bodyOverlay;
    if (body != null &&
        scene.devHeading != null &&
        _shortest(body - scene.devHeading!).abs() > .22) {
      final radius = 24 / cam.ppm;
      final q = cam.project(
        scene.px + radius * math.sin(body),
        scene.py + radius * math.cos(body),
        _ribbonTop + .05,
      );
      if (q != null) {
        c.drawCircle(
          q,
          3,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = const Color(0xffc4b5fd),
        );
      }
    }
    final v = scene.travel;
    if (scene.travelAlpha < .02 || v.distance < .001) return;
    final d = v / v.distance, side = Offset(-d.dy, d.dx);
    final tip = Offset(scene.px, scene.py) + d * (38 / cam.ppm),
        base = tip - d * (9 / cam.ppm);
    final shape = <Offset>[];
    for (final p in [
      base + side * (6 / cam.ppm),
      tip,
      base - side * (6 / cam.ppm),
    ]) {
      final q = cam.project(p.dx, p.dy, _ribbonTop + .08);
      if (q == null) return;
      shape.add(q);
    }
    c.drawPath(
      Path()..addPolygon(shape, false),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 2.5
        ..color = Color.fromRGBO(150, 251, 255, scene.travelAlpha),
    );
  }

  void _fromStart(Canvas c, _Cam cam) {
    if (!scene.showFromStart) return;
    final dx = -scene.px, dy = -scene.py;
    final len = math.sqrt(dx * dx + dy * dy);
    if (len < 2) return;
    final n = math.min(300, (len / 0.8).floor());
    final p = Paint()..color = const Color(0xDDFFFFFF);
    for (var i = 1; i < n; i++) {
      final t = i / n;
      final o = cam.project(scene.px + dx * t, scene.py + dy * t, 0.05);
      if (o != null) c.drawCircle(o, 1.8, p);
    }
  }

  void _ribbon(Canvas canvas, _Cam cam) {
    final r = scene.ribbon;
    final head = scene.head;
    final count = scene.visible;
    final n = count + (head == null ? 0 : 1);
    if (n < 2) return;
    _RibbonPt at(int i) => i < count ? r[i] : head!;

    final vertices = <Offset>[], colors = <Color>[], shadows = <Offset>[];
    final highlight = Path();
    var recent = 0.0, firstRecent = n - 1;
    for (var i = n - 1; i > 0 && recent < 1; i--) {
      if (at(i).start) break;
      recent +=
          (Offset(at(i).lx + at(i).rx, at(i).ly + at(i).ry) -
                  Offset(
                    at(i - 1).lx + at(i - 1).rx,
                    at(i - 1).ly + at(i - 1).ry,
                  ))
              .distance *
          .5;
      firstRecent = i - 1;
    }
    final radius = 2 * cam.anchor.distance / cam.ppm + 150;
    Offset? pl, pr, bl, br;
    Color previousTint = _slow;
    double lastX = 0, lastY = 0;
    final caps = <(Offset, double, Color, int)>[];
    for (var i = 0; i < n; i++) {
      final p = at(i);
      if ((p.lx - cam.tx).abs() > radius || (p.ly - cam.ty).abs() > radius) {
        pl = pr = bl = br = null;
        continue;
      }
      final width = math.max(1.0, 1.5 / (cam.ppm * _ribbonHalf));
      final x = (p.lx + p.rx) * .5, y = (p.ly + p.ry) * .5;
      // At overview scale many spline samples land inside the same pixel.
      if (pl != null &&
          !p.start &&
          i + 1 < firstRecent &&
          !at(i + 1).start &&
          (x - lastX).abs() * cam.ppm < 1 &&
          (y - lastY).abs() * cam.ppm < 1) {
        continue;
      }
      lastX = x;
      lastY = y;
      final nx = (p.lx - x) * width, ny = (p.ly - y) * width;
      final l = cam.project(x + nx, y + ny, _ribbonTop),
          r = cam.project(x - nx, y - ny, _ribbonTop);
      final a = cam.project(x + nx, y + ny, 0),
          b = cam.project(x - nx, y - ny, 0);
      final tint = Color.lerp(
        _speedColor(p.speed, scene.heat),
        _bgBottom,
        ((n - i) / 450).clamp(0, .2),
      )!;
      if (p.start && l != null && r != null) {
        caps.add(((l + r) * .5, (l - r).distance * .5, tint, vertices.length));
      }
      if (!p.start &&
          pl != null &&
          pr != null &&
          bl != null &&
          br != null &&
          l != null &&
          r != null &&
          a != null &&
          b != null) {
        shadows.addAll([bl, br, a, br, b, a]);
        // Walls, surface and rim of each new pass cover the earlier pass together.
        vertices.addAll([
          pl,
          l,
          a,
          pl,
          a,
          bl,
          pr,
          r,
          b,
          pr,
          b,
          br,
          pl,
          pr,
          l,
          pr,
          r,
          l,
        ]);
        colors.addAll([
          ...List.filled(12, _navy),
          previousTint,
          previousTint,
          tint,
          previousTint,
          tint,
          tint,
        ]);
        final le = Offset.lerp(l, r, .065)!, pe = Offset.lerp(pl, pr, .065)!;
        vertices.addAll([pl, pe, l, pe, le, l]);
        colors.addAll(List.filled(6, Color.lerp(tint, Colors.white, .3)!));
        if (i > firstRecent) {
          final m = (pl + pr) * .5, end = (l + r) * .5;
          highlight.moveTo(m.dx, m.dy);
          highlight.lineTo(end.dx, end.dy);
        }
      }
      pl = l;
      pr = r;
      bl = a;
      br = b;
      previousTint = tint;
    }
    if (shadows.isNotEmpty && scene.overhead < .98) {
      canvas.save();
      canvas.translate(2, 3);
      final mesh = ui.Vertices(ui.VertexMode.triangles, shadows);
      canvas.drawVertices(
        mesh,
        BlendMode.srcOver,
        Paint()
          ..color = Colors.black38
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      mesh.dispose();
      canvas.restore();
    }
    var from = 0;
    void drawTo(int end) {
      if (end <= from) return;
      final mesh = ui.Vertices(
        ui.VertexMode.triangles,
        vertices.sublist(from, end),
        colors: colors.sublist(from, end),
      );
      canvas.drawVertices(mesh, BlendMode.dst, Paint());
      mesh.dispose();
      from = end;
    }

    for (final cap in caps) {
      drawTo(cap.$4);
      canvas.drawOval(
        Rect.fromCenter(
          center: cap.$1,
          width: cap.$2 * 2,
          height: cap.$2 * 2 * math.cos(cam.tilt),
        ),
        Paint()..color = cap.$3,
      );
    }
    drawTo(vertices.length);
    canvas.drawPath(
      highlight,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..color = const Color(0xffb8faff),
    );
    if (scene.heat) {
      for (final stop in scene.stops) {
        if (stop.$1 > scene.index) break;
        final q = cam.project(stop.$2.dx, stop.$2.dy, _ribbonTop + .02);
        if (q != null) {
          canvas.drawCircle(q, 3.5, Paint()..color = _speedColor(0, true));
        }
      }
    }
  }

  void _fog(Canvas c, Size size, Offset anchor) {
    final k = 1 - scene.overhead;
    if (k < 0.01) return;
    final h = anchor.dy;
    c.drawRect(
      Rect.fromLTWH(0, 0, size.width, h),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(0, h),
          [
            _bgTop.withAlpha((255 * k).round()),
            _bgTop.withAlpha((140 * k).round()),
            _bgTop.withAlpha(0),
          ],
          const [0, 0.45, 1],
        ),
    );
  }

  void _arrow(Canvas canvas, _Cam cam) {
    final d = scene.devHeading;
    if (d == null) {
      final dot = cam.project(scene.px, scene.py, _ribbonTop);
      if (dot != null) canvas.drawCircle(dot, 5, Paint()..color = _slow);
      return;
    }
    final sd = math.sin(d), cd = math.cos(d);
    final s = 19 / cam.ppm, h = .4 * s;
    Offset? p(double u, double v, double z) {
      final uu = u * s, vv = v * s;
      return cam.project(
        scene.px + uu * cd + vv * sd,
        scene.py - uu * sd + vv * cd,
        z,
      );
    }

    // Shadow: stays on the ribbon surface, blurred, directly beneath
    final sh = [
      p(0, 1.2, _ribbonTop),
      p(-0.9, -0.8, _ribbonTop),
      p(0, -0.4, _ribbonTop),
      p(0.9, -0.8, _ribbonTop),
    ].whereType<Offset>().toList();
    if (sh.length == 4) {
      final path = Path()..addPolygon(sh, true);
      canvas.drawPath(
        path.shift(const Offset(2, 3)),
        Paint()
          ..color = const Color(0x88000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
    }

    final t = p(0, 1.15, h + 0.3);
    final l = p(-0.85, -0.75, h);
    final rr = p(0.85, -0.75, h);
    final nn = p(0, -0.35, h + 0.18);
    final tl = p(-0.255, 0.58, h + 0.21);
    final tn = p(0, 0.715, h + 0.264);
    final tr = p(0.255, 0.58, h + 0.21);
    if ([t, l, rr, nn, tl, tn, tr].any((e) => e == null)) return;

    Path poly(List<Offset?> pts) =>
        Path()..addPolygon(pts.cast<Offset>(), true);

    canvas.drawPath(poly([t, l, nn]), Paint()..color = const Color(0xFF3B82F6));
    canvas.drawPath(
      poly([t, nn, rr]),
      Paint()..color = const Color(0xFF1D4ED8),
    );
    canvas.drawPath(
      poly([t, tl, tn, tr]),
      Paint()..color = const Color(0xFFBFE6FF),
    );
    final edge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0x99BFDBFE);
    canvas.drawPath(poly([t, l, nn, rr]), edge);
    canvas.drawLine(t!, nn!, edge);
  }

  @override
  bool shouldRepaint(_TrailPainter old) => old.scene != scene;
}

class _TrailView extends StatefulWidget {
  const _TrailView({
    super.key,
    required this.fixes,
    required this.index,
    required this.liveHeading,
    required this.live,
    required this.chord,
    required this.fitRequest,
    required this.legend,
    required this.heatmap,
    required this.body,
    required this.review,
  });
  final List<_Fix> fixes;
  final int index, fitRequest;
  final ValueNotifier<double?> liveHeading;
  final bool live, chord, legend, heatmap, body, review;
  @override
  State<_TrailView> createState() => _TrailViewState();
}

class _TrailViewState extends State<_TrailView>
    with SingleTickerProviderStateMixin {
  final scene = _TrailScene();
  late final Ticker ticker = createTicker(_frame);
  var overhead = false, explore = false, fit = false, reduced = false;
  double mode = 0, zoom = 14, hold = 0, autoZoom = 14;
  Offset center = Offset.zero, grabbed = Offset.zero;
  final cx = _Spring(), cy = _Spring(), yaw = _Spring(), altitude = _Spring();
  double gestureZoom = 14;
  int lastBendSample = -1;
  Duration? last;
  Size viewport = Size.zero;

  @override
  void initState() {
    super.initState();
    overhead = widget.review;
    fit = widget.review;
    widget.liveHeading.addListener(_wake);
    _wake();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    reduced = MediaQuery.disableAnimationsOf(context);
  }

  @override
  void didUpdateWidget(_TrailView old) {
    super.didUpdateWidget(old);
    if (widget.fixes.length < scene.processed) scene.reset();
    if (widget.fitRequest != old.fitRequest || widget.review && !old.review) {
      overhead = true;
      fit = true;
      explore = false;
    }
    _wake();
  }

  void _wake() {
    if (!ticker.isActive) {
      last = null;
      ticker.start();
    }
  }

  _Cam get camera => _Cam(
    tx: center.dx,
    ty: center.dy,
    heading: scene.camHeading,
    tilt: scene.tilt,
    roll: scene.roll,
    ppm: scene.ppm,
    anchor: Offset(
      viewport.width / 2,
      viewport.height * (.6 - .1 * scene.overhead),
    ),
  );
  void _frame(Duration now) {
    final dt = last == null
        ? 0.016
        : ((now - last!).inMicroseconds / 1e6).clamp(.001, .08);
    last = now;
    scene.ingest(widget.fixes);
    final i = widget.live
        ? widget.fixes.length - 1
        : math.min(widget.index, widget.fixes.length - 1);
    final f = i >= 0 ? widget.fixes[i] : _origin;
    final point = Offset(f.point.dx, -f.point.dy);
    scene.heat = widget.heatmap;
    scene.bodyOverlay = widget.body ? null : f.heading;
    scene.index = i;
    int earlier = i;
    while (earlier > 0 &&
        widget.fixes[earlier - 1].segment == f.segment &&
        f.seconds - widget.fixes[earlier].seconds < .4) {
      earlier--;
    }
    final delta = i < 0 ? Offset.zero : f.point - widget.fixes[earlier].point;
    final elapsed = i < 0 ? 0.0 : f.seconds - widget.fixes[earlier].seconds;
    final moving =
        elapsed >= .22 && delta.distance / elapsed >= .23 && f.speed >= .18;
    if (moving) scene.travel = Offset(delta.dx, -delta.dy);
    final alpha = moving ? 1.0 : 0.0;
    scene.travelAlpha +=
        (alpha - scene.travelAlpha) * (reduced ? 1 : 1 - math.exp(-dt * 10));
    final heading = widget.live
        ? widget.liveHeading.value
        : (widget.body ? f.heading : f.phone);
    final k = reduced ? 1.0 : 1 - math.exp(-dt * 11);
    final oldPoint = Offset(scene.px, scene.py);
    final marker = (!widget.live || oldPoint == point)
        ? point
        : Offset.lerp(oldPoint, point, k)!;
    scene.px = marker.dx;
    scene.py = marker.dy;
    final oldMode = mode;
    mode = reduced
        ? (overhead ? 1 : 0)
        : (mode + (overhead ? 1 : -1) * dt / .75).clamp(0.0, 1.0);
    scene.overhead = Curves.easeInOutCubic.transform(mode);
    scene.tilt = _tilt3D * (1 - scene.overhead);
    scene.arrowOpacity = heading == null
        ? 0
        : reduced
        ? 1
        : math.min(1, scene.arrowOpacity + dt * 4);
    if (heading == null) {
      scene.devHeading = null;
    } else {
      final a = scene.devHeading ?? heading;
      scene.devHeading = a + _shortest(heading - a) * k;
    }
    var rotating = false;
    if (!overhead && !explore && heading != null) {
      final turn = _shortest(heading - scene.camHeading);
      if (turn.abs() > .02 || yaw.velocity.abs() > .008) {
        scene.camHeading = yaw.step(
          scene.camHeading,
          scene.camHeading + turn,
          dt,
          12,
          reduced,
        );
        rotating = true;
      }
    } else {
      yaw.velocity = 0;
    }
    final bank = !reduced && !overhead && !explore && moving
        ? (yaw.velocity * .025).clamp(-.047, .047)
        : 0.0;
    scene.roll += (bank - scene.roll) * (reduced ? 1 : 1 - math.exp(-dt * 7));
    scene.tilt += scene.roll.abs() * .6;
    if (scene.overhead == 1 || reduced) {
      scene.roll = 0;
    }
    var targetCenter = center;
    var targetZoom = zoom;
    if (fit || explore || overhead) hold = 0;
    if (fit) {
      final bounds = scene.bounds;
      targetCenter = bounds.center;
      final cs = math.cos(scene.camHeading).abs(),
          sn = math.sin(scene.camHeading).abs();
      targetZoom = math
          .min(
            (viewport.width - 50) /
                (1 + bounds.width * cs + bounds.height * sn),
            (viewport.height - 75) /
                (1 + bounds.width * sn + bounds.height * cs),
          )
          .clamp(.005, 16.0);
    } else if (!explore) {
      targetCenter = marker;
      // Only a bend in the measured route can trigger a wider walking view.
      final n = scene.visible;
      if (!overhead && n >= 9 && n != lastBendSample) {
        lastBendSample = n;
        final a = scene.samples[n - 1] - scene.samples[n - 5],
            b = scene.samples[n - 5] - scene.samples[n - 9];
        if (List.generate(
              8,
              (j) => n - 1 - j,
            ).every((j) => !scene.ribbon[j].start) &&
            a.distance > .2 &&
            b.distance > .2 &&
            (a.dx * b.dx + a.dy * b.dy) / (a.distance * b.distance) < .75) {
          // Fit the two legs against the unobstructed map, excluding the HUD.
          final anchor = Offset(viewport.width * .5, viewport.height * .6);
          final probe = _Cam(
            tx: marker.dx,
            ty: marker.dy,
            heading: scene.camHeading,
            tilt: _tilt3D,
            ppm: 14,
            anchor: anchor,
          );
          var fraction = 1.0;
          for (var j = n - 1; j >= math.max(0, n - 65); j--) {
            final sample = scene.samples[j];
            final projected = probe.project(sample.dx, sample.dy, 0);
            if (projected == null) {
              fraction = .5;
              break;
            }
            final offset = projected - anchor;
            fraction = math.min(
              fraction,
              (viewport.width * .43) / math.max(1, offset.dx.abs()),
            );
            final vertical = offset.dy > 0
                ? viewport.height - anchor.dy - 24
                : anchor.dy - 56;
            fraction = math.min(
              fraction,
              vertical / math.max(1, offset.dy.abs()),
            );
            if (scene.ribbon[j].start) break;
          }
          final needed = (14 * fraction).clamp(7.0, 14.0);
          if (needed < 13.5) {
            autoZoom = needed;
            hold = 2;
          }
        }
      }
      hold = math.max(0, hold - dt);
      if (hold <= 0) autoZoom = 14;
      final speedZoom = (15 - f.speed.clamp(0, 3) * 1.25).clamp(10.0, 14.0);
      targetZoom = overhead ? zoom : math.min(autoZoom, speedZoom);
    }
    center = Offset(
      cx.step(center.dx, targetCenter.dx, dt, 12, reduced || explore),
      cy.step(center.dy, targetCenter.dy, dt, 12, reduced || explore),
    );
    scene.ppm = altitude.step(scene.ppm, targetZoom, dt, 5, reduced || explore);
    scene.panX = center.dx - marker.dx;
    scene.panY = center.dy - marker.dy;
    scene.showFromStart = widget.chord;
    scene.seek(i, f.speed, point);
    scene.notify();
    if (!rotating &&
        (scene.roll - bank).abs() < .001 &&
        (scene.travelAlpha - alpha).abs() < .01 &&
        oldMode == mode &&
        (heading == null || scene.arrowOpacity >= 1) &&
        (point - marker).distance < .008 &&
        (targetCenter - center).distance < .01 &&
        (targetZoom - scene.ppm).abs() < .015 &&
        (heading == null ||
            _shortest(heading - scene.devHeading!).abs() < .005) &&
        hold <= 0) {
      ticker.stop();
    }
  }

  void _mode(bool top) {
    HapticFeedback.selectionClick();
    setState(() {
      overhead = top;
      explore = false;
      fit = false;
    });
    _wake();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (viewport != box.biggest) {
        viewport = box.biggest;
        _wake();
      }
      return Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: (d) {
              grabbed = camera.groundAt(d.localFocalPoint);
              gestureZoom = scene.ppm;
            },
            onScaleUpdate: (d) {
              setState(() {
                explore = true;
                fit = false;
              });
              zoom = (gestureZoom * d.scale).clamp(.005, 80.0);
              scene.ppm = zoom;
              center += grabbed - camera.groundAt(d.localFocalPoint);
              _wake();
            },
            child: RepaintBoundary(
              child: CustomPaint(painter: _TrailPainter(scene)),
            ),
          ),
          Positioned(
            top: 8,
            left: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: _bgTop.withAlpha(225),
                borderRadius: BorderRadius.circular(20),
              ),
              child: ToggleButtons(
                isSelected: [!overhead, overhead],
                onPressed: (i) => _mode(i == 1),
                borderRadius: BorderRadius.circular(20),
                constraints: const BoxConstraints(minHeight: 36, minWidth: 84),
                selectedColor: _slow,
                fillColor: const Color(0xff203c55),
                children: const [Text('3D Trail'), Text('Overhead')],
              ),
            ),
          ),
          if (explore || fit)
            Positioned(
              right: 10,
              top: 8,
              child: IconButton.filledTonal(
                tooltip: 'Recenter',
                onPressed: () => _mode(false),
                icon: const Icon(Icons.my_location),
              ),
            ),
          if (widget.live || widget.review || widget.fixes.isNotEmpty)
            Positioned(
              left: 12,
              right: 12,
              bottom: 8,
              child: IgnorePointer(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.legend)
                      Chip(
                        label: Text(
                          widget.heatmap
                              ? 'Indigo 0   ·   Cyan 5   ·   Amber 11 km/h'
                              : 'Light blue · slower     Cobalt · faster',
                        ),
                      ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: _bgTop.withAlpha(220),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: DefaultTextStyle(
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.white,
                          ),
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 2,
                            children: [
                              Text(
                                widget.body
                                    ? 'Arrow · body facing'
                                    : 'Arrow · phone pointing',
                              ),
                              const Text(
                                'Chevron · travel direction',
                                style: TextStyle(color: Color(0xff91fff4)),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
  @override
  void dispose() {
    widget.liveHeading.removeListener(_wake);
    ticker.dispose();
    scene.dispose();
    super.dispose();
  }
}
