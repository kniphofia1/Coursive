import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'canvas_arrangement.dart';
import 'canvas_ports.dart';
import 'study_document.dart';
import 'study_history.dart' show captureTransform;
import 'study_transform.dart';

/// Resize the dominant local dimension to match a rotated visual extent.
/// The visual top-left stays put. Ink follows the same content origin as a grip.
Rect _frame(StudyCard card, Rect target, Arrangement action) {
  final bounds = card.visualBounds;
  final width = action == Arrangement.equalWidth;
  if (!width && action != Arrangement.equalHeight) {
    return card.rect.shift(target.topLeft - bounds.topLeft);
  }
  final cos = math.cos(card.rotation).abs(),
      sin = math.sin(card.rotation).abs();
  final delta =
      (width ? target.width - bounds.width : target.height - bounds.height) /
      math.max(cos, sin);
  final growWidth = width == (cos >= sin);
  final w = (card.rect.width + (growWidth ? delta : 0)).clamp(24.0, 100000.0);
  final h = (card.rect.height + (growWidth ? 0 : delta)).clamp(24.0, 100000.0);
  final center =
      bounds.topLeft + Offset((w * cos + h * sin) / 2, (w * sin + h * cos) / 2);
  return Rect.fromCenter(center: center, width: w, height: h);
}

// A physical stroke can span many 65-sample chunks, including fragments
// left by the eraser. Never distribute those fragments separately.
Map<String, List<StudyStroke>> _gestures(StudyDocument d, Set<String> ids) {
  final groups = <String, List<StudyStroke>>{};
  if (ids.isEmpty) return groups;
  for (final stroke in d.selectedInk(const {}, ids)) {
    if (stroke.anchor.isEmpty && stroke.points.isNotEmpty) {
      (groups[stroke.gesture] ??= []).add(stroke);
    }
  }
  return groups;
}

int arrangementCount(EditingBase owner) {
  final d = owner.document!;
  final cards = d
      .cardsById(owner.selection)
      .where((c) => _movable(d, c))
      .length;
  final strokes = _gestures(
    d,
    owner.detail.strokeIds,
  ).values.where((group) => group.every((s) => d.editable(s.layer)));
  return cards + strokes.length;
}

bool _movable(StudyDocument d, StudyCard c) =>
    c.onCanvas &&
    d.canTransformCard(c) &&
    d.inkOnCard(c.id).every((s) => d.editable(s.layer));

bool arrangeSelection(
  StudyDocument d,
  Set<String> selection,
  Arrangement action, {
  Set<String> strokeIds = const {},
}) {
  final cards = d.cardsById(selection).where((c) => _movable(d, c)).toList();
  final groups = _gestures(
    d,
    strokeIds,
  ).values.where((group) => group.every((s) => d.editable(s.layer))).toList();
  if (cards.length + groups.length < 2) return false;
  final source = [
    for (final c in cards) c.visualBounds,
    for (final group in groups)
      group.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)),
  ];
  final frames = arrangeBounds(source, action);
  return _place(d, cards, groups, source, frames, action);
}

bool _place(
  StudyDocument d,
  List<StudyCard> cards,
  List<List<StudyStroke>> groups,
  List<Rect> source,
  List<Rect> frames,
  Arrangement action,
) {
  final changes = <StudyCard, Rect>{};
  for (final (i, card) in cards.indexed) {
    final r = _frame(card, frames[i], action);
    if ((r.topLeft - card.rect.topLeft).distance > 1e-7 ||
        (r.bottomRight - card.rect.bottomRight).distance > 1e-7) {
      changes[card] = r;
    }
  }
  final free = <StudyStroke, StudyStroke>{};
  for (final (i, group) in groups.indexed) {
    final from = source[cards.length + i], to = frames[cards.length + i];
    if (from == to || from.isEmpty) continue;
    // Equal size scales the entire handwriting gesture uniformly, including
    // its nib width. Use the same scale bounds as the transform grips.
    var scale = math
        .max(to.width / from.width, to.height / from.height)
        .clamp(1.0, 20.0);
    for (final s in group) {
      scale = math.min(scale, s.maxScale);
    }
    if (scale == 1 && to.topLeft == from.topLeft) continue;
    for (final s in group) {
      free[s] = s.withPoints(
        s.mappedPoints((p) => to.topLeft + (p - from.topLeft) * scale),
        width: s.scaledWidth(scale),
      );
    }
  }
  // World annotations on ordinary shapes travel with the shape's origin.
  // Paper samples are immutable and never enter this world-space operation.
  for(final e in changes.entries){
    final c=e.key;
    if(c.markdownReader||c.type=='pdf'||c.type=='pdfdoc')continue;
    final next=c.copy()..rect=e.value;
    final delta=StudyCardTransform(next).toWorld(Offset.zero)-StudyCardTransform(c).toWorld(Offset.zero);
    for(final s in d.inkOnCard(c.id).where((s)=>s.space==InkSpace.world)){
      free[s]=s.withPoints(s.mappedPoints((p)=>p+delta));
    }
  }
  if (changes.isEmpty && free.isEmpty) return false;
  d.checkpointTransform([for(final c in changes.keys)captureTransform(c)],free.keys.toList());
  for (final entry in changes.entries) {
    final card = entry.key;
    final transform = StudyCardTransform(card);

    if (card.derivedAsideCard) card.settledPlacement = true;
    card.expandedH = transform.expandedHeightForFrame(entry.value);
    card.rect = entry.value;
  }
  for (final entry in free.entries) {
    d.strokes[d.strokeSlot(entry.key.id)] = entry.value;
  }
  d.changed();
  return true;
}

