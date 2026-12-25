import 'dart:math' as math;
import 'dart:ui';

String studyId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_nextId++}';
int _nextId = 0;
double studyNumber(dynamic v, [double fallback = 0]) =>
    v is num && v.isFinite ? v.toDouble() : fallback;

/// Project the extreme corner for each axis without allocating four corners.
/// Use actual edge offsets, not width/2, to match fractional frame painting.
Rect rotatedFrameBounds(Rect r, double angle) {
  if (angle == 0) return r;
  final center = r.center;
  final left = r.left - center.dx, right = r.right - center.dx;
  final top = r.top - center.dy, bottom = r.bottom - center.dy;
  final c = math.cos(angle), s = math.sin(angle);
  final x0 = left * c, x1 = right * c, x2 = top * s, x3 = bottom * s;
  final y0 = left * s, y1 = right * s, y2 = top * c, y3 = bottom * c;
  return Rect.fromLTRB(
    center.dx + (math.min(x0, x1) - math.max(x2, x3)),
    center.dy + (math.min(y0, y1) + math.min(y2, y3)),
    center.dx + (math.max(x0, x1) - math.min(x2, x3)),
    center.dy + (math.max(y0, y1) + math.max(y2, y3)),
  );
}

double distanceToInkSegment(Offset p, Offset a, Offset b) {
  final v = b - a;
  final t = v.distanceSquared == 0
      ? 0.0
      : (((p - a).dx * v.dx + (p - a).dy * v.dy) / v.distanceSquared).clamp(
          0.0,
          1.0,
        );
  return (p - a - v * t).distance;
}

bool segmentsNear(Offset a, Offset b, Offset c, Offset d, double r) {
  double cross(Offset p, Offset q) => p.dx * q.dy - p.dy * q.dx;
  final v = b - a, w = d - c, denominator = cross(v, w);
  if (denominator.abs() > 1e-8) {
    final t = cross(c - a, w) / denominator, u = cross(c - a, v) / denominator;
    if (t >= 0 && t <= 1 && u >= 0 && u <= 1) return true;
  }
  return math.min(
        math.min(distanceToInkSegment(a, c, d), distanceToInkSegment(b, c, d)),
        math.min(distanceToInkSegment(c, a, b), distanceToInkSegment(d, a, b)),
      ) <=
      r;
}

/// Filled hit geometry matches the segment widths and caps used by paintInk.
/// Chunk grouping remains a separate selection policy in strokesInPolygon.
