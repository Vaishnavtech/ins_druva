import 'dart:math' as math;
import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'indoor_map.dart';
import 'map_camera.dart';

const _ink = Color(0xff101e27);
const _aqua = Color(0xff85efda);
const _amber = Color(0xffffce91);
double _angle(double a) => math.atan2(math.sin(a), math.cos(a));
double _mix(double a, double b, double t) => lerpDouble(a, b, t)!;

/// Floor geometry stays in x-right/y-up metres. Bearings are clockwise from map-up.
class IndoorScene extends StatefulWidget {
  const IndoorScene({
    super.key,
    required this.map,
    this.route = const [],
    this.start,
    this.destination,
    this.candidate,
    this.position,
    this.phoneBearing,
    this.navigationBearing,
    this.uncertaintyMetres = 0,
    this.constrainUncertainty = false,
    this.correctionVersion = 0,
    this.courseBearing,
    this.progressMetres = 0,
    this.navigating = false,
    this.arrived = false,
    this.finished = false,
    this.following = true,
    this.cameraRequest = 0,
    this.onExplore,
    this.onSelect,
    this.nextWaypoint,
    this.cueKey,
    this.padding = EdgeInsets.zero,
  });
  final IndoorMap map;
  final List<Offset> route;
  final IndoorFeature? start, destination, candidate;
  final Offset? position, nextWaypoint;
  final double? phoneBearing, courseBearing;
  final double? navigationBearing;
  final double uncertaintyMetres;
  final bool constrainUncertainty;
  final int correctionVersion;
  final double progressMetres;
  final bool navigating, arrived, finished, following;
  final int cameraRequest;
  final VoidCallback? onExplore;
  final ValueChanged<IndoorFeature>? onSelect;
  final Object? cueKey;
  final EdgeInsets padding;
  @override
  State<IndoorScene> createState() => _IndoorSceneState();
}

class _Pose {
  const _Pose(this.center, this.heading, this.tilt, this.ppm, this.anchor);
  final Offset center, anchor;
  final double heading, tilt, ppm;
  MapCamera get camera => MapCamera(
    tx: center.dx,
    ty: center.dy,
    heading: heading,
    tilt: tilt,
    ppm: ppm,
    anchor: anchor,
  );
  _Pose lerp(_Pose b, double t) => _Pose(
    Offset.lerp(center, b.center, t)!,
    heading + _angle(b.heading - heading) * t,
    _mix(tilt, b.tilt, t),
    math.exp(_mix(math.log(ppm), math.log(b.ppm), t)),
    Offset.lerp(anchor, b.anchor, t)!,
  );
}

