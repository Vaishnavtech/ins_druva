import 'dart:math' as math;
import 'package:flutter/material.dart';

class TraceMap extends StatefulWidget {
  final List<Offset> points;
  final double heading;
  const TraceMap(this.points, this.heading, {super.key});
  @override
  State<TraceMap> createState() => _TraceMapState();
}

class _TraceMapState extends State<TraceMap> with TickerProviderStateMixin {
  double scale = 36, initialScale = 36;
  Offset center = Offset.zero, anchor = Offset.zero;
  bool follow = true, headingUp = false;
  late AnimationController _pulse;

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1500),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest, mid = size.center(Offset.zero);
      final points = widget.points;

      // Auto zoom-out: keep entire path visible when following
      if (follow && points.isNotEmpty) {
        center = points.last;
        if (points.length > 2) {
          double maxDist = 0;
          for (final p in points) {
            final d = (p - points.last).distance;
            if (d > maxDist) maxDist = d;
          }
          if (maxDist > 1.0) {
            final target =
                (math.min(size.width, size.height) * 0.35 / maxDist)
                    .clamp(0.5, 36.0);
            scale += (target - scale) * 0.1;
          }
        }
      }

      Offset units(Offset px) => Offset(px.dx, -px.dy) / scale;

      return Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            onScaleStart: (s) {
              initialScale = scale;
              anchor = center + units(s.localFocalPoint - mid);
            },
            onScaleUpdate: (s) => setState(() {
              follow = false;
              scale = (initialScale * s.scale).clamp(0.000001, 10000);
              center = anchor - units(s.localFocalPoint - mid);
            }),
            child: AnimatedBuilder(
              animation: _pulse,
              builder: (_, __) => CustomPaint(
                painter: _MapPainter(
                  points, center, scale,
                  widget.heading, headingUp, _pulse.value,
                ),
              ),
            ),
          ),
          // Map controls
          Positioned(
            right: 8,
            top: 8,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xff0d1a26).withOpacity(0.92),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xff1a3040)),
              ),
              padding: const EdgeInsets.all(4),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _btn(Icons.my_location, 'Follow', follow,
                      () => setState(() => follow = !follow)),
                  _btn(Icons.explore, 'Heading up', headingUp,
                      () => setState(() => headingUp = !headingUp)),
                  _btn(Icons.fit_screen, 'Fit path', false, () {
                    setState(() {
                      if (points.isEmpty) return;
                      var b = Rect.zero;
                      for (final p in points) {
                        b = b.expandToInclude(Rect.fromPoints(p, p));
                      }
                      center = b.center;
                      follow = false;
                      scale = math
                          .min(
                            size.width * 0.8 / math.max(1, b.width),
                            size.height * 0.7 / math.max(1, b.height),
                          )
                          .clamp(0.000001, 10000);
                    });
                  }),
                  _btn(Icons.center_focus_strong, 'Reset', false,
                      () => setState(() {
                            follow = true;
                            center = Offset.zero;
                            scale = 36;
                          })),
                ],
              ),
            ),
          ),
        ],
      );
    },
  );

  Widget _btn(IconData icon, String tip, bool on, VoidCallback cb) =>
      IconButton(
        tooltip: tip,
        icon: Icon(icon,
            size: 20,
            color: on ? const Color(0xff00e5ff) : Colors.white54),
        onPressed: cb,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        padding: EdgeInsets.zero,
      );
}

class _MapPainter extends CustomPainter {
  final List<Offset> points;
  final Offset center;
  final double scale, heading, pulse;
  final bool headingUp;
  _MapPainter(
      this.points, this.center, this.scale, this.heading, this.headingUp,
      this.pulse);

