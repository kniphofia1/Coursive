import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'canvas_arrangement.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'study_document.dart';
import 'study_history.dart' show captureTransform;
import 'study_interaction_widgets.dart' show actionBarButtonStyle;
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
  final cards = d.cardsById(owner.selection).where((c) => _movable(d, c)).length;
  final strokes = _gestures(d, owner.detail.strokeIds).values
      .where((group) => group.every((s) => d.editable(s.layer)));
  return cards + strokes.length;
}

bool _movable(StudyDocument d, StudyCard c) =>
    c.onCanvas &&
    d.canTransformCard(c) &&
    d.inkOnCard(c.id).every((s) => d.editable(s.layer));

bool _canArrange(EditingBase owner) => !owner.selectionBusy && arrangementCount(owner) >= 2;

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
  if (changes.isEmpty && free.isEmpty) return false;
  final attached = d.selectedInk({
    for (final c in changes.keys) c.id,
  }, const {});
  d.checkpointTransform(
    [for (final c in changes.keys) captureTransform(c)],
    [...attached, ...free.keys],
  );
  final translation = <String, Offset>{};
  for (final entry in changes.entries) {
    final card = entry.key;
    final transform = StudyCardTransform(card);
    final origin = transform.toWorld(Offset.zero);
    if (card.derivedAsideCard) card.settledPlacement = true;
    card.expandedH = transform.expandedHeightForFrame(entry.value);
    card.rect = entry.value;
    translation[card.id] = transform.toWorld(Offset.zero) - origin;
  }
  for (final stroke in attached) {
    final delta = translation[stroke.anchor]!;
    if (delta.distanceSquared > 1e-14) {
      d.strokes[d.strokeSlot(stroke.id)] = stroke.withPoints(
        stroke.mappedPoints((p) => p + delta),
      );
    }
  }
  for (final entry in free.entries) {
    d.strokes[d.strokeSlot(entry.key.id)] = entry.value;
  }
  d.changed();
  return true;
}

void _apply(EditingBase owner, StudyDocument d, Arrangement action) {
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
  owner.selectionBounds = owner.boundsOfSelection();
  if (owner.selectionReady && owner.selectionBounds != null) {
    owner.setSelectionCrop(
      owner.selectionBounds!,
      owner.rectCorners(owner.selectionBounds!),
    );
  }
  owner.refreshSelection();
}

(String, IconData) _button(Arrangement item) => switch (item) {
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
  Arrangement.grid => (l10n.studyCanvasGrid, Icons.grid_view_rounded),
};

Widget arrangementMenu(EditingBase owner) {
  final d = owner.document!;
  return PopupMenuButton<Arrangement>(
    key: const ValueKey('canvas-arrange-menu'),
    tooltip: l10n.studyCanvasArrange,
    enabled: _canArrange(owner),
    style: actionBarButtonStyle(owner.context),
    icon: const Icon(Icons.dashboard_customize_outlined, size: 16),
    itemBuilder: (_) => [
      for (final action in Arrangement.values)
        PopupMenuItem(
          value: action,
          child: Row(
            children: [
              Icon(_button(action).$2, size: 18),
              const SizedBox(width: 12),
              Text(_button(action).$1),
            ],
          ),
        ),
    ],
    onSelected: (action) => _apply(owner, d, action),
  );
}

class ArrangementBar extends StatelessWidget {
  const ArrangementBar(this.owner, {super.key});
  final EditingBase owner;
  @override
  Widget build(BuildContext context) {
    final d = owner.document!;
    final count = arrangementCount(owner);
    final enabled = !owner.selectionBusy && count >= 2;
    final chrome = owner.chrome;
    return Material(
      key: owner.cardActionsKey,
      color: chrome.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: chrome.line),
      ),
      elevation: 2,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Text(
                l10n.studyCanvasMovableCount(count),
                style: TextStyle(
                  color: chrome.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            for (final action in Arrangement.values) ...[
              if (const [
                Arrangement.top,
                Arrangement.distributeX,
                Arrangement.equalWidth,
                Arrangement.grid,
              ].contains(action))
                Container(width: 1, height: 16, color: chrome.line),
              IconButton(
                key: ValueKey('canvas-arrange-${action.name}'),
                tooltip: _button(action).$1,
                style: canvasToolFeedback(context, color: chrome.inkSoft),
                iconSize: 17,
                visualDensity: VisualDensity.compact,
                icon: Icon(_button(action).$2),
                onPressed: enabled ? () => _apply(owner, d, action) : null,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