/// Geometry includes pending edits. Ignore responses after a reload, local
/// mutation or selection change. The daemon never saves this preview.
Future<void> tidySelection(EditingBase owner, String mode) async {
  final d = owner.document!;
  final selected = {...owner.selection};
  final revision = d.revision, edit = d.edit, canvas = owner.canvasId;
  final sections = {
    for (final c in d.cardsById(selected))
      if (c.isSection) c.id,
  };
  final cards = [
    for (final c in d.cards)
      if (!c.isSection &&
          (selected.contains(c.id) || sections.contains(c.sectionId)) &&
          _movable(d, c))
        c,
  ];
  if (cards.isEmpty) return;
  final moving = {for (final c in cards) c.id};
  final parents = {for (final c in cards) c.sectionId};
  final frames = [for (final c in cards) c.visualBounds];
  final origin = frames.reduce((a, b) => a.expandToInclude(b)).topLeft;
  Map<String, dynamic> box(Rect r) => {
    'x': r.left,
    'y': r.top,
    'w': r.width,
    'h': r.height,
  };
  final result = await owner.widget.api.layoutCanvas(canvas, {
    'mode': mode,
    'origin': {'x': origin.dx, 'y': origin.dy},
    'items': [
      for (final c in cards) {'id': c.id, ...box(c.visualBounds)},
    ],
    'obstacles': [
      for (final c in d.cards)
        if (c.onCanvas &&
            d.visible(c.layer) &&
            !moving.contains(c.id) &&
            !parents.contains(c.id))
          box(c.visualBounds),
      for (final o in d.pluginObjects) box(o.rect),
      for (final s in d.strokes)
        if (s.anchor.isEmpty && d.strokeVisible(s) && !s.bounds.isEmpty)
          box(s.bounds),
    ],
  });
  if (!owner.mounted ||
      d != owner.document ||
      owner.canvasId != canvas ||
      d.edit != edit ||
      d.revision != revision ||
      owner.selection.length != selected.length ||
      !owner.selection.containsAll(selected)) {
    return;
  }
  Rect resolve(StudyCard c) {
    final item = result[c.id] as Map;
    final p = Offset(
      (item['x'] as num).toDouble(),
      (item['y'] as num).toDouble(),
    );
    if (!p.isFinite) throw FormatException(l10n.studySelectionChanged);
    return p & c.visualBounds.size;
  }

  if (_place(
    d,
    cards,
    const [],
    frames,
    cards.map(resolve).toList(),
    Arrangement.left,
  )) {
    _refresh(owner);
  }
}

void applyArrangement(EditingBase owner, StudyDocument d, Arrangement action) {
  if (!owner.mounted ||
      d != owner.document ||
      owner.selectionBusy ||
      !arrangeSelection(
        d,
        owner.selection,
        action,
        strokeIds: owner.detail.strokeIds,
      )) {
    return;
  }
  _refresh(owner);
}

void _refresh(EditingBase owner) {
  owner.selectionBounds = owner.boundsOfSelection();
  if (owner.selectionReady && owner.selectionBounds != null) {
    owner.setSelectionCrop(
      owner.selectionBounds!,
      owner.rectCorners(owner.selectionBounds!),
    );
  }
  owner.refreshSelection();
}

(String, IconData) arrangementLabel(Arrangement item) => switch (item) {
  Arrangement.left => (l10n.studyCanvasLeft, Icons.align_horizontal_left),
  Arrangement.centerX => (
    l10n.studyCanvasCenterX,
    Icons.align_horizontal_center,
  ),
  Arrangement.right => (l10n.studyCanvasRight, Icons.align_horizontal_right),
  Arrangement.top => (l10n.studyCanvasTop, Icons.align_vertical_top),
  Arrangement.centerY => (l10n.studyCanvasCenterY, Icons.align_vertical_center),
  Arrangement.bottom => (l10n.studyCanvasBottom, Icons.align_vertical_bottom),
  Arrangement.distributeX => (
    l10n.studyCanvasDistributeX,
    Icons.horizontal_distribute,
  ),
  Arrangement.distributeY => (
    l10n.studyCanvasDistributeY,
    Icons.vertical_distribute,
  ),
  Arrangement.equalWidth => (l10n.studyCanvasWidth, Icons.swap_horiz),
  Arrangement.equalHeight => (l10n.studyCanvasHeight, Icons.swap_vert),
};
