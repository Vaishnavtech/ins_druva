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

Color _speedColor(double v) =>
    Color.lerp(_slow, _fast, (v / _vMax).clamp(0.0, 1.0).toDouble())!;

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
  double? devHeading;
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
      if (!newSegment && (p - samples.last).distance < .35) continue;
      final delta = newSegment ? const Offset(0, 1) : p - samples.last;
      var n =
          Offset(-delta.dy, delta.dx) *
          (_ribbonHalf / math.max(delta.distance, .0001));
      if (!newSegment && !ribbon.last.start) n = ribbon.last.alignNormal(n);
      if (!newSegment && ribbon.last.start) {
        final prev = samples.last;
        ribbon.last = _RibbonPt(
          prev.dx + n.dx,
          prev.dy + n.dy,
          prev.dx - n.dx,
          prev.dy - n.dy,
          ribbon.last.speed,
          true,
        );
      }
      ribbon.add(
        _RibbonPt(
          p.dx + n.dx,
          p.dy + n.dy,
          p.dx - n.dx,
          p.dy - n.dy,
          f.speed,
          newSegment,
        ),
      );
      samples.add(p);
      sources.add(i);
      segment = f.segment;
    }
  }

  void seek(int index, double speed) {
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
    final d = Offset(px, py) - samples[lo - 1];
    if (d.distance < .015) return;
    final n = ribbon[lo - 1].alignNormal(
      Offset(-d.dy, d.dx) * (_ribbonHalf / d.distance),
    );
    head = _RibbonPt(px + n.dx, py + n.dy, px - n.dx, py - n.dy, speed, false);
  }
}

typedef _V3 = (double, double, double);

class _Cam {
  _Cam({
    required this.tx,
    required this.ty,
    required this.heading,
    required this.tilt,
    required this.ppm,
    required this.anchor,
  }) : _sh = math.sin(heading),
       _ch = math.cos(heading),
       _sp = math.sin(tilt),
       _cp = math.cos(tilt),
       dist = 560 / ppm;

  static const double focal = 560, near = 1.0;
  final double tx, ty, heading, tilt, ppm, dist;
  final Offset anchor;
  final double _sh, _ch, _sp, _cp;

  _V3 toCam(double wx, double wy, double wz) {
    final dx = wx - tx, dy = wy - ty;
    final a = dx * _ch - dy * _sh; // right
    final b = dx * _sh + dy * _ch; // forward
    return (a, b * _cp + wz * _sp, b * _sp - wz * _cp + dist);
  }

  Offset _scr(_V3 c) =>
      Offset(anchor.dx + focal * c.$1 / c.$3, anchor.dy - focal * c.$2 / c.$3);

  Offset? project(double wx, double wy, double wz) {
    final c = toCam(wx, wy, wz);
    return c.$3 < near ? null : _scr(c);
  }

  Offset groundAt(Offset screen) {
    final v = anchor.dy - screen.dy;
    final forward = v * dist / math.max(focal * _cp - v * _sp, focal * .08);
    final right = (screen.dx - anchor.dx) * (dist + forward * _sp) / focal;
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
    _startRing(canvas, cam);
    _ribbon(canvas, cam);
    _fromStart(canvas, cam);
    _fog(canvas, size, anchor);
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

    final topPos = <Offset>[], topCol = <Color>[], sidePos = <Offset>[];
    final leftRim = Path(), rightRim = Path();
    var prevOk = false;
    Offset? pLt, pRt, pLb, pRb;

    for (var i = 0; i < n; i++) {
      final p = at(i);
      final dx = p.lx - cam.tx, dy = p.ly - cam.ty;
      Offset? lt, rt, lb, rb;
      if (dx * dx + dy * dy <
          math.pow(2 * cam.anchor.distance / cam.ppm + 150, 2)) {
        // Cull in world units, expanding the visible radius for the overview.
        final widthScale = math.max(1.0, 1.5 / (cam.ppm * _ribbonHalf));
        final padX = (p.lx - p.rx) * (widthScale - 1) * .5;
        final padY = (p.ly - p.ry) * (widthScale - 1) * .5;
        lt = cam.project(p.lx + padX, p.ly + padY, _ribbonTop);
        rt = cam.project(p.rx - padX, p.ry - padY, _ribbonTop);
        lb = cam.project(p.lx + padX, p.ly + padY, 0);
        rb = cam.project(p.rx - padX, p.ry - padY, 0);
      }
      if (!p.start &&
          lt != null &&
          rt != null &&
          lb != null &&
          rb != null &&
          pLt != null &&
          pRt != null &&
          pLb != null &&
          pRb != null) {
        final age = (n - 1 - i).clamp(0, 160) / 160;
        final c0 = Color.lerp(
          _speedColor(at(i - 1).speed),
          _bgBottom,
          age * .22,
        )!;
        final c1 = Color.lerp(_speedColor(p.speed), _bgBottom, age * .22)!;
        topPos.addAll([pLt, pRt, lt, pRt, rt, lt]);
        topCol.addAll([c0, c0, c1, c0, c1, c1]);
        sidePos.addAll([
          pLt, lt, lb, pLt, lb, pLb, // left wall
          pRt, rt, rb, pRt, rb, pRb, // right wall
        ]);
        if (!prevOk) {
          leftRim.moveTo(pLt.dx, pLt.dy);
          rightRim.moveTo(pRt.dx, pRt.dy);
        }
        leftRim.lineTo(lt.dx, lt.dy);
        rightRim.lineTo(rt.dx, rt.dy);
        prevOk = true;
      } else {
        prevOk = false;
      }
      pLt = lt;
      pRt = rt;
      pLb = lb;
      pRb = rb;
    }

    if (sidePos.isNotEmpty) {
      final v = ui.Vertices(
        ui.VertexMode.triangles,
        sidePos,
        colors: List.filled(sidePos.length, _navy),
      );
      canvas.drawVertices(v, BlendMode.dst, Paint());
      v.dispose();
    }
    if (topPos.isNotEmpty) {
      final v = ui.Vertices(ui.VertexMode.triangles, topPos, colors: topCol);
      canvas.drawVertices(v, BlendMode.dst, Paint());
      v.dispose();
    }
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3
      ..strokeJoin = StrokeJoin.round
      ..color = const Color(0x77FFFFFF);
    canvas.drawPath(leftRim, rim);
    canvas.drawPath(rightRim, rim);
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
        path,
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
    required this.body,
    required this.review,
  });
  final List<_Fix> fixes;
  final int index, fitRequest;
  final ValueNotifier<double?> liveHeading;
  final bool live, chord, legend, body, review;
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
      if (turn.abs() > .025) {
        scene.camHeading += turn * k;
        rotating = true;
      }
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
        if (scene.ribbon.skip(n - 8).take(8).every((p) => !p.start) &&
            a.distance > .8 &&
            b.distance > .8 &&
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
      targetZoom = autoZoom;
    }
    center = Offset.lerp(center, targetCenter, k)!;
    scene.ppm +=
        (targetZoom - scene.ppm) * (reduced ? 1 : 1 - math.exp(-dt * 4));
    scene.panX = center.dx - marker.dx;
    scene.panY = center.dy - marker.dy;
    scene.showFromStart = widget.chord;
    scene.seek(i, f.speed);
    scene.notify();
    if (!rotating &&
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
          if (widget.legend)
            const Positioned(
              left: 12,
              bottom: 8,
              child: Chip(
                label: Text('Light blue · slower     Cobalt · faster'),
              ),
            ),
          if (widget.review)
            Positioned(
              right: 12,
              bottom: 8,
              child: Text(widget.body ? 'Body facing' : 'Phone pointing'),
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
