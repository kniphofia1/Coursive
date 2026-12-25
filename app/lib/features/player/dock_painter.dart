import 'package:flutter/material.dart';

import 'dock_document.dart';

class DockInk extends CustomPainter {
  DockInk(
    this.lines,
    this.w,
    this.h,
    this.cursor,
    this.radius, {
    this.live = false,
    this.start = 0,
    this.end,
    this.lasso,
  });
  final bool live;
  final int start;
  final int? end;
  final List<Offset>? lasso;
  final Offset? cursor;
  final double radius;
  final List<DockStroke> lines;
  final double w, h;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    for (var i = start; i < (end ?? lines.length); i++) {
      final mark = lines[i];
      final line = mark.points;
      paint
        ..strokeWidth = w * mark.width
        ..strokeCap = mark.square ? StrokeCap.square : StrokeCap.round
        ..blendMode = mark.marker ? BlendMode.darken : BlendMode.srcOver
        ..color = Color(mark.argb);
      if (line.isEmpty) continue;
      canvas.drawPath(mark.pathFor(Size(w, h), live: live), paint);
    }
    if (lasso case final trail? when trail.length > 1) {
      final path = Path()
        ..addPolygon([
          for (final p in trail) Offset(p.dx * w, p.dy * h),
        ], false);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.grey
          ..strokeWidth = 1,
      );
    }
    if (cursor case final Offset p) {
      canvas.drawCircle(
        Offset(p.dx * w, p.dy * h),
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Colors.grey,
      );
    }
  }

  @override
  bool shouldRepaint(DockInk old) {
    final limit = end ?? lines.length;
    if (live ||
        old.w != w ||
        old.h != h ||
        old.start != start ||
        (old.end ?? old.lines.length) != limit) {
      return true;
    }
    if (identical(lines, old.lines)) return false;
    for (var i = start; i < limit; i++) {
      if (!identical(lines[i], old.lines[i])) return true;
    }
    return false;
  }
}
