import 'dart:math' as math;
import 'dart:ui';

import 'study_geometry.dart';
import 'study_ink.dart';

/// The mutable drag preview is allowed to approximate a boundary. Release
/// uses the real brush outline, including pressure, caps and sparse segments.
class InkLasso {
  InkLasso(this.points);
  final List<Offset> points;
  late final Path _loop = Path()..addPolygon(points, true);
  // A diagonal or an exactly retraced path can contain points on its edge
  // while enclosing no area. Resolve only the filled contours at release.
  late final Path _filled = _box
      ? _loop
      : Path.combine(PathOperation.intersect, _loop, Path()..addRect(bounds));
  // Keep the input doubles for the grid and rectangle fast path. A Path
  // stores floats, so getBounds would lose precision at fractional zoom.
  late final Rect bounds = points.fold(
    Rect.fromPoints(points.first, points.first),
    (r, p) => r.expandToInclude(Rect.fromPoints(p, p)),
  );
  late final bool _box =
      points.length == 4 &&
      points[0] == bounds.topLeft &&
      points[1] == bounds.topRight &&
      points[2] == bounds.bottomRight &&
      points[3] == bounds.bottomLeft;

  Set<String> gestures(
    Iterable<StudyStroke> Function(Rect) candidates,
    bool Function(StudyStroke) accepts, {
    bool preview = false,
  }) {
    if (points.length < 3 || bounds.isEmpty) return {};
    if (!preview && !_box && _filled.getBounds().isEmpty) return {};
    final hit = <String>{};
    for (final s in candidates(bounds)) {
      if (hit.contains(s.gesture) || !accepts(s)) continue;
      if (_hits(s, preview: preview)) hit.add(s.gesture);
    }
    return hit;
  }

  bool _hits(StudyStroke s, {required bool preview}) {
    if (s.points.isEmpty) return false;
    if (_box && bounds.contains(s.bounds.topLeft) && bounds.contains(s.bounds.bottomRight)) {
      return true;
    }
    final first = s.points.first.p;
    late final loop = preview ? _loop : _filled;
    if (s.width > 0 && (_box ? bounds.contains(first) : loop.contains(first))) return true;
    if (!preview) {
      // Most boundary cuts still contain a sample. Only a graze or a
      // crossing between samples needs the full variable-width outline.
      if (s.width > 0 && s.points.skip(1).any((p) => loop.contains(p.p))) return true;
      final intersection = Path.combine(PathOperation.intersect, loop, studyStrokeOutline(s));
      return !intersection.getBounds().isEmpty;
    }
    final last = s.points.length - 1;
    final stride = math.max(1, (last / 24).ceil());
    final reach = s.width / 2;
    var a = first;
    for (var i = 0; i <= last; i += stride) {
      final b = s.points[math.min(last, i + stride)].p;
      final segment = Rect.fromPoints(a, b).inflate(reach);
      if (segment.overlaps(bounds)) {
        for (int j = 0, k = points.length - 1; j < points.length; k = j++) {
          if (segmentsNear(a, b, points[k], points[j], reach)) return true;
        }
      }
      a = b;
      if (i + stride >= last) break;
    }
    return false;
  }
}
