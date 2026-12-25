import 'dart:math' as math;
import 'dart:ui';

import '../study_canvas/study_document.dart';

/// Coordinates and widths are in canvas units, independent of viewport scale.
class InkPath {
  const InkPath(this.points, this.width, this.color, this.square);
  final List<Offset> points;
  final double width;
  final Color color;
  final bool square;

  void draw(Canvas canvas) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = square ? StrokeCap.square : StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (points.length == 1) {
      if (square) {
        canvas.drawRect(
          Rect.fromCenter(center: points.first, width: width, height: width),
          paint,
        );
      } else {
        canvas.drawCircle(points.first, width / 2, paint);
      }
    } else {
      final line = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        line.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(line, paint..style = PaintingStyle.stroke);
    }
  }

  String get svg {
    final hex = (color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0');
    final p = points.first;
    if (points.length == 1) {
      if (square) {
        return '<rect x="${p.dx - width / 2}" y="${p.dy - width / 2}" width="$width" height="$width" fill="#$hex" opacity="${color.a}"/>';
      }
      return '<circle cx="${p.dx}" cy="${p.dy}" r="${width / 2}" fill="#$hex" opacity="${color.a}"/>';
    }
    final path = points.map((p) => '${p.dx} ${p.dy}').join(' L');
    return '<path d="M$path" stroke="#$hex" stroke-width="$width" stroke-opacity="${color.a}" stroke-linejoin="round" stroke-linecap="${square ? "square" : "round"}" fill="none"/>';
  }
}

Iterable<InkPath> inkPaths(StudyStroke stroke) sync* {
  final points = stroke.points, brush = stroke.brush;
  if (points.isEmpty) return;
  final marker = stroke.tool == 'highlighter';
  final color = Color(stroke.color)
      .withValues(alpha: brush?.opacity ?? (marker ? .3 : 1.0));
  final square = brush?.squareTip ?? false;
  if (points.length == 1 || marker) {
    yield InkPath(points.map((p) => p.p).toList(), stroke.width, color, square);
    return;
  }
  var run = <Offset>[points.first.p];
  double? width;
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    final w = sampleInkWidth(stroke.width, brush, a.pressure, b.pressure);
    if (width != null &&
        ((width - w).abs() > math.min(.06, stroke.width * .025) ||
            brush?.family == 'pencil')) {
      yield InkPath(run, width, color, square);
      run = [a.p];
      width = null;
    }
    width ??= w;
    run.add(b.p);
    if (brush?.family == 'pencil') {
      final d = b.p - a.p;
      if (d.distance > 0) {
        final n = Offset(-d.dy, d.dx) / d.distance * w * .22;
        yield InkPath(
          [a.p + n, b.p + n],
          math.max(.25, stroke.width * .08),
          color.withValues(alpha: color.a * .18),
          false,
        );
      }
    }
  }
  yield InkPath(run, width!, color, square);
}