class _IndoorSceneState extends State<IndoorScene>
    with TickerProviderStateMixin {
  late final _entry = _anim(400);
  late final _flight = _anim(600);
  late final _motion = _anim(190);
  late final _pin = _anim(180);
  late final _stroke = _anim(600);
  late final _cue = _anim(700);
  late final _arrival = _anim(650);
  late final _finish = _anim(520);
  late final Listenable _frames = Listenable.merge([
    _entry,
    _flight,
    _motion,
    _pin,
    _stroke,
    _cue,
    _arrival,
    _finish,
  ]);
  Size _size = Size.zero;
  _Pose? _manual, _departure, _gesture;
  Offset? _touchFloor, _pointFrom, _pointTo;
  double _headingFrom = 0, _headingTo = 0;
  bool _quiet = false;
  AnimationController _anim(int ms) => AnimationController(
    vsync: this,
    duration: Duration(milliseconds: ms),
    value: 1,
  );
  void _run(AnimationController c) {
    if (_quiet) {
      c.value = 1;
    } else {
      c.forward(from: 0);
    }
  }

  @override
  void initState() {
    super.initState();
    _pointFrom = _pointTo = widget.position;
    _headingFrom = _headingTo =
        widget.navigationBearing ??
        widget.phoneBearing ??
        widget.courseBearing ??
        0;
  }

  bool _started = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _quiet = MediaQuery.disableAnimationsOf(context);
    if (!_started) {
      _started = true;
      _run(_entry);
    }
    if (_quiet) {
      for (final c in [
        _entry,
        _flight,
        _motion,
        _pin,
        _stroke,
        _cue,
        _arrival,
        _finish,
      ]) {
        c.value = 1;
      }
    }
  }

  Offset? get _point => Offset.lerp(
    _pointFrom,
    _pointTo,
    Curves.easeOut.transform(_motion.value),
  );
  double get _bearing =>
      _headingFrom +
      _angle(_headingTo - _headingFrom) *
          Curves.easeOut.transform(_motion.value);
  Rect _safe(Size s, IndoorScene config) {
    final p = config.padding;
    final l = p.left.clamp(0.0, s.width * .3),
        r = p.right.clamp(0.0, s.width * .3);
    final top = p.top.clamp(0.0, s.height * .36),
        bottom = p.bottom.clamp(0.0, s.height * .46);
    return Rect.fromLTRB(l, top, s.width - r, s.height - bottom);
  }

  _Pose _target(Size s, IndoorScene w) {
    final safe = _safe(s, w), b = w.map.bounds;
    final follow = w.navigating && !w.finished && w.following;
    final a = w.following ? _bearing : 0.0;
    final sh = math.sin(a).abs(), ch = math.cos(a).abs();
    final width = math.max(1.0, b.width * ch + b.height * sh),
        height = math.max(1.0, b.width * sh + b.height * ch);
    final fit = math.max(
      .00001,
      math.min(
        math.max(1.0, safe.width - 40) / width,
        math.max(1.0, safe.height - 42) / height,
      ),
    );
    final ppm = follow
        ? math
              .max(fit, math.min(safe.width / 13, safe.height / 11))
              .clamp(.01, 110.0)
        : fit;
    final center = follow ? (_point ?? w.start?.arrival ?? b.center) : b.center;
    final anchor = Offset(
      safe.center.dx,
      safe.top + safe.height * (follow ? .70 : .50),
    );
    return _Pose(center, a, follow ? 55 * math.pi / 180 : 0, ppm, anchor);
  }

  _Pose _pose(Size s, IndoorScene w) {
    final manual = _manual;
    if (manual != null) return manual;
    final target = _target(s, w);
    if (_flight.isAnimating && _departure != null) {
      return _departure!.lerp(
        target,
        Curves.easeInOutCubic.transform(_flight.value),
      );
    }
    if (_entry.value < 1 && !w.navigating) {
      return _Pose(
        target.center,
        target.heading * _entry.value,
        0,
        target.ppm * (.92 + .08 * Curves.easeOut.transform(_entry.value)),
        target.anchor,
      );
    }
    return target;
  }

  @override
  void didUpdateWidget(IndoorScene old) {
    super.didUpdateWidget(old);
    final reset = old.map != widget.map;
    final flight =
        reset ||
        old.navigating != widget.navigating ||
        old.finished != widget.finished ||
        old.cameraRequest != widget.cameraRequest ||
        (old.following != widget.following &&
            (widget.following || _manual == null));
    if (flight && !_size.isEmpty) {
      _departure = _pose(_size, old);
      _manual = null;
      _gesture = null;
      _run(_flight);
    }
    if (reset) {
      _run(_entry);
    }
    final next =
        widget.navigationBearing ??
        widget.courseBearing ??
        widget.phoneBearing ??
        _headingTo;
    if (widget.position != _pointTo || _angle(next - _headingTo).abs() > .008) {
      _pointFrom = _point ?? widget.position;
      _pointTo = widget.position ?? _pointFrom;
      _headingFrom = _bearing;
      _headingTo = next;
      _run(_motion);
      if (widget.correctionVersion != old.correctionVersion ||
          (_pointFrom != null &&
              _pointTo != null &&
              !widget.map.canWalkStraight(_pointFrom!, _pointTo!))) {
        // A correction is not measured travel. Do not animate it through a wall.
        _pointFrom = _pointTo;
      }
    }
    if (old.candidate != widget.candidate && widget.candidate != null)
      _run(_pin);
    if (!identical(old.route, widget.route) && widget.route.length > 1)
      _run(_stroke);
    if (widget.navigating && (old.cueKey != widget.cueKey || !old.navigating))
      _run(_cue);
    if (widget.arrived && !old.arrived) _run(_arrival);
    if (widget.finished && !old.finished) _run(_finish);
  }

  @override
  void dispose() {
    for (final c in [
      _entry,
      _flight,
      _motion,
      _pin,
      _stroke,
      _cue,
      _arrival,
      _finish,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _begin(ScaleStartDetails e) {
    _gesture = _pose(_size, widget);
    _touchFloor = _gesture!.camera.groundAt(e.localFocalPoint);
  }

  void _pan(ScaleUpdateDetails e) {
    final g = _gesture, ground = _touchFloor;
    if (g == null || ground == null) return;
    final z = (g.ppm * e.scale)
        .clamp(.00001, math.max(g.ppm, 200.0))
        .toDouble();
    final probe = _Pose(g.center, g.heading, g.tilt, z, g.anchor);
    final center = g.center + ground - probe.camera.groundAt(e.localFocalPoint);
    if (_manual == null &&
        (center - g.center).distance * g.ppm < 1 &&
        (e.scale - 1).abs() < .005)
      return;
    final first = _manual == null;
    setState(() => _manual = _Pose(center, g.heading, g.tilt, z, g.anchor));
    if (first) widget.onExplore?.call();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _size = box.biggest;
      return AnimatedBuilder(
        animation: _frames,
        builder: (context, _) {
          final pose = _pose(_size, widget), camera = pose.camera;
          final painter = _FloorPainter(
            widget,
            camera,
            _safe(_size, widget),
            _point,
            _bearing,
            _stroke.value,
            _pin.value,
            _cue.value,
            _arrival.value,
            _finish.value,
            MediaQuery.textScalerOf(context),
            _quiet,
          );
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _begin,
            onScaleUpdate: _pan,
            onScaleEnd: (_) {
              _gesture = null;
            },
            onTapUp: widget.onSelect == null
                ? null
                : (e) {
                    final hit = painter.pick(e.localPosition);
                    if (hit != null) widget.onSelect!(hit);
                  },
            child: Opacity(
              opacity: _entry.value,
              child: CustomPaint(painter: painter, size: Size.infinite),
            ),
          );
        },
      );
    },
  );
}

