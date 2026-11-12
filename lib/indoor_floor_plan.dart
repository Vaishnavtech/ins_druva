import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'indoor_map.dart';

class IndoorFloorPlan extends CustomPainter {
  const IndoorFloorPlan(
    this.map,
    this.route,
    this.start,
    this.destination,
    this.position,
  );
  final IndoorMap map;
  final List<Offset>? route;
  final IndoorFeature? start, destination;
  final Offset? position;
  static const aqua = Color(0xff78ead6);
  static const orange = Color(0xffffbd80);

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = map.bounds;
    final scale = math.min(
      (size.width - 32) / math.max(bounds.width, 0.01),
      (size.height - 36) / math.max(bounds.height, 0.01),
    );
    if (scale <= 0) return;
    Offset project(Offset p) => Offset(
      size.width / 2 + (p.dx - bounds.center.dx) * scale,
      size.height / 2 - (p.dy - bounds.center.dy) * scale,
    );
    final pen = Paint()
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final grid = Paint()..color = const Color(0xff2c4047);
    for (double x = 10; x < size.width; x += 16) {
      for (double y = 10; y < size.height; y += 16) {
        canvas.drawCircle(Offset(x, y), 0.8, grid);
      }
    }
    for (final type in ['area', 'obstacle', 'path', 'door', 'outline']) {
      for (final f in map.features.where((f) => f.type == type)) {
        final lane = type == 'door' || type == 'path';
        final path = Path()..addPolygon(f.points.map(project).toList(), !lane);
        if (!lane && type != 'outline') {
          pen
            ..style = PaintingStyle.fill
            ..color = type == 'area'
                ? const Color(0xff29434c)
                : const Color(0xff152a28);
          canvas.drawPath(path, pen);
        }
        pen
          ..style = PaintingStyle.stroke
          ..strokeWidth = lane ? math.max(1, f.widthMetres * scale) : 1.0
          ..color = switch (type) {
            'door' => const Color(0xff87aaa7),
            'path' => const Color(0xff3c5960),
            'obstacle' => const Color(0xff709784),
            _ => const Color(0xff62808a),
          };
        canvas.drawPath(path, pen);
      }
    }
    final points = route;
    if (points != null && points.length > 1) {
      final path = Path()..addPolygon(points.map(project).toList(), false);
      pen
        ..style = PaintingStyle.stroke
        ..color = const Color(0xff10312f)
        ..strokeWidth = 7;
      canvas.drawPath(path, pen);
      pen
        ..color = aqua
        ..strokeWidth = 3.4;
      canvas.drawPath(path, pen);
    }
    pen.style = PaintingStyle.fill;
    for (final spot in map.spots) {
      canvas.drawCircle(
        project(spot.points.first),
        2.4,
        pen..color = const Color(0xffa6b8bf),
      );
    }
    void pin(Offset point, Color color, double radius) {
      final screen = project(point);
      canvas.drawCircle(
        screen,
        radius + 2,
        pen..color = const Color(0xff14242b),
      );
      canvas.drawCircle(screen, radius, pen..color = color);
      canvas.drawCircle(screen, 2, pen..color = const Color(0xff16292d));
    }

    if (start != null) pin(start!.arrival, aqua, 5.5);
    if (destination != null) pin(destination!.arrival, orange, 6.5);
    if (position != null) {
      final p = project(position!);
      canvas.drawCircle(p, 12, pen..color = const Color(0x5548bcff));
      canvas.drawCircle(p, 5, pen..color = Colors.white);
      canvas.drawCircle(p, 3, pen..color = const Color(0xff49b7fa));
    }
  }

  @override
  bool shouldRepaint(IndoorFloorPlan old) =>
      old.map != map ||
      old.route != route ||
      old.start != start ||
      old.destination != destination ||
      old.position != position;
}
