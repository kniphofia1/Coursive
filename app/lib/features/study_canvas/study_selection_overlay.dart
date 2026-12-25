import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../l10n/l10n.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_arrangement.dart';
import 'study_card.dart';
import 'study_document.dart';
import 'study_interaction_widgets.dart';
import 'study_selection_geometry.dart';

mixin StudySelectionOverlay on EditingBase {
  bool get _showSelectionControls =>
      selectionTransform.transformSession == null &&
      !selectionDragging &&
      (selectionReady ||
          ((canvasScope.tools.activeTool == StudyTool.select ||
                  canvasScope.tools.activeTool == StudyTool.region) &&
              wholeCardSelected));

  @override
  void measureSelectionControls() {
    if (selectionMeasurePending || !_showSelectionControls) return;
    selectionMeasurePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      selectionMeasurePending = false;
      if (!mounted || !_showSelectionControls) return;
      final surface = canvasScope.input.inputSurface.currentContext?.findRenderObject() as RenderBox?;
      if (surface == null || !surface.hasSize) return;
      final obstacles = <Rect>[];
      for (final key in [canvasScope.bars.dockKey, canvasScope.bars.zoomKey, canvasScope.bars.shelfKey]) {
        final box = key.currentContext?.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize && box.attached) {
          obstacles.add(surface.globalToLocal(box.localToGlobal(Offset.zero)) & box.size);
        }
      }
      if (!listEquals(obstacles, selectionObstacles)) {
        selectionObstacles = obstacles;
        if (selectionReady) {
          update(() {});
        } else {
          selectionTransform.controls.value++;
        }
      }
    });
  }

  Rect? get _selectionMenuAnchor {
    final crop = selectionBounds;
    if (crop == null) return null;
    final ink = document!.linkedInkBounds(detail.strokeIds);
    var anchor = crop;
    if (regionCanTransform && (groupTransform || singleFrameCard != null)) {
      anchor = Rect.fromLTRB(crop.left, crop.top - 54 / document!.zoom, crop.right, crop.bottom);
    }
    return ink == null ? anchor : anchor.expandToInclude(ink);
  }

  @override
  Rect? selectionMenuRect() {
    final r = _selectionMenuAnchor;
    if (r == null) return null;
    final d = document!;
    final viewport = Rect.fromLTRB(
      12,
      canvasScope.bars.topBarsBottom + 12,
      math.max(12, canvasScope.viewport.size.width - 12),
      math.max(canvasScope.bars.topBarsBottom + 12, canvasScope.viewport.size.height - 12),
    );
    final size = Size(
      math.min(_actionBarWidth(_selectionButtons().length, _regionFirstActionWidth), viewport.width),
      _actionSize,
    );
    final position = studyFloatingPosition(
      Rect.fromPoints(r.topLeft * d.zoom + d.camera, r.bottomRight * d.zoom + d.camera),
      viewport,
      selectionObstacles,
      size,
    );
    return position == null ? null : position & size;
  }

  @override
  Widget selectionToolbar({bool docked = false}) {
    if (canvasScope.tools.activeTool != StudyTool.region ||
        !selectionReady ||
        selectionBounds == null ||
        (selectionDragging || selectionTransform.transformSession != null)) {
      return const SizedBox.shrink();
    }
    final r = _selectionMenuAnchor!;
    return AnimatedBuilder(
      animation: canvasScope.viewport.cameraRevision,
      builder: (context, _) {
        final d = document!;
        final anchor = Rect.fromPoints(r.topLeft * d.zoom + d.camera, r.bottomRight * d.zoom + d.camera);
        final child = CanvasAppear(key: selectionMenuKey, child: selectionBar());
        // No room beside the selection: the bar waits below the canvas.
        if (docked) return Center(child: child);
        return Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: CanvasFloatingLayout(anchor, canvasScope.bars.topBarsBottom, selectionObstacles),
            child: child,
          ),
        );
      },
    );
  }

  static const _actionSize = 44.0;
  double get _regionFirstActionWidth => 58;
  double _actionBarWidth(int count, double firstActionWidth) => (count - 1) * _actionSize + firstActionWidth;

  List<Widget> _selectionButtons({StudyCard? directCard}) {
    final card = directCard ?? singleFrameCard;
    final region = card == null;
    final ink = detail.strokeIds.isNotEmpty;
    final duplicate = canDuplicateSelection;
    return [
      CanvasBarAction(
        label: l10n.studyAskAI,
        icon: Icons.auto_awesome_outlined,
        tooltip: l10n.studyAskHint,
        onPressed: () => unawaited(ask()),
      ),
      if (region && !widget.standalone && !ink)
        CanvasBarAction(
          icon: Icons.crop_rounded,
          tooltip: l10n.studyExcerptHint,
          onPressed: selectionBusy ? null : () => unawaited(captureRegionCard()),
        ),
      if ((region && !duplicate && !ink) || (selectionReady && linkStart != null))
        CanvasBarAction(
          icon: linkStart == null ? Icons.link_rounded : Icons.add_link_rounded,
          tooltip: linkStart == null ? l10n.studyRelateHint : l10n.studyRelateHereHint,
          onPressed: selectionBusy ? null : () => selectionJob(linkSelection),
        ),
      if (region && groupSelected && arrangementCount(this) >= 2) arrangementMenu(this),
      if (region && groupSelected && regionCanTransform)
        CanvasBarAction(
          icon: groupTransform ? Icons.check : Icons.aspect_ratio,
          tooltip: groupTransform ? l10n.commonFinished : l10n.studyTransformSelection,
          onPressed: () => update(() {
            groupTransform = !groupTransform;
            selectionBounds = groupTransform ? boundsOfSelection() : regionSelection;
            canvasScope.input.cursor.value++;
          }),
        ),
      if (ink)
        PopupMenuButton<int>(
          tooltip: l10n.studySelectionColor,
          style: actionBarButtonStyle(context),
          icon: const Icon(Icons.palette_outlined, size: 16),
          itemBuilder: (_) => [
            for (final c in penPalette.take(20))
              PopupMenuItem(
                value: c,
                child: Row(
                  children: [
                    Icon(Icons.circle, color: Color(c)),
                    const SizedBox(width: 12),
                    Text('#${(c & 0xffffff).toRadixString(16).padLeft(6, '0')}'),
                  ],
                ),
              ),
          ],
          onSelected: (c) {
            final r = selectionBounds;
            if (r == null) return;
            styleInk(r, color: c);
          },
        ),
      if (ink && !widget.standalone)
        CanvasBarAction(
          icon: Icons.text_fields,
          tooltip: l10n.studyRecognizeInk,
          onPressed: selectionBusy ? null : () => selectionJob(recognizeSelectedInk),
        ),
      if (duplicate && !canvasScope.repository.importing && document!.editable(document!.activeLayer))
        CanvasBarAction(
          icon: Icons.copy_all_outlined,
          tooltip: l10n.studyDuplicateCard,
          onPressed: selectionBusy ? null : duplicateSelection,
        ),
      if (card != null) ...cardSelectionActions(card),
      if (!widget.standalone) canvasScope.transfer.snapshotDragHandle(),
      selectionActions(directCard: card),
    ];
  }

  @override
  Widget selectionBar({StudyCard? directCard}) => _floatingActionBar(
    key: ValueKey(directCard == null ? 'study-selection-bar' : 'study-card-selection-bar'),
    actions: _selectionButtons(directCard: directCard),
    firstActionWidth: _regionFirstActionWidth,
  );

  Widget _floatingActionBar({
    required Key key,
    required List<Widget> actions,
    double firstActionWidth = _actionSize,
  }) {
    final chrome = StudyChrome.of(context);
    return SizedBox(
      key: key,
      height: _actionSize,
      width: math.min(
        _actionBarWidth(actions.length, firstActionWidth),
        math.max(0, canvasScope.viewport.size.width - 24),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            height: 32,
            width: double.infinity,
            child: Material(
              elevation: canvasScope.bars.dark ? 0 : 1,
              shadowColor: chrome.shadow,
              surfaceTintColor: Colors.transparent,
              color: chrome.surface,
              shape: StadiumBorder(side: BorderSide(color: chrome.line)),
            ),
          ),
          Material(
            type: MaterialType.transparency,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final (i, action) in actions.indexed)
                    SizedBox(
                      width: i == 0 ? firstActionWidth : _actionSize,
                      height: _actionSize,
                      child: action,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