class _FloorPainter extends CustomPainter {
  _FloorPainter(
    this.w,
    this.cam,
    this.safe,
    this.point,
    this.bearing,
    this.reveal,
    this.pop,
    this.cue,
    this.ripple,
    this.done,
    this.textScaler,
    this.quiet,
  );
  final IndoorScene w;
  final MapCamera cam;
  final Rect safe;
  final Offset? point;
  final double bearing, reveal, pop, cue, ripple, done;
  final TextScaler textScaler;
  final bool quiet;
  final Paint pen = Paint()
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  Offset? _project(Offset p, [double z = 0]) => cam.project(p.dx, p.dy, z);
  Offset _pinAt(IndoorFeature f) =>
      w.navigating || w.finished ? f.arrival : f.points.first;
  IndoorFeature? pick(Offset at) {
    var best = double.infinity;
    IndoorFeature? closest;
    for (final f in w.map.spots) {
      final q = _project(_pinAt(f));
      if (q == null) continue;
      final delta = q - at;
      if (delta.dx.abs() <= 24 &&
          delta.dy.abs() <= 24 &&
          delta.distanceSquared < best) {
        best = delta.distanceSquared;
        closest = f;
      }
    }
    return closest;
  }

  @override
  SemanticsBuilderCallback? get semanticsBuilder => w.onSelect == null
      ? null
      : (size) {
          final nodes = <CustomPainterSemantics>[];
          for (final f in w.map.spots) {
            final p = _project(_pinAt(f));
            if (p == null || !safe.contains(p)) continue;
            nodes.add(
              CustomPainterSemantics(
                key: ValueKey(f.id),
                rect: Rect.fromCenter(center: p, width: 48, height: 48),
                properties: SemanticsProperties(
                  label: f.name,
                  button: true,
                  textDirection: TextDirection.ltr,
                  selected: f == w.candidate,
                  onTap: () => w.onSelect?.call(f),
                ),
              ),
            );
          }
          return nodes;
        };
  Paint _fill(Color c) => pen
    ..style = PaintingStyle.fill
    ..color = c;
  Paint _line(Color c, double width) => pen
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..color = c;
  void _groundLine(Canvas c, Offset a, Offset b, Color color, double width) {
    final segment = cam.line(a.dx, a.dy, 0, b.dx, b.dy, 0);
    if (segment != null)
      c.drawLine(segment.$1, segment.$2, _line(color, width));
  }

