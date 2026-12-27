import 'dart:math' as math;
import 'dart:ui';

/// The original cubic defines metrics and arrows. Hit testing refines only
/// the part near the pointer and retains no sampled point arrays.
class LinkCurve {
  LinkCurve(this.start, this.a, this.b, this.end);
  final Offset start, a, b, end;
  late final path = Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(a.dx, a.dy, b.dx, b.dy, end.dx, end.dy);
  late final metric = path.computeMetrics().firstOrNull;
  late final bounds = Rect.fromPoints(
    start,
    end,
  ).expandToInclude(Rect.fromPoints(a, b));

  // A cubic can double back past its endpoints. Only the exact horizontal
  // or vertical segment with both controls inside its extent is a line.
  late final bool straight =
      start != end &&
      (bounds.width == 0 || bounds.height == 0) &&
      bounds == Rect.fromPoints(start, end);

  // B'' is linear. On an interval of length h, the interpolation error
  // is bounded by max |B''| * h² / 8. Each bisection quarters that bound.
  // Cache coefficients once and reject distant chords before subdividing.
  late final double _error =
      .75 * math.max((start - a * 2 + b).distance, (a - b * 2 + end).distance);
  late final Offset _linear = (a - start) * 3;
  late final Offset _quadratic = (start - a * 2 + b) * 3;
  late final Offset _cubic = end - start - _linear - _quadratic;

  double? hit(Offset point, double radius, {required double zoom}) {
    if (!bounds.inflate(radius).contains(point)) return null;
    return _distance(
      point.dx,
      point.dy,
      radius,
      0,
      1,
      start.dx,
      start.dy,
      end.dx,
      end.dy,
      _error,
      .20 / zoom,
    );
  }

  double? _distance(
    double x,
    double y,
    double radius,
    double t0,
    double t1,
    double x0,
    double y0,
    double x1,
    double y1,
    double error,
    double tolerance,
  ) {
    final dx = x - x0, dy = y - y0;
    final vx = x1 - x0, vy = y1 - y0;
    final length = vx * vx + vy * vy;
    final t = length == 0
        ? 0.0
        : ((dx * vx + dy * vy) / length).clamp(0.0, 1.0);
    final rx = dx - vx * t, ry = dy - vy * t;
    final dist = rx * rx + ry * ry;
    if (dist > (radius + error) * (radius + error)) return null;
    if (error <= tolerance || t1 - t0 <= 1 / 65536) {
      return dist <= radius * radius ? dist : null;
    }
    final mid = (t0 + t1) * .5;
    final mx =
        ((_cubic.dx * mid + _quadratic.dx) * mid + _linear.dx) * mid + start.dx;
    final my =
        ((_cubic.dy * mid + _quadratic.dy) * mid + _linear.dy) * mid + start.dy;
    final left = _distance(x, y, radius, t0, mid, x0, y0, mx, my, error * .25, tolerance);
    final right = _distance(x, y, radius, mid, t1, mx, my, x1, y1, error * .25, tolerance);
    return left == null
        ? right
        : right == null
        ? left
        : math.min(left, right);
  }
}

LinkCurve linkCurve(
  Offset start,
  Offset end,
  Offset? from,
  Offset? to, {
  bool fixed = true,
}) {
  if (!fixed) {
    final mid = (start.dx + end.dx) / 2;
    return LinkCurve(
      start,
      Offset(mid, start.dy),
      Offset(mid, end.dy),
      end,
    );
  }
  final reach = ((end - start).distance * .4).clamp(18.0, 120.0);
  Offset control(Offset point, Offset? center) {
    if (center == null) return point;
    final outward = point - center;
    return point + outward * (reach / math.max(.001, outward.distance));
  }

  return LinkCurve(start, control(start, from), control(end, to), end);
}

/// At most one current geometry per link, scoped to its document. The key
/// includes exact control inputs even if a rotation leaves the AABB unchanged.
class LinkGeometryCache {
  LinkGeometryCache({this.capacity = 1536});
  final int capacity;
  final _entries =
      <String, ((Offset, Offset, Offset?, Offset?, bool), LinkCurve)>{};
  int get length => _entries.length;
  void remove(String id) => _entries.remove(id);
  void clear() => _entries.clear();
  LinkCurve resolve(
    String id,
    Offset start,
    Offset end,
    Offset? from,
    Offset? to, {
    required bool fixed,
  }) {
    final key = (start, end, from, to, fixed);
    final old = _entries[id];
    if (old != null && old.$1 == key) return old.$2;
    final curve = linkCurve(start, end, from, to, fixed: fixed);
    if (capacity > 0) {
      if (old == null && length >= capacity) remove(_entries.keys.first);
      _entries[id] = (key, curve);
    }
    return curve;
  }
}
