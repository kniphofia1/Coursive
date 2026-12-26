import 'study_transform.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';

import 'package:flutter/services.dart';

import 'study_document.dart';

mixin StudyInteraction on EditingBase {
  @override
  void updateEraserCursor(Offset local) {
    canvasScope.input.eraserCursor = local;
    canvasScope.input.cursorRadius = canvasScope.tools.eraserSize;
    canvasScope.input.cursor.value++;
  }

  @override
  void eraseAt(Offset a, Offset b) {
    final d = document!;
    final warned = d.cutLimited;
    final hit = canvasScope.tools.eraserMode == 'stroke'
        ? d.eraseWhole(a, b, canvasScope.tools.eraserSize / d.zoom)
        : d.erase(a, b, canvasScope.tools.eraserSize / d.zoom);
    if (!warned && d.cutLimited) toast(l10n.studyCanvasEraseLimit, kind: ToastKind.warning);
    if (hit) canvasScope.viewport.visibility.pictures.scheduleErase();
  }

  @override
  void startErase(Offset local, Offset p, {StudyStroke? prefix}) {
    document!.beginErase(prefix: prefix);
    if (selectionReady || selection.isNotEmpty) {
      update(() {
        selectionReady = false;
        selection.clear();
      });
    }
    regionSelection = null;
    detail.clear();
    canvasScope.input.contacts.last = p;
    canvasScope.input.eraserLasso.clear();
    if (canvasScope.tools.eraserMode == 'lasso') {
      canvasScope.input.eraserLasso.add(p);
    } else {
      eraseAt(p, p);
    }
    updateEraserCursor(local);
  }

  @override
  void finishSelection(Offset end) {
    final d = document!, rectangle = Rect.fromPoints(canvasScope.input.lasso.first, end);
    final polygon = lassoRectangle
        ? rectCorners(rectangle)
        : [...canvasScope.input.lasso, if (canvasScope.input.lasso.last != end) end];
    if (polygon.length < 3) return;
    final r = pointsBounds(polygon);
    if (r.width * d.zoom < 5 || r.height * d.zoom < 5) return;
    groupTransform = false;
    setRegionSelection(r, polygon);
    if (captureLasso) unawaited(captureRegionCard());
  }

  @override
  void setRegionSelection(Rect r, List<Offset> polygon, {bool keepCrop = false}) {
    final d = document!;
    detail.clear();
    if (selectionKinds.contains(StudySelectionKind.ink)) {
      detail.strokeIds.addAll(d.strokesInPolygon(polygon));
    }
    selection.clear();
    for (final card in d.cardsInLasso(polygon, r)) {
      if (selectionKinds.contains(studyCardSelectionKind(card))) {
        selection.add(card.id);
      }
    }
    setSelectionCrop(r, polygon);
    if (keepCrop || captureLasso) {
      cropOnly = true;
      return;
    }
    if (selection.length == 1 && detail.strokeIds.isEmpty) {
      detail.clear();
      final card = d.cardById(selection.single)!;
      selectionPolygon = card.corners;
      selectionBounds = regionSelection = card.visualBounds;
      detail.region = regionSelection;
      cropOnly = false;
      return;
    }
    cropOnly = selection.isEmpty && detail.strokeIds.isEmpty;
    if (cropOnly) clearSelection();
  }

  // Keep the attachment and its handles on the same area, even if the lasso
  // intersects only part of a stroke or document.
  @override
  void setSelectionCrop(Rect region, List<Offset> polygon) {
    selectionPolygon = List<Offset>.of(polygon);
    regionSelection = region;
    selectionBounds = region;
    detail.region = region;
    // A resized region is a different picture.
    selectionReady = true;
    canvasScope.input.cursor.value++;
  }

  @override
  Rect? boundsOfSelection() {
    final d = document!;
    final bounds = [
      for (final id in detail.strokeIds) if(d.strokeById(id) case final s?) d.worldStroke(s).bounds,
      for (final id in selection) ?d.cardById(id)?.visualBounds,
    ];
    return bounds.isEmpty ? null : bounds.reduce((a, b) => a.expandToInclude(b));
  }

  @override
  void styleInk(Rect bounds, {int? color, double? width}) {
    final d = document!;
    final ink = d.selectedInk(const {}, detail.strokeIds).where((s) => d.editable(s.layer)).toList();
    if (ink.isEmpty) return;
    d.checkpointTransform(const [], ink);
    d.transformInk(detail.strokeIds, bounds, bounds, color: color, width: width);
    canvasScope.input.cursor.value++;
    update(() {});
  }

  @override
  void duplicateSelection({Offset? offset}) {
    final d = document!;
    final bounds = selectionBounds ?? boundsOfSelection();
    if (bounds == null) return;
    final cards = d.cardsById(sectionGraph(d,selection)).where((c) => c.duplicable).toList();
    final cardIds = {for (final c in cards) c.id: studyId()};
    final ink = d.selectedInk(cardIds.keys.toSet(), detail.strokeIds);
    if (cards.isEmpty && ink.isEmpty) return;
    if (!d.canAddObjects(cards.length) ||
        d.strokes.length + ink.length > 29000 ||
        d.inkPointCount + ink.fold<int>(0, (n, s) => n + s.points.length) > 490000) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    if (d.strokes.length + ink.length > 29000 ||
        d.inkPointCount + ink.fold<int>(0, (n, s) => n + s.points.length) > 490000) {
      toast(l10n.studyInkLimit, kind: ToastKind.warning);
      return;
    }
    if (!d.editable(d.activeLayer)) {
      toast(l10n.studyLayerUnavailable, kind: ToastKind.warning);
      return;
    }
    d.checkpoint();
    final direct = canvasScope.tools.activeTool != StudyTool.region;
    final delta =
        offset ??
        (canvasScope.viewport.visibleWorld.contains(bounds.center)
            ? Offset(28 / d.zoom, 28 / d.zoom)
            : canvasScope.viewport.visibleWorld.center - bounds.center);
    final gestureIds = {for (final s in ink) s.gesture: studyId()};
    final copies=<String,StudyStroke>{};
    final edges=[for(final edge in d.connectionsFor(cardIds.keys))
      if(cardIds.containsKey(edge.from)&&cardIds.containsKey(edge.to))
        StudyConnection.fromJson({...edge.json(),'id':studyId(),'from':cardIds[edge.from],'to':cardIds[edge.to]})];
    detail.clear();
    selection.clear();
    for (final card in cards) {
      final copy = card.copy(id: cardIds[card.id])
        ..sectionId = cardIds[card.sectionId] ?? ''
        ..pdfColumn = cardIds[card.pdfColumn] ?? ''
        ..layer = d.activeLayer
        ..positionLocked = false
        ..rect = card.rect.shift(delta);
      d.cards.add(copy);
      selection.add(copy.id);
    }
    for (final s in ink) {
      final copy = s.withPoints(
        s.space==InkSpace.world?s.mappedPoints((p) => p + delta):s.points,
        id: studyId(),
        layer: d.activeLayer,
        gesture: gestureIds[s.gesture],
        anchor: cardIds[s.anchor],
      );
      copies[s.id]=copy;
      d.strokes.add(copy);
      if (!direct || !selection.contains(copy.anchor)) {
        detail.strokeIds.add(copy.id);
      }
    }
    d.review.duplicate(copies);
    d.connections.addAll(edges);
    canvasScope.tools.activeTool = direct ? StudyTool.select : StudyTool.region;
    selectionBounds = boundsOfSelection();
    selectionPolygon = [];
    regionSelection = direct ? null : selectionBounds;
    detail.region = regionSelection;
    selectionReady = !direct && (selection.length != 1 || detail.strokeIds.isNotEmpty);
    cropOnly = false;
    groupTransform = false;
    d.changed();
  }

  @override
  void deleteSelection() => removeCards(selection, includeSelectedInk: true);

  @override
  void removeCards(Set<String> ids, {bool includeSelectedInk = false}) {
    if (ids.contains(canvasScope.media.recordingCard)) unawaited(canvasScope.media.finishRecording());
    final d = document!;
    final cards = d.cards.where((c) => ids.contains(c.id) && d.canRemoveCard(c)).map((c) => c.id).toSet();
    final selected = Set<String>.of(cards);
    cards.addAll(d.cards.where((c) => selected.contains(c.pdfColumn)).map((c) => c.id));
    final ink = d.strokes
        .where(
          (s) =>
              d.editable(s.layer) &&
              ((includeSelectedInk && detail.strokeIds.contains(s.id)) || cards.contains(s.anchor)),
        )
        .map((s) => s.id)
        .toSet();
    if (cards.isEmpty && ink.isEmpty) return;
    ink.addAll(d.review.expand(ink));
    d.checkpoint();
    if (cards.contains('lecture')) unawaited(widget.ctl.pause());
    for(final c in d.cards) {
      if(cards.contains(c.sectionId))c.sectionId='';
    }
    d.cards.removeWhere((c) => cards.contains(c.id));
    d.strokes.removeWhere((s) => ink.contains(s.id));
    d.connections.removeWhere((c) => cards.contains(c.from) || cards.contains(c.to));
    selection.clear();
    detail.clear();
    selectionReady = false;
    selectionBounds = null;
    regionSelection = null;
    d.changed();
  }

  @override
  void clearSelection() => update(() {
    selectionReady = false;
    selectionBounds = null;
    regionSelection = null;
    selection.clear();
    detail.clear();
    canvasScope.input.cursor.value++;
  });

  @override
  bool get hasSelectedImage => document!.cards.any(
    (card) =>
        selection.contains(card.id) &&
        (card.type == 'image' || (const {'pdf', 'pdfdoc'}.contains(card.type) && card.text.trim().isEmpty)),
  );

  /// What the selection binds, one entry per source, as the composer names it.
}