  void _grid(Canvas c, Size size) {
    final center = Offset(cam.tx, cam.ty);
    final range = (size.longestSide / cam.ppm) * 2;
    var step = math
        .pow(2, (math.log(28 / cam.ppm) / math.ln2).ceil())
        .toDouble();
    step = math.max(step, range / 80);
    final lo = center - Offset(range, range),
        hi = center + Offset(range, range);
    for (var i = (lo.dx / step).floor(); i <= hi.dx / step; i++) {
      _groundLine(
        c,
        Offset(i * step, lo.dy),
        Offset(i * step, hi.dy),
        const Color(0xff293e43),
        .65,
      );
    }
    for (var i = (lo.dy / step).floor(); i <= hi.dy / step; i++) {
      _groundLine(
        c,
        Offset(lo.dx, i * step),
        Offset(hi.dx, i * step),
        const Color(0xff293e43),
        .65,
      );
    }
  }

  void _layers(Canvas c) {
    for (final type in ['area', 'outline', 'path', 'obstacle', 'door']) {
      for (final f in w.map.features.where((f) => f.type == type)) {
        if (type == 'door' || type == 'path') {
          for (var i = 1; i < f.points.length; i++) {
            final a = f.points[i - 1], b = f.points[i], v = b - a;
            if (v.distance < 1e-8) continue;
            final r = Offset(-v.dy, v.dx) * (f.widthMetres / (2 * v.distance));
            final shape = cam.polygon([a + r, b + r, b - r, a - r]);
            if (shape != null)
              c.drawPath(
                shape,
                _fill(
                  type == 'door'
                      ? const Color(0xff50766e)
                      : const Color(0xff344f50),
                ),
              );
          }
          continue;
        }
        final poly = cam.polygon(f.points);
        if (poly == null) continue;
        if (type != 'outline') {
          c.drawPath(
            poly,
            _fill(
              type == 'area'
                  ? const Color(0xff30494b)
                  : const Color(0xff566759),
            ),
          );
        }
        c.drawPath(
          poly,
          _line(
            type == 'obstacle'
                ? const Color(0xff9aa98c)
                : const Color(0xff78958f),
            type == 'outline' ? 1.7 : 1.05,
          ),
        );
      }
    }
  }

  Path _slice(double from, double to) {
    final result = Path();
    double sum = 0;
    Offset? previous;
    for (var i = 1; i < w.route.length && sum < to; i++) {
      final a = w.route[i - 1], b = w.route[i], len = (b - a).distance;
      if (len < .000001) continue;
      if (sum + len > from && sum < to) {
        final p = Offset.lerp(a, b, ((from - sum) / len).clamp(0, 1))!;
        final q = Offset.lerp(a, b, ((to - sum) / len).clamp(0, 1))!;
        final segment = cam.line(p.dx, p.dy, 0, q.dx, q.dy, 0);
        if (segment != null) {
          if (previous == null || (previous - segment.$1).distance > .01)
            result.moveTo(segment.$1.dx, segment.$1.dy);
          result.lineTo(segment.$2.dx, segment.$2.dy);
          previous = segment.$2;
        } else {
          previous = null;
        }
      }
      sum += len;
    }
    return result;
  }

