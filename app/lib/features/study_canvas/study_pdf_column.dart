import 'dart:math' as math;
import 'dart:ui';

import '../../core/ink_erase.dart';
import '../../l10n/l10n.dart';
import 'study_document.dart';

Rect studyOriginalPaper(StudyCard card, double aspect) {
  final height = card.collapsed ? card.expandedH : card.contentRect.height;
  final area = Rect.fromLTWH(
    card.contentRect.left,
    card.contentRect.top + 36,
    card.contentRect.width,
    math.max(1, height - (card.type == 'pdfdoc' ? 72 : 36)),
  );
  final width = math.min(area.width, area.height * aspect);
  return Rect.fromCenter(
    center: area.center,
    width: width,
    height: width / aspect,
  );
}

extension StudyPDFColumn on StudyDocument {
  void erasePDFInk(StudyCard card,int page,double aspect,List<Offset> trail,Size size,double radius,String mode){
    final eraser=InkEraser(trail,size,radius,mode);
    final cut=<String,List<StudyStroke>>{};
    for(final s in inkOnCard(card.pdfColumn.isEmpty?card.id:card.pdfColumn)){
      if(!editable(s.layer)||s.space!=InkSpace.pdf||s.page!=page)continue;
      final parts = eraser.forStroke(s.width).clipSamples(
        s.points,
        position: (p) => p.p,
        interpolate: InkPoint.lerp,
        bounds: s.bounds,
      );
      if(parts.length==1&&identical(parts.first,s.points))continue;
      cut[s.id]=[for(final part in parts)s.withPoints(part,id:studyId())];
    }
    if(cut.isEmpty)return;
    checkpoint();
    strokes=[for(final s in strokes)if(cut.containsKey(s.id))...cut[s.id]! else s];
    changed();
  }

  List<StudyCard> pdfPages(String root) =>
      cards.where((c) => c.pdfColumn == root && c.type == 'pdf').toList()
        ..sort((a, b) => a.page.compareTo(b.page));

  void beginPDFColumn(StudyCard root) {
    if (root.type != 'pdfdoc' ||
        !cards.contains(root) ||
        !canTransformCard(root)) {
      throw const FormatException('请先解锁文档和批注图层');
    }
    if (!canAddObjects(root.pageCount - pdfPages(root.id).length)) {
      throw FormatException(l10n.studyPdfExpansionLimit);
    }
    if (root.pdfColumn == root.id) return;
    checkpoint();
    root.pdfColumn = root.id;
    if (!root.collapsed) root.expandedH = root.rect.height;
    root.collapsed = true;
    root.rect = Rect.fromLTWH(
      root.rect.left,
      root.rect.top,
      root.rect.width,
      60,
    );
    changed();
  }

  void appendPDFPage(StudyCard root, int page, Map data) {
    if (!cards.contains(root) || root.pdfColumn != root.id) return;
    final pages = pdfPages(root.id);
    if (pages.any((c) => c.page == page)) return;
    if (!canAddObjects()) {
      throw FormatException(l10n.studyPdfExpansionLimit);
    }
    if (!canTransformCard(root) || pages.any((c) => !canTransformCard(c))) {
      throw const FormatException('请先解锁文档和批注图层');
    }
    final aspect = (data['width'] as num) / (data['height'] as num);
    if (!aspect.isFinite || aspect <= 0 || page < 1 || page > root.pageCount) {
      throw const FormatException('PDF 页面尺寸或页码无效');
    }
    final before = pages.where((c) => c.page < page).lastOrNull;
    final top = (before?.rect.bottom ?? root.rect.bottom) + 24;
    final card = StudyCard(
      id: studyId(),
      type: 'pdf',
      layer: root.layer,
      rect: Rect.fromLTWH(
        root.rect.left,
        top,
        root.rect.width,
        root.rect.width / aspect + 36,
      ),
      title: root.title,
      source: root.source,
      documentId: root.documentId,
      path: '${data['file']}',
      text: '${data['text'] ?? ''}',
      textBoxes: (data['boxes'] as List? ?? []).cast<Map>(),
      page: page,
      pageCount: root.pageCount,
      pageAspect: aspect,
      pdfColumn: root.id,
    );
    var nextTop = card.rect.bottom + 24;
    for (final after in pages.where((c) => c.page > page)) {
      final old = after.rect;
      transformCards(
        {after.id},
        old,
        Rect.fromLTWH(root.rect.left, nextTop, old.width, old.height),
      );
      nextTop = after.rect.bottom + 24;
    }
    cards.add(card);
    changed();
  }

  void collapsePDFColumn(String id) {
    final root = cards
        .where((c) => c.id == id && c.type == 'pdfdoc')
        .firstOrNull;
    if (root == null) throw const FormatException('主文档已删除，请先撤销删除');
    final pages = pdfPages(id);
    if (!canTransformCard(root) || pages.any((c) => !canTransformCard(c))) {
      throw const FormatException('请先解锁文档和批注图层');
    }
    checkpoint();
    final byId = {for (final p in pages) p.id: p};
    connections = [
      for (final c in connections)
        c.copy(
          from: byId.containsKey(c.from) ? root.id : c.from,
          to: byId.containsKey(c.to) ? root.id : c.to,
        ),
    ]..removeWhere((c) => c.from == c.to);
    cards.removeWhere((c) => byId.containsKey(c.id));
    root.pdfColumn = '';
    root.collapsed = false;
    root.rect = Rect.fromLTWH(
      root.rect.left,
      root.rect.top,
      root.rect.width,
      math.max(240, root.expandedH),
    );
    changed();
  }
}
