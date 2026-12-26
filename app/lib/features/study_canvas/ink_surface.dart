import 'dart:ui';

import 'study_card.dart';
import 'study_ink.dart';
import 'study_card_transform.dart';

import 'dart:math' as math;
import 'dart:convert' show utf8;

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
    return InkSurface(card, InkSpace.markdown, Rect.fromLTWH(0, 36, width, width), scroll: scroll);
  }
  factory InkSurface.pdf(StudyCard card, double aspect) {
    final size = StudyCardTransform(card).layoutSize;
    final height = (card.collapsed ? card.expandedLayoutHeight : size.height) - (card.type == 'pdfdoc' ? 72 : 36);
    final bounds = Rect.fromLTWH(0, 36, size.width, height.clamp(1, double.infinity));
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
    page: space == InkSpace.pdf ? (s.page > 0 ? s.page : card.page) : 0,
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
    if ((c.type == 'pdf' || c.type == 'pdfdoc') && c.pageAspect > 0 && c.page > 0) {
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

  StudyStroke transformWorldSelection(StudyStroke s, Rect from, Rect to,double sx,double sy,double? width,int? color){
    final card=inkCard(s);
    final surface=s.space==InkSpace.world||card==null?null:surfaceFor(card);
    if(s.space!=InkSpace.world&&surface==null)return s;
    final scale=surface?.scale??1;
    final points=from==to?s.points:s.mappedPoints((sample){
      final p=surface?.world(sample)??sample;
      final moved=Offset(to.left+(p.dx-from.left)*sx,to.top+(p.dy-from.top)*sy);
      return surface?.local(moved)??moved;
    });
    final next=width!=null?width.clamp(.2,80.0)/scale:from==to?s.width:(s.width*scale*math.sqrt(sx*sy)).clamp(.1,200.0)/scale;
    return s.withPoints(points,color:color,width:next);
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