  void _route(Canvas c) {
    final length = IndoorMap.pathLength(w.route);
    final opacity = w.finished ? 1 - done : 1.0;
    if (length < .001 || opacity == 0) return;
    final end = length * Curves.easeOut.transform(reveal);
    final progress = w.progressMetres.clamp(0.0, end);
    c.drawPath(
      _slice(0, progress),
      _line(const Color(0xff6f9998).withValues(alpha: .72 * opacity), 3),
    );
    final future = _slice(progress, end);
    c.drawPath(future, _line(_aqua.withValues(alpha: .12 * opacity), 10));
    c.drawPath(future, _line(_aqua.withValues(alpha: opacity), 3.6));
    if (!w.navigating || quiet || cue >= 1 || w.arrived || w.finished) return;
    for (final m in future.computeMetrics()) {
      for (var d = 17 + cue * 30; d < m.length; d += 55) {
        final t = m.getTangentForOffset(d);
        if (t == null) continue;
        final dir = t.vector, perp = Offset(-dir.dy, dir.dx), p = t.position;
        final chev = Path()
          ..moveTo((p - dir * 4 + perp * 3).dx, (p - dir * 4 + perp * 3).dy)
          ..lineTo(p.dx, p.dy)
          ..lineTo((p - dir * 4 - perp * 3).dx, (p - dir * 4 - perp * 3).dy);
        c.drawPath(
          chev,
          _line(Colors.white.withValues(alpha: math.sin(math.pi * cue)), 1.7),
        );
      }
    }
  }

