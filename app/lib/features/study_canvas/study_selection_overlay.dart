import 'canvas_config.dart';
import 'canvas_ports.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'canvas_action_menu.dart';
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

  List<Widget> _selectionButtons({StudyCard? directCard}) =>
      primaryCanvasActions(canvasScope, directCard:directCard);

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
