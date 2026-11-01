import 'dart:math' as math;
import 'package:flutter/material.dart';

class TraceMap extends StatefulWidget {
  final List<Offset> points;
  final double heading;
  const TraceMap(this.points, this.heading, {super.key});
  @override
  State<TraceMap> createState() => _TraceMapState();
}

class _TraceMapState extends State<TraceMap> {
  double scale = 36, initialScale = 36;
  Offset center = Offset.zero, anchor = Offset.zero;
  bool follow = true;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final size = box.biggest, mid = size.center(Offset.zero);
      final points = widget.points;
      if (follow && points.isNotEmpty) center = points.last;
      Offset units(Offset pixel) => Offset(pixel.dx, -pixel.dy) / scale;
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
            child: CustomPaint(
              painter: _Grid(points, center, scale, widget.heading),
            ),
          ),
          Positioned(
            right: 4,
            top: 4,
            child: Column(
              children: [
                IconButton(
                  tooltip: 'Follow position',
                  isSelected: follow,
                  icon: const Icon(Icons.my_location),
                  onPressed: () => setState(() => follow = !follow),
                ),
                IconButton(
                  tooltip: 'Fit path',
                  icon: const Icon(Icons.fit_screen),
                  onPressed: () => setState(() {
                    var bounds = Rect.zero;
                    for (final p in points) {
                      bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
                    }
                    center = bounds.center;
                    follow = false;
                    scale = math
                        .min(
                          size.width * 0.8 / math.max(1, bounds.width),
                          size.height * 0.7 / math.max(1, bounds.height),
                        )
                        .clamp(0.000001, 10000);
                  }),
                ),
                IconButton(
                  tooltip: 'Reset viewport',
                  icon: const Icon(Icons.center_focus_strong),
                  onPressed: () => setState(() {
                    follow = false;
                    center = Offset.zero;
                    scale = 36;
                  }),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}

class _Grid extends CustomPainter {
  final List<Offset> points;
  final Offset center;
  final double scale, heading;
  _Grid(this.points, this.center, this.scale, this.heading);
  @override
  void paint(Canvas c, Size s) {
    c.clipRect(Offset.zero & s);
    c.drawColor(const Color(0xff101c25), BlendMode.src);
    Offset project(Offset p) =>
        s.center(Offset.zero) +
        Offset(p.dx - center.dx, center.dy - p.dy) * scale;
    final origin = project(Offset.zero);
    final metres = math
        .pow(10, (math.log(40 / scale) / math.ln10).ceil())
        .toDouble();
    final spacing = metres * scale;
    final pen = Paint()..color = const Color(0xff334653);
    for (double x = origin.dx % spacing; x < s.width; x += spacing) {
      c.drawLine(Offset(x, 0), Offset(x, s.height), pen);
    }
    for (double y = origin.dy % spacing; y < s.height; y += spacing) {
      c.drawLine(Offset(0, y), Offset(s.width, y), pen);
    }
    pen.color = Colors.blueGrey;
    c.drawLine(Offset(origin.dx, 0), Offset(origin.dx, s.height), pen);
    c.drawLine(Offset(0, origin.dy), Offset(s.width, origin.dy), pen);
    c.drawCircle(origin, 5, Paint()..color = Colors.blue);
    if (points.isNotEmpty) {
      final path = Path()
        ..moveTo(project(points.first).dx, project(points.first).dy);
      for (final p in points.skip(1)) {
        final v = project(p);
        path.lineTo(v.dx, v.dy);
      }
      pen
        ..color = Colors.tealAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      c.drawPath(path, pen);
      final end = project(points.last);
      c.drawCircle(end, 7, pen);
      c.drawLine(
        end,
        end + Offset(math.cos(heading), -math.sin(heading)) * 18,
        pen,
      );
    }
    final label = TextPainter(
      text: TextSpan(
        text: 'Grid ${metres.toStringAsPrecision(2)} m   ·   +Y ↑    +X →',
        style: const TextStyle(color: Colors.white70, fontSize: 12),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    label.paint(c, Offset(10, s.height - 22));
  }

  @override
  bool shouldRepaint(_Grid old) => true;
}
