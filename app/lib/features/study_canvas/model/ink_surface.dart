import 'dart:convert' show utf8;
import 'dart:math' as math;
import 'dart:ui';

import 'study_card.dart';
import 'study_geometry.dart';
import 'study_ink.dart';

int pdfInkPage(StudyCard card) => math.max(1, card.page);

StudyStroke pdfPixels(StudyStroke s, Size paper) =>
    s.withPoints(s.mappedPoints((p) => Offset(p.dx * paper.width, p.dy * paper.height)), width: s.width * paper.width);

/// Coordinates are stored on the source, including points in the extended
/// right margin. Only the viewport controls which part of the paper is visible.
class InkSurface {
  const InkSurface(this.card, this.space, this.frame, {this.scroll = 0});
  final StudyCard card;
  final InkSpace space;
  final Rect frame;
  final double scroll;
  String get documentId => card.pdfColumn.isEmpty ? card.id : card.pdfColumn;
  double get scale => frame.width * card.contentScale;
  factory InkSurface.markdown(StudyCard card, double scroll) {
    final width = StudyCardTransform(card).layoutSize.width / card.paperWidth;
    return InkSurface(card, InkSpace.markdown, Rect.fromLTWH(0, cardHeaderHeight, width, width), scroll: scroll);
  }

  // CanvasPDFBody puts the page controls below its preview. Embedded PDFDock
  // pages use their own sheet transform, including the live toolbar and scroll.
  static const double previewFooterHeight = 36;
  factory InkSurface.pdf(StudyCard card, double aspect) {
    final size = StudyCardTransform(card).layoutSize;
    final footer = card.type == 'pdfdoc' ? previewFooterHeight : 0;
    final height = (card.collapsed ? card.expandedLayoutHeight : size.height) - cardHeaderHeight - footer;
    final bounds = Rect.fromLTWH(0, cardHeaderHeight, size.width, height.clamp(1, double.infinity));
    final w = (bounds.height * aspect).clamp(.001, bounds.width);
    return InkSurface(card, InkSpace.pdf, Rect.fromCenter(center: bounds.center, width: w, height: w / aspect));
  }
  Offset world(Offset p) =>
      StudyCardTransform(card).toWorld(frame.topLeft + Offset(p.dx * frame.width, p.dy * frame.height - scroll));
  Offset local(Offset p) {
    final r = StudyCardTransform(card).toLocal(p) - frame.topLeft;
    return Offset(r.dx / frame.width, (r.dy + scroll) / frame.height);
  }

  StudyStroke encode(StudyStroke s) => s.withPoints(
    s.mappedPoints(local),
    width: s.width / scale,
    anchor: documentId,
    page: space == InkSpace.pdf ? (s.page > 0 ? s.page : pdfInkPage(card)) : 0,
    space: space,
  );
  StudyStroke project(StudyStroke s) =>
      s.withPoints(s.mappedPoints(world), width: s.width * scale, space: InkSpace.world);
}

mixin DocumentInkProjection {
  StudyCard? cardById(String id);
  List<StudyCard> get cards;
  final paperScroll = <String, double>{};
  InkSurface? surfaceFor(StudyCard c) {
    if (c.markdownReader) return InkSurface.markdown(c, paperScroll[c.id] ?? 0);
    if ((c.type == 'pdf' && c.page >= 0 || c.type == 'pdfdoc' && c.page > 0) && c.pageAspect > 0) {
      return InkSurface.pdf(c, c.pageAspect);
    }
    return null;
  }

  StudyCard? inkCard(StudyStroke s) {
    final root = cardById(s.anchor);
    if (s.space == InkSpace.pdf && root != null && root.pdfColumn == root.id) {
      return cards.where((c) => c.type == 'pdf' && c.pdfColumn == root.id && c.page == s.page).firstOrNull;
    }
    return root;
  }

  StudyStroke worldStroke(StudyStroke s) {
    if (s.space == InkSpace.world) return s;
    final c = inkCard(s);
    return c == null ? s : surfaceFor(c)?.project(s) ?? s;
  }

  StudyStroke transformWorldSelection(
    StudyStroke s,
    Rect from,
    Rect to,
    double sx,
    double sy,
    double? width,
    int? color,
  ) {
    final card = inkCard(s);
    final surface = s.space == InkSpace.world || card == null ? null : surfaceFor(card);
    if (s.space != InkSpace.world && surface == null) return s;
    final scale = surface?.scale ?? 1;
    final points = from == to
        ? s.points
        : s.mappedPoints((sample) {
            final p = surface?.world(sample) ?? sample;
            final moved = Offset(to.left + (p.dx - from.left) * sx, to.top + (p.dy - from.top) * sy);
            return surface?.local(moved) ?? moved;
          });
    final next = width != null
        ? width.clamp(.2, 80.0) / scale
        : from == to
        ? s.width
        : (s.width * scale * math.sqrt(sx * sy)).clamp(.1, 200.0) / scale;
    return s.withPoints(points, color: color, width: next);
  }

  StudyStroke storeStroke(StudyStroke s, {bool historical = false}) {
    if (s.space != InkSpace.world || s.anchor.isEmpty) return s;
    final c = cardById(s.anchor);
    if (c == null) return s;
    final surface = surfaceFor(c);
    if (historical && c.markdownReader) return s;
    if (surface == null) return s;
    if (historical && surface.space == InkSpace.pdf && s.page != 0 && s.page != c.page) {
      // An unknown page aspect cannot be inferred from the current preview.
      return s;
    }
    return surface.encode(s);
  }

  // Split legacy strokes only when the resulting document still fits. A
  // seam duplicates one sample and the generated IDs share the object namespace.
  List<StudyStroke> loadInk(
    Iterable<Map> rows, {
    required int version,
    required Set<String> Function() reserved,
    required int maxStrokes,
    required int maxPoints,
    required List<StudyStroke> Function(StudyStroke) split,
  }) {
    final raw = [
      for (final row in rows)
        version < 10 ? storeStroke(StudyStroke.fromJson(row), historical: true) : StudyStroke.fromJson(row),
    ];
    bool longPen(StudyStroke s) => s.tool != 'highlighter' && s.points.length > 65;
    if (!raw.any(longPen)) return raw;
    final taken = reserved()..addAll(raw.map((s) => s.id));
    var room = math.min(maxStrokes - raw.length, maxPoints - raw.fold<int>(0, (n, s) => n + s.points.length));
    final result = <StudyStroke>[];
    for (final stroke in raw) {
      if (!longPen(stroke) || (stroke.points.length - 2) ~/ 64 > room) {
        result.add(stroke);
        continue;
      }
      final parts = split(stroke);
      if (parts.any((s) => taken.contains(s.id) || utf8.encode(s.id).length > 100)) {
        result.add(stroke);
        continue;
      }
      result.addAll(parts);
      room -= parts.length - 1;
    }
    return result;
  }
}

/// The mutable drag preview is allowed to approximate a boundary. Release
/// uses the real brush outline, including pressure, caps and sparse segments.
class InkLasso {
  InkLasso(this.points);
  final List<Offset> points;
  late final Path _loop = Path()..addPolygon(points, true);
  // A diagonal or an exactly retraced path can contain points on its edge
  // while enclosing no area. Resolve only the filled contours at release.
  late final Path _filled = _box ? _loop : Path.combine(PathOperation.intersect, _loop, Path()..addRect(bounds));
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
