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

  late final _edges = [
    for (int i = 0, j = points.length - 1; i < points.length; j = i++)
      (points[j], points[i], Rect.fromPoints(points[j], points[i])),
  ];

  // All centers are outside. A hit must reach a lasso edge. Preserve both
  // endpoints of every potential contact. Only independent round segments
  // can be trimmed this way: their pressure and caps are unchanged. Square
  // caps and tapers depend on where the complete stroke starts and ends.
  StudyStroke? _boundarySpan(StudyStroke s) {
    if (s.square || s.brush?.tapered == true || s.points.length < 2) return s;
    final stroke = s.bounds;
    // Paths round both endpoints to floats (23 fraction bits). Allow eight
    // rounding units and keep the full outline when that error is comparable
    // with the narrowest pen. The floor covers nearly parallel intersections.
    final extent = stroke.expandToInclude(bounds);
    final magnitude = extent.center.distance + extent.longestSide;
    final margin = math.max(.0001, magnitude / (1 << 20));
    if (margin >= StudyStroke.minWidth / 4) return s;
    final area = stroke.inflate(margin);
    int start = s.points.length, end = 0;
    for (final (a, b, edge) in _edges) {
      if (!area.overlaps(edge)) continue;
      for (var j = 1; j < s.points.length; j++) {
        if (j > start && j <= end) continue;
        final p = s.points[j - 1], q = s.points[j];
        final width = s.marker ? s.width : sampleInkWidth(s.width, s.brush, p.pressure, q.pressure);
        final reach = width / 2 + margin;
        if (Rect.fromPoints(p.p, q.p).inflate(reach).overlaps(edge) && segmentsNear(a, b, p.p, q.p, reach)) {
          start = math.min(start, j - 1);
          end = math.max(end, j);
        }
      }
    }
    if (end == 0) return null;
    return start == 0 && end == s.points.length - 1 ? s : s.withPoints(s.points.sublist(start, end + 1));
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
      final span = _boundarySpan(s);
      if (span == null) return false;
      bool intersects(Path region, StudyStroke stroke) =>
          !Path.combine(PathOperation.intersect, region, studyStrokeOutline(stroke)).getBounds().isEmpty;
      try {
        return intersects(loop, span);
      } on StateError {
        // Native path operations can fail when distinct points round to the
        // same float. Translate the original doubles before rebuilding both
        // paths, retaining every pressure sample and the full cap geometry.
        final origin = s.bounds.center;
        final local = s.withPoints(s.mappedPoints((p) => p - origin));
        return intersects(InkLasso([for (final p in points) p - origin])._filled, local);
      }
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