  @override
  void paint(Canvas c, Size s) {
    c.clipRect(Offset.zero & s);

    // Dark gradient background
    c.drawRect(
      Offset.zero & s,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xff080f18),
            Color(0xff0d1a26),
            Color(0xff080f18),
          ],
        ).createShader(Offset.zero & s),
    );

    final mid = s.center(Offset.zero);
    // Precompute grid scale (used for grid and label)
    final metres =
        math.pow(10, (math.log(40 / scale) / math.ln10).ceil()).toDouble();
    final spacing = metres * scale;

    // Heading-up rotation
    if (headingUp && points.isNotEmpty) {
      c.save();
      c.translate(mid.dx, mid.dy);
      c.rotate(heading - math.pi / 2);
      c.translate(-mid.dx, -mid.dy);
    }

    Offset project(Offset p) =>
        mid + Offset(p.dx - center.dx, center.dy - p.dy) * scale;

    final origin = project(Offset.zero);

    // Extend grid coverage for rotation
    final pad = headingUp ? s.width * 0.6 : 0.0;

    // Grid lines
    final gridPen = Paint()..color = const Color(0xff131f2e);
    for (double x = origin.dx % spacing - pad;
        x < s.width + pad;
        x += spacing) {
      c.drawLine(Offset(x, -pad), Offset(x, s.height + pad), gridPen);
    }
    for (double y = origin.dy % spacing - pad;
        y < s.height + pad;
        y += spacing) {
      c.drawLine(Offset(-pad, y), Offset(s.width + pad, y), gridPen);
    }

    // Axes
    final axisPen = Paint()
      ..color = const Color(0xff1c3345)
      ..strokeWidth = 1;
    c.drawLine(
        Offset(origin.dx, -pad), Offset(origin.dx, s.height + pad), axisPen);
    c.drawLine(
        Offset(-pad, origin.dy), Offset(s.width + pad, origin.dy), axisPen);
    c.drawCircle(origin, 4, Paint()..color = const Color(0xff2266aa));

    if (points.isNotEmpty) {
      // Gradient trail
      for (int i = 1; i < points.length; i++) {
        final t = i / math.max(1, points.length - 1);
        c.drawLine(
          project(points[i - 1]),
          project(points[i]),
          Paint()
            ..color = Color.lerp(
              const Color(0xff006064),
              const Color(0xff00e5ff),
              t,
            )!
                .withOpacity(0.3 + 0.7 * t)
            ..strokeWidth = 1.5 + t * 1.5
            ..strokeCap = StrokeCap.round,
        );
      }

      // Glow on recent path segments
      final g0 = math.max(0, points.length - 15);
      for (int i = g0 + 1; i < points.length; i++) {
        c.drawLine(
          project(points[i - 1]),
          project(points[i]),
          Paint()
            ..color = const Color(0xff00e5ff).withOpacity(0.06)
            ..strokeWidth = 10
            ..strokeCap = StrokeCap.round,
        );
      }

      // Current position — pulsing dot
      final end = project(points.last);
      c.drawCircle(end, 16 + pulse * 8,
          Paint()..color = const Color(0xff00e5ff).withOpacity(0.04));
      c.drawCircle(
          end, 9, Paint()..color = const Color(0xff00e5ff).withOpacity(0.15));
      c.drawCircle(end, 5, Paint()..color = const Color(0xff00e5ff));

      // Heading arrow (filled chevron)
      final d = Offset(math.cos(heading), -math.sin(heading));
      final tip = end + d * 24;
      final n = Offset(-d.dy, d.dx);
      c.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(
              (end + d * 8 + n * 7).dx, (end + d * 8 + n * 7).dy)
          ..lineTo((end + d * 12).dx, (end + d * 12).dy)
          ..lineTo(
              (end + d * 8 - n * 7).dx, (end + d * 8 - n * 7).dy)
          ..close(),
        Paint()..color = const Color(0xff00e5ff),
      );
    }

    if (headingUp && points.isNotEmpty) {
      c.restore();
      // North indicator (screen-fixed)
      _drawNorth(c, heading);
    }

    // Scale label (always in screen coordinates)
    TextPainter(
      text: TextSpan(
        text: '${metres.toStringAsPrecision(2)} m grid',
        style: const TextStyle(color: Color(0xff3a6a7a), fontSize: 11),
      ),
      textDirection: TextDirection.ltr,
    )
      ..layout()
      ..paint(c, Offset(10, s.height - 20));
  }

  void _drawNorth(Canvas c, double heading) {
    final nc = const Offset(36, 36);
    c.drawCircle(
        nc, 20, Paint()..color = const Color(0xff0d1a26).withOpacity(0.9));
    c.drawCircle(
      nc,
      20,
      Paint()
        ..color = const Color(0xff1a3040)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    // North direction in screen coordinates
    final na = -(heading - math.pi / 2) - math.pi / 2;
    final nd = Offset(math.cos(na), math.sin(na));
    final nt = nc - nd * 12;
    final nb = nc + nd * 8;
    final np = Offset(-nd.dy, nd.dx);
    c.drawPath(
      Path()
        ..moveTo(nt.dx, nt.dy)
        ..lineTo((nb + np * 5).dx, (nb + np * 5).dy)
        ..lineTo((nb - np * 5).dx, (nb - np * 5).dy)
        ..close(),
      Paint()..color = const Color(0xffef5350),
    );
    TextPainter(
      text: const TextSpan(
        text: 'N',
        style: TextStyle(
          color: Color(0xffef5350),
          fontSize: 9,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
    )
      ..layout()
      ..paint(c, Offset(nc.dx - 3, nc.dy - 5));
  }

  @override
  bool shouldRepaint(_MapPainter old) => true;
}