  void _locations(Canvas c, Size size) {
    final viewport = Offset.zero & size;
    final drawn = <Rect>[];
    final spots = [
      ...{
        if (w.candidate != null) w.candidate!,
        if (w.destination != null) w.destination!,
        if (w.start != null) w.start!,
        ...w.map.spots,
      },
    ];
    final visible = <(IndoorFeature, Offset)>[];
    for (final f in spots) {
      final q = _project(_pinAt(f));
      if (q == null || !viewport.inflate(24).contains(q)) continue;
      final candidate = w.candidate == f,
          start = w.start == f,
          dest = w.destination == f;
      final color = candidate || start ? _aqua : _amber;
      if (candidate) {
        final radius = 12 + 4 * math.sin(pop * math.pi);
        c.drawCircle(q, radius, _fill(_aqua.withValues(alpha: .19)));
        c.drawCircle(q, radius - 1, _line(_aqua.withValues(alpha: .8), 1.2));
      }
      if (dest && w.arrived && !w.finished && ripple < 1) {
        c.drawCircle(
          q,
          9 + 18 * ripple,
          _line(_amber.withValues(alpha: 1 - ripple), 2),
        );
      }
      if (dest && w.finished) {
        c.drawCircle(q, 12, _fill(_aqua));
        final tick = Path()
          ..moveTo(q.dx - 6, q.dy)
          ..lineTo(q.dx - 2, q.dy + 4)
          ..lineTo(q.dx + 6, q.dy - 5);
        final m = tick.computeMetrics().first;
        c.drawPath(
          m.extractPath(0, m.length * Curves.easeOut.transform(done)),
          _line(_ink, 2.4),
        );
      } else {
        final r =
            (candidate
                ? 6.0
                : dest
                ? 6.5
                : start
                ? 4.0
                : 3.5) *
            (candidate ? 1 + .25 * math.sin(math.pi * pop) : 1);
        c.drawCircle(q, r + 1.3, _fill(_ink));
        c.drawCircle(q, r, _fill(color));
      }
      visible.add((f, q));
    }
    for (final (f, q) in visible) {
      final world = _pinAt(f);
      final depth = cam.toCam(world.dx, world.dy, 0).$3;
      final font = (13 * math.sqrt(cam.dist / math.max(1, depth))).clamp(
        10.5,
        16.0,
      );
      final active = f == w.candidate || f == w.destination;
      final tp = TextPainter(
        text: TextSpan(
          text: f.name,
          style: TextStyle(
            fontSize: font,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: Colors.white,
            shadows: const [Shadow(color: _ink, blurRadius: 3)],
          ),
        ),
        maxLines: 1,
        ellipsis: '…',
        textScaler: textScaler,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: math.max(1, size.width * .55));
      final xs = (q.dx - tp.width / 2)
          .clamp(4.0, math.max(4.0, size.width - tp.width - 4))
          .toDouble();
      final top = q.dy - 12 - tp.height;
      final options = [Offset(xs, top), Offset(xs, q.dy + 11)];
      for (final origin in options) {
        final rect = (origin & tp.size).inflate(3);
        if (!viewport.contains(rect.center) ||
            drawn.any((other) => rect.overlaps(other)))
          continue;
        if (active)
          c.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(5)),
            _fill(const Color(0xe0183037)),
          );
        tp.paint(c, origin);
        drawn.add(rect);
        break;
      }
      tp.dispose();
    }
  }

  void _walker(Canvas c) {
    final world = point;
    if (world == null || w.finished) return;
    final p = _project(world);
    if (p == null) return;
    if (w.uncertaintyMetres > 0) {
      // Qualitative dispersion, constrained only when map recovery is enabled.
      final outline = <Offset>[];
      for (var i = 0; i < 36; i++) {
        final angle = i * 2 * math.pi / 36;
        final direction = Offset(math.cos(angle), math.sin(angle));
        var radius = w.uncertaintyMetres.clamp(.5, 15.0);
        if (w.constrainUncertainty && w.map.contains(world)) {
          var low = 0.0, high = radius;
          for (var j = 0; j < 8; j++) {
            final mid = (low + high) / 2;
            if (w.map.canWalkStraight(world, world + direction * mid)) {
              low = mid;
            } else {
              high = mid;
            }
          }
          radius = low;
        }
        final q = _project(world + direction * radius);
        if (q != null) outline.add(q);
      }
      if (outline.length > 2) {
        final halo = Path()..addPolygon(outline, true);
        c.drawPath(halo, _fill(const Color(0x244dc5bc)));
        c.drawPath(halo, _line(const Color(0x998fe0d3), 1.2));
      }
    }
    c.drawCircle(p, 12, _fill(const Color(0x663d96bb)));
    c.drawCircle(p, 6, _fill(Colors.white));
    c.drawCircle(p, 4, _fill(const Color(0xff62c2fa)));
    if (w.courseBearing != null || w.phoneBearing != null) {
      final travel = w.courseBearing ?? w.phoneBearing!;
      final dir = Offset(math.sin(travel), math.cos(travel));
      final tip = _project(world + dir);
      if (tip != null && (tip - p).distance > .01) {
        final h = (tip - p) / (tip - p).distance, side = Offset(-h.dy, h.dx);
        c.drawPath(
          Path()..addPolygon([
            p + h * 16,
            p + h * 7 + side * 4,
            p + h * 7 - side * 4,
          ], true),
          _fill(const Color(0xffb8def7)),
        );
      }
    }
    if (w.arrived || !w.navigating) return;
    final target = w.nextWaypoint;
    if (target == null || (target - world).distance < .01) return;
    final toward = target - world;
    final nearTip = _project(world + toward / toward.distance * .25);
    if (nearTip == null) return;
    final delta = nearTip - p;
    if (delta.distance < .0001) return;
    final dir = delta / delta.distance, side = Offset(-dir.dy, dir.dx);
    final projected = _project(target);
    // An off-screen waypoint gets an edge cue only while following the walker.
    var tip = p + dir * 34;
    if (w.following &&
        (projected == null || !safe.contains(projected)) &&
        safe.width > 64 &&
        safe.height > 64) {
      final r = safe.deflate(22);
      if (r.contains(p)) {
        final hits = <double>[];
        if (dir.dx.abs() > .0001)
          hits.add(((dir.dx > 0 ? r.right : r.left) - p.dx) / dir.dx);
        if (dir.dy.abs() > .0001)
          hits.add(((dir.dy > 0 ? r.bottom : r.top) - p.dy) / dir.dy);
        if (hits.isNotEmpty) tip = p + dir * hits.reduce(math.min);
      }
    }
    final arrow = Path()
      ..addPolygon([
        tip,
        tip - dir * 15 + side * 7,
        tip - dir * 11,
        tip - dir * 15 - side * 7,
      ], true);
    c.drawPath(arrow, _line(_ink, 3.5));
    c.drawPath(arrow, _fill(_aqua));
  }

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.clipRect(Offset.zero & size);
    c.drawColor(_ink, BlendMode.srcOver);
    _grid(c, size);
    _layers(c);
    _route(c);
    _locations(c, size);
    _walker(c);
    c.restore();
  }

  @override
  bool shouldRepaint(covariant _FloorPainter old) => true;
}
