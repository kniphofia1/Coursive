import 'canvas_commands.dart' show openCanvasCommands;
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'study_canvas_cards.dart';
import 'study_widget_card.dart';
import 'widget_cover.dart';
import 'study_plugin_ui.dart';
import '../../core/platform_drop_target.dart';
import '../../core/ui_slots.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'canvas_ink_pictures.dart';
import 'canvas_snap.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'study_agent_ui.dart';
import 'study_canvas_paint.dart';
import 'study_document.dart';
import 'study_drawer.dart';
import 'study_edge_dock.dart';
import 'evidence_painter.dart';
import 'study_interaction_widgets.dart';
import 'study_viewport_culling.dart';
import 'transient_transform_layer.dart';

class SceneRenderer extends SceneBase with CanvasCards, StudyPlugins {
  SceneRenderer(super.canvasScope);

  @override
  /// Enabled plugins and whether one offers a canvas tool, read in [canvasScope.mount.build].
  Set<String> enabledPlugins = const {};
  @override
  bool pdfPageCard(StudyCard c) =>
      c.type == 'pdf' &&
      canvasScope.reader.inlinePDF &&
      c.pdfColumn.isNotEmpty &&
      document!.cardById(c.pdfColumn)?.type == 'pdfdoc';
  @override
  final cardHeaderActions = <String, GlobalKey>{};
  final _revision = ValueNotifier(0), _liveInk = ValueNotifier(0);
  final _drawerLayout = ValueNotifier(0);
  @override
  ValueListenable<int> get revision => _revision;
  @override
  Listenable get liveInk => _liveInk;
  @override
  void invalidateScene() => _revision.value++;
  @override
  void repaintInk() => _liveInk.value++;
  @override
  void dispose() {
    _drawerLayout.dispose();
    _liveInk.dispose();
    _revision.dispose();
  }

  @override
  final capture = GlobalKey();
  @override
  final int cardTextEpoch = 0;

  @override
  Widget buildWorkspace(BuildContext context) {
    if (canvasScope.repository.persistence.loadError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('画布打开失败：${canvasScope.repository.persistence.loadError}'),
            TextButton(onPressed: canvasScope.repository.loadDocument, child: const Text('重试')),
          ],
        ),
      );
    }
    final d = document;
    if (d == null) return const Center(child: CircularProgressIndicator());
    final dense = studyDenseScene(d);
    for (final card in d.derivedCards) {
      if (card.derivedAsideCard && card.collapsed && card.unfoldedLayoutWidth == null) {
        fitFoldedAside(card);
      }
    }
    enabledPlugins = activePlugins();
    // Renderer availability changes independently of the installed plugin list.
    context.watch<UiSlotRegistry?>();

    return WidgetWorkbench(owner: canvasScope, child: LayoutBuilder(
      builder: (_, size) {
        final previousViewport = canvasScope.viewport.size;
        canvasScope.viewport.motion.viewport = Size(size.maxWidth, size.maxHeight);
        canvasScope.edits.measureSelectionControls();
        canvasScope.edits.selectionToolbarDocked =
            !canvasScope.transfer.snapshotting &&
            !canvasScope.edits.selectionDragging &&
            canvasScope.edits.selectionTransform.transformSession == null &&
            canvasScope.edits.selectionReady &&
            canvasScope.tools.activeTool == StudyTool.region &&
            canvasScope.edits.selectionBounds != null &&
            canvasScope.edits.selectionMenuRect() == null;
        if (canvasScope.edits.selectionToolbarDocked) {
          canvasScope.viewport.motion.viewport = Size(size.maxWidth, math.max(0, size.maxHeight - 56));
        }
        if (canvasScope.viewport.size != previousViewport) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(canvasScope.repository.touchExternalDesk());
          });
        }
        final reader = canvasScope.reader.focusedMaterial;
        final previousReader = canvasScope.reader.returnToMaterial;
        final canvas = Column(
          children: [
            Expanded(
              child: ValueListenableBuilder<bool>(
                valueListenable: canvasScope.input.pinching,
                child: _canvas(d, dense),
                builder: (context, pinching, canvas) => GlassBackdropScope(
                  enabled:
                      defaultTargetPlatform != TargetPlatform.android ||
                      (!canvasScope.viewport.writing && !pinching && !dense),
                  child: canvas!,
                ),
              ),
            ),
            if (canvasScope.edits.selectionToolbarDocked)
              SizedBox(height: 56, child: canvasScope.edits.selectionToolbar(docked: true)),
          ],
        );
        final overlay = widget.fullscreen
            ? widget.video
            : reader != null
            ? canvasScope.reader.materialReader(reader)
            : null;
        return Stack(
          fit: StackFit.expand,
          children: [
            TickerMode(
              enabled: overlay == null,
              child: ExcludeFocus(
                excluding: overlay != null,
                child: Offstage(
                  offstage: overlay != null,
                  child: PlatformDropTarget(
                    enable:
                        overlay == null &&
                        !canvasScope.repository.importing &&
                        ModalRoute.isCurrentOf(context) == true,
                    onDragDone: (details) {
                      final files = details.files.whereType<DropItemFile>().toList();
                      if (files.isNotEmpty) {
                        unawaited(
                          canvasScope.transfer.importDroppedFiles(
                            files,
                            canvasScope.viewport.toWorld(details.localPosition),
                          ),
                        );
                      }
                    },
                    child: canvas,
                  ),
                ),
              ),
            ),
            if (previousReader != null)
              TickerMode(
                enabled: false,
                child: ExcludeFocus(
                  child: Offstage(offstage: true, child: canvasScope.reader.materialReader(previousReader)),
                ),
              ),
            if (overlay != null)
              if (Platform.isMacOS && !widget.fullscreen)
                ColoredBox(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    children: [
                      SizedBox(
                        height: canvasScope.bars.topBarsInset,
                        child: const CanvasMacWindowDragStrip(),
                      ),
                      Expanded(child: overlay),
                    ],
                  ),
                )
              else
                overlay,
            if (!widget.fullscreen)
              CanvasDrawer(
                key: canvasScope.drawer.panelKey,
                owner: canvasScope,
                onWidthChanged: () => _drawerLayout.value++,
              ),
            if (!widget.fullscreen) canvasScope.evidence.anchorOverlay(),
          ],
        );
      },
    ));
  }

  @override
  bool runningAside(StudyCard card) =>
      card.canvasAside && canvasScope.drawer.threadSessions[card.id]?.busy == true;

  Widget _overviewCard(StudyCard card, String title, double labelSize, bool selected) {
    return Transform.rotate(
      angle: card.rotation,
      transformHitTests: card.rotation != 0,
      child: RotatedBox(
        quarterTurns: card.quarterTurns,
        child: GestureDetector(
          key: ValueKey('study-overview/${card.id}'),
          behavior: HitTestBehavior.opaque,
          onTapUp: canvasScope.tools.activeTool != StudyTool.select
              ? null
              : (details) {
                  if (details.kind == PointerDeviceKind.stylus ||
                      details.kind == PointerDeviceKind.invertedStylus) {
                    return;
                  }
                  update(() {
                    canvasScope.edits.selection
                      ..clear()
                      ..add(card.id);
                    canvasScope.edits.detail.clear();
                    canvasScope.edits.selectionReady = false;
                    canvasScope.edits.regionSelection = canvasScope.edits.selectionBounds = null;
                    canvasScope.edits.selectionPolygon = [];
                  });
                },
          onDoubleTap: canvasScope.viewport.inking || canvasScope.tools.activeTool == StudyTool.eraser
              ? null
              : () => canvasScope.viewport.centerCard(card),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: chrome.paper,
              borderRadius: BorderRadius.circular(Corners.lg),
              border: Border.all(color: selected ? chrome.accent : chrome.line),
            ),
            child: card.type == 'widget' && card.format == 'html'
                ? GestureDetector(onTap:()=>openWidgetFocus(context,canvasScope,card),child:WidgetCover(card:card))
                : title.isEmpty
                ? null
                : Center(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(fontSize: labelSize),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _canvasWorld(
    StudyDocument d,
    Widget Function(StudyCard) overviewCard,
    Widget Function(StudyCard) richCard,
    bool dense,
  ) {
    final view = canvasScope.viewport.visibleWorld;
    final mounted = _mountedCards(d, view);
    final budget = CanvasRasterBudget(defaultTargetPlatform, MediaQuery.devicePixelRatioOf(context));
    final denseScene = budget.enabled && dense;
    final stage = canvasScope.viewport.visibility.stageFor(
      view,
      d.zoom,
      dense: denseScene,
      pinching: canvasScope.input.pdfPinching,
    );

    // Hardware video stays on its own texture while playing.
    final cachedInkScene = denseScene && d.inkPointCount >= 200000;
    // Overview thumbnails are already lighter than an additional stage bitmap.
    final worldPreview =
        denseScene &&
        widget.player?.playing != true &&
        !canvasScope.media.localVideoKeys.values.any((k) => k.currentState?.isPlaying == true);
    final freezeWorld = worldPreview && !canvasScope.viewport.visibility.overview;
    final previewRatio = budget.previewRatio(stage.size, canvasScope.viewport.visibility.stageZoom);
    return _cameraTransform(
      d,
      stage,
      CanvasPinchWorldPreview(
        enabled: freezeWorld,
        pinching: canvasScope.input.pinching,
        panning: canvasScope.tools.activeTool == StudyTool.pan ? canvasScope.input.contacts.panning : null,
        ratio: previewRatio,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            ..._worldLinks(d, stage),
            for (final c in mounted)
              _placedCard(
                c,
                stage,
                overviewCard,
                richCard,
                freezeWorld || cachedInkScene ? null : budget,
                retainReader: !worldPreview,
              ),
            for (final o in d.pluginsIn(stage)) pluginObject(o, stage, enabledPlugins.contains(o.pluginId)),
            for (final preview in [false, true]) _worldInk(d, stage, budget, preview: preview),
          ],
        ),
      ),
    );
  }

  Widget _cameraTransform(StudyDocument d, Rect stage, Widget world) {
    return Positioned.fromRect(
      rect: Offset.zero & stage.size,
      child: TransientTransformLayer.camera(
        camera: canvasScope.viewport.cameraRevision,
        document: d,
        origin: stage.topLeft,
        child: world,
      ),
    );
  }

  List<StudyCard> _mountedCards(StudyDocument d, Rect view) {
    // The original bounds stay fixed during the preview. Keep the whole
    // selection mounted so a drag can bring a group member back into view.
    final retained = <String>{
      ...?canvasScope.edits.transformSession?.cardIds,
      for (final entry in canvasScope.drawer.threadSessions.entries)
        if (entry.value.busy == true) entry.key,
      if (canvasScope.edits.textCard != null && !canvasScope.edits.newText) canvasScope.edits.textCard!.id,
    };
    cardHeaderActions.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.reader.pdfBodies.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.videoRates.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.localVideoKeys.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.reader.documentReaders.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.localVideoTimes.removeWhere((id, _) => d.cardById(id) == null);
    final cards = canvasScope.viewport.visibility.layout(view, d, retain: retained);
    if (canvasScope.edits.newText) cards.add(canvasScope.edits.textCard!);
    return cards;
  }

  Widget _cardPreview(StudyCard c, Widget child, CanvasRasterBudget budget) {
    if (!budget.enabled || !(const {'text', 'pdf', 'pdfdoc', 'conversation'}.contains(c.type))) {
      return child;
    }
    final size = c.contentRect.size / c.contentScale;
    // A zoomed-out card needs only its on-screen resolution. Freeze the
    // raster scale for the gesture so each pointer sample can reuse it.
    final ratio =
        budget.pixelRatio *
        math.min(1.0, (canvasScope.input.contacts.pinchZoom ?? document!.zoom) * c.contentScale);
    final capture =
        canvasScope.viewport.visibility.showsDetail(c) &&
        c.visualBounds.overlaps(canvasScope.viewport.visibleWorld) &&
        budget.reserveCard(size, ratio);
    return ValueListenableBuilder<bool>(
      valueListenable: canvasScope.input.pinching,
      child: child,
      builder: (_, pinching, body) =>
          CanvasPinchCardPreview(active: capture && pinching, pixelRatio: ratio, child: body!),
    );
  }

  Widget _placedCard(
    StudyCard c,
    Rect stage,
    Widget Function(StudyCard) overviewCard,
    Widget Function(StudyCard) richCard,
    CanvasRasterBudget? budget, {
    required bool retainReader,
  }) {
    final overview =
        !canvasScope.viewport.visibility.showCard(c) &&
        !runningAside(c) &&
        c.id != canvasScope.media.activeLocalVideo &&
        c != canvasScope.edits.textCard;
    // Whole-world previews change parents at the overview boundary.
    // Moving live readers through that transition stalls dense scenes.
    final paper = retainReader && (c.type == 'pdfdoc' ? canvasScope.reader.inlinePDF : pdfPageCard(c));
    // Only keep readers already open on this stage. Crossing back during
    // the same gesture should not reopen each file or reset its scroll.
    final retain =
        overview &&
        paper &&
        canvasScope.input.pdfPinching &&
        canvasScope.reader.pdfBodies[c.id]?.currentState != null;
    Widget child;
    if (overview && !retain) {
      child = overviewCard(c);
    } else {
      final body = richCard(c);
      child = _rotatedCard(c, budget == null ? body : _cardPreview(c, body, budget));
      if (paper) {
        child = Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            Offstage(
              offstage: overview,
              child: ExcludeFocus(
                excluding: overview,
                child: TickerMode(enabled: !overview, child: child),
              ),
            ),
            if (overview) overviewCard(c),
          ],
        );
      }
    }
    final session = canvasScope.edits.transformSession;
    final frame = overview ? c.rect : c.visualBounds;
    return Positioned.fromRect(
      key: ValueKey('study-frame/${c.id}'),
      rect: frame.shift(-stage.topLeft),
      child: TransientTransformLayer(
        session: session?.cardIds.contains(c.id) == true ? session : null,
        origin: frame.topLeft,
        card: true,
        child: KeyedSubtree(key: ValueKey('study-card/${c.id}'), child: child),
      ),
    );
  }

  Widget _rotatedCard(StudyCard c, Widget child) => OverflowBox(
    minWidth: c.rect.width,
    maxWidth: c.rect.width,
    minHeight: c.rect.height,
    maxHeight: c.rect.height,
    child: Transform.rotate(
      angle: c.rotation,
      child: RepaintBoundary(
        child: RotatedBox(
          quarterTurns: c.quarterTurns,
          child: FittedBox(
            fit: BoxFit.fill,
            child: SizedBox(
              width: c.contentRect.width / c.contentScale,
              height: c.contentRect.height / c.contentScale,
              child: child,
            ),
          ),
        ),
      ),
    ),
  );

  List<Widget> _worldLinks(StudyDocument d, Rect stage) {
    final edges = canvasScope.edits.selectionTransform.drag?.operation == DragOperation.copy
        ? null
        : canvasScope.edits.transformSession;
    return [
      Positioned.fill(
        child: AnimatedBuilder(
          animation: canvasScope.edits.links,
          builder: (_, _) => CanvasConnectionSurface(
            hoverEnabled:
                canvasScope.tools.activeTool == StudyTool.select &&
                canvasScope.edits.links.draggingId == null,
            painter: CanvasConnectionPainter(
              d,
              stage,
              d.derivedCards.isEmpty ? null : revision,
              chrome,
              canvasScope.edits.editingConnectionId,
              canvasScope.edits.edgePanel == CanvasEdgePanel.label,
              canvasScope.edits.links.draggingId,
              excluded: edges,
            ),
          ),
        ),
      ),
      if (edges != null && (edges.links.isNotEmpty || edges.derived.isNotEmpty))
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: CanvasConnectionPainter(
                  d,
                  stage,
                  edges,
                  chrome,
                  canvasScope.edits.editingConnectionId,
                  canvasScope.edits.edgePanel == CanvasEdgePanel.label,
                  canvasScope.edits.links.draggingId,
                  moving: edges,
                ),
              ),
            ),
          ),
        ),
    ];
  }

  // A repaint boundary alone still lets descendant updates schedule layout
  // on the workspace's LayoutBuilder. Give each tightly sized layer its own
  // build scope so changing the readout or a stroke stays inside that layer.
  Widget _isolateUpdates(Widget child) => RepaintBoundary(child: LayoutBuilder(builder: (_, _) => child));

  Widget _worldInk(StudyDocument d, Rect stage, CanvasRasterBudget budget, {required bool preview}) =>
      Positioned.fill(
        child: IgnorePointer(
          child: _isolateUpdates(
            ListenableBuilder(
              listenable: preview
                  ? canvasScope.input.inkGesture.prefixRevision
                  : Listenable.merge([revision, canvasScope.viewport.visibility.pictures.eraseRevision]),
              builder: (_, _) {
                final session = canvasScope.edits.transformSession;
                final ink = CanvasInkScene.visible(
                  d,
                  preview
                      ? canvasScope.input.inkGesture.prefix.where((s) => s.bounds.overlaps(stage))
                      : d.inkIn(stage, include: session?.strokeIds ?? const []),
                  canvasScope.reader.inlinePDF,
                  canvasScope.bars.dark,
                );
                if (ink.isEmpty) return const SizedBox.shrink();
                if (!preview && session != null && session.originalInk.isNotEmpty) {
                  return CanvasInkScene.dragging(
                    ink,
                    stage,
                    session,
                    canvasScope.viewport.visibility.pictures,
                  );
                }
                return _inkLayers(d, stage, ink, budget, preview: preview);
              },
            ),
          ),
        ),
      );

  Widget _inkLayers(
    StudyDocument d,
    Rect stage,
    List<(StudyStroke, bool)> ink,
    CanvasRasterBudget budget, {
    required bool preview,
  }) {
    const stride = CanvasInkPictures.batchSize;
    final tail = ink.length ~/ stride * stride;
    final history = ink.take(tail).toList();
    Rect? historyBounds;
    for (final (stroke, _) in history) {
      historyBounds = historyBounds?.expandToInclude(stroke.bounds) ?? stroke.bounds;
    }
    final area = historyBounds?.inflate(1).intersect(stage);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (area != null && !area.isEmpty)
          Positioned.fromRect(
            rect: area.shift(-stage.topLeft),
            child: CanvasStoredInkLayer(
              painter: CanvasInkScene(history, area, canvasScope.viewport.visibility.pictures),
              cache:
                  !canvasScope.viewport.visibility.overview &&
                  budget.fullResolutionInk(area.size, d.zoom, preview: preview) &&
                  (preview ? history.length >= stride : d.inkPointCount >= 50000),
              pixelRatio: budget.pixelRatio * d.zoom,
            ),
          ),
        CustomPaint(
          painter: CanvasInkScene(
            tail == 0 ? ink : ink.sublist(tail),
            stage,
            canvasScope.viewport.visibility.pictures,
          ),
        ),
      ],
    );
  }

  Widget _canvas(StudyDocument d, bool dense) => RepaintBoundary(
    key: canvasScope.input.inputSurface,
    child: ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _paperInput(d, _paperLayers(d, dense)),
          if (!canvasScope.transfer.snapshotting)
            if (canvasScope.bars.openOverlay case final overlay?) overlayPanel(d, overlay),
          if (widget.standalone)
            ValueListenableBuilder(
              valueListenable: canvasScope.edits.selectionTransform.controls,
              builder: (_, _, _) =>
                  !canvasScope.edits.newText &&
                      d.cards.isEmpty &&
                      d.strokes.isEmpty &&
                      d.pluginObjects.isEmpty &&
                      d.connections.isEmpty &&
                      canvasScope.desk.activeDeskDraft == null
                  ? Center(
                      child: IgnorePointer(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Space.xxl),
                          child: Text(
                            switch (defaultTargetPlatform) {
                              TargetPlatform.android ||
                              TargetPlatform.iOS ||
                              TargetPlatform.fuchsia => l10n.emptyCanvasMobileHint,
                              _ => l10n.emptyCanvasHint,
                            },
                            textAlign: TextAlign.center,
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          if (Platform.isMacOS)
            const Positioned(top: 0, left: 0, right: 0, height: 22, child: CanvasMacWindowDragStrip()),
          if (!widget.standalone) canvasScope.bars.assetDropTarget(),
          canvasScope.bars.dropOutline(),
          if (canvasScope.desk.activeDeskDraft case final draft?) canvasScope.desk.deskOverlay(draft, d),
          if (canvasScope.desk.deskReading.isNotEmpty) canvasScope.desk.deskReadingOverlay(d),
          CanvasHoldCue(at: canvasScope.input.contacts.holdCue),
          _isolateUpdates(_editingControls(d)),
          if (!canvasScope.transfer.snapshotting) _isolateUpdates(WidgetScreenLayer(canvasScope)),
          if (!canvasScope.edits.selectionToolbarDocked) canvasScope.edits.selectionToolbar(),
          if (!widget.standalone) canvasScope.bars.shelf(),
          if (canvasScope.bars.showZoomControls)
            _isolateUpdates(Stack(clipBehavior: Clip.none, children: [_zoomControls()])),
        ],
      ),
    ),
  );

  // Keep chrome in this build only. The workspace is rebuilt on theme, document
  // or settings changes. Moving the selection alone never alters tool buttons.
  Widget _editingControls(StudyDocument d) {
    final palette = CanvasDockGroup(
      topInset: canvasScope.bars.topBarsBottom + 8,
      children: [canvasScope.tools.penDock()],
    );
    final bars = canvasScope.bars.fixedTopBars();
    StudyCard? selected;
    Widget? actions;
    return ValueListenableBuilder(
      valueListenable: canvasScope.edits.selectionTransform.controls,
      builder: (_, _, _) {
        // Retain the existing menu through a translation, but do not
        // create one on first contact. Editing content rebuilds this scope.
        final direct =
            canvasScope.tools.activeTool == StudyTool.select ||
            canvasScope.tools.activeTool == StudyTool.region;
        final card = direct && !canvasScope.edits.selectionReady ? canvasScope.edits.singleFrameCard : null;
        if (card != selected) {
          selected = card;
          actions = null;
        }
        if (card != null && canvasScope.edits.transformSession == null) {
          actions ??= canvasScope.edits.cardSelectionBar(card);
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            palette,
            if (canvasScope.tools.activeTool != StudyTool.pan &&
                (direct || (canvasScope.edits.wholeCardSelected && canvasScope.input.drawingPointer == null)))
              canvasScope.edits.transformFrame(actions),
            if (canvasScope.edits.singleFrameCard case final target? when !canvasScope.transfer.snapshotting)
              canvasScope.edits.overviewActions(d, target),
            canvasScope.edits.cardLinkPreview(d),
            if (canvasScope.edits.editingConnectionId != null &&
                canvasScope.tools.activeTool == StudyTool.select)
              canvasScope.edits.connectionControls(d),
            bars,
          ],
        );
      },
    );
  }

  // Only the paper's hit-test path can start a drawing gesture.
  Widget _paperInput(StudyDocument d, Widget child) => NotificationListener<ScrollStartNotification>(
    onNotification: canvasScope.input.contacts.observeScroll,
    child: Listener(
      key: const ValueKey('study-input'),
      behavior: HitTestBehavior.translucent,
      onPointerHover: (e) {
        canvasScope.input.contacts.hover(e);
        if (canvasScope.input.onPdf(e.position)) {
          canvasScope.input.clearPaperCursor();
          return;
        }
        if (canvasScope.tools.activeTool == StudyTool.eraser || e.kind == PointerDeviceKind.invertedStylus) {
          canvasScope.edits.updateEraserCursor(e.localPosition);
        }
      },
      onPointerDown: canvasScope.input.down,
      onPointerMove: canvasScope.input.move,
      onPointerUp: canvasScope.input.up,
      onPointerCancel: canvasScope.input.up,
      onPointerSignal: canvasScope.viewport.scroll,
      onPointerPanZoomStart: (e) {
        if (canvasScope.input.overControls(e.position, includePdf: false)) return;
        final accepted = canvasScope.input.contacts.beginTrackpad(
          e,
          d.camera,
          d.zoom,
          reading:
              canvasScope.tools.activeTool != StudyTool.pan && canvasScope.input.overReader(e.localPosition),
        );
        if (accepted) canvasScope.viewport.motion.interrupt();
      },
      onPointerPanZoomUpdate: (e) {
        final target = canvasScope.input.contacts.updateTrackpad(e);
        if (target != null) {
          canvasScope.viewport.motion.anchor(d, target.$1, target.$2, target.$3);
        }
      },
      onPointerPanZoomEnd: canvasScope.input.contacts.endTrackpad,
      child: MouseRegion(
        onExit: (_) {
          canvasScope.input.eraserCursor = null;
          canvasScope.input.cursor.value++;
        },
        child: child,
      ),
    ),
  );

  Widget _retainedWorld(StudyDocument d, bool dense) {
    // A pan moves existing overview cards. Keep their faces across camera
    // layouts, and release cards as soon as they leave the mounted stage.
    // A workspace rebuild (including theme or locale changes) starts fresh.
    var faces = <(StudyCard, String, double, bool), Widget>{};
    var readers = <StudyCard, Widget>{};
    Widget buildWorld(BuildContext context, int revision, Widget? child) {
      final previous = faces;
      final previousReaders = readers;
      readers = {};
      faces = {};
      return _canvasWorld(
        d,
        (card) {
          final title = cardHeader(card);
          final size = (14 / d.zoom).clamp(18.0, 100.0);
          final selected = canvasScope.edits.selection.contains(card.id);
          final key = (card, title, size, selected);
          return faces[key] = previous[key] ?? _overviewCard(card, title, size, selected);
        },
        (card) => readers[card] = previousReaders[card] ?? buildCard(card),
        dense,
      );
    }

    return ValueListenableBuilder<int>(
      valueListenable: canvasScope.viewport.visibility.revision,
      builder: buildWorld,
    );
  }

  Widget _paperLayers(StudyDocument d, bool dense) {
    Widget overlay(CustomPainter painter, [String? key]) => IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(key: key == null ? null : ValueKey(key), painter: painter),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          key: capture,
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              RepaintBoundary(
                child: CustomPaint(
                  painter: CanvasPaper(
                    document: d,
                    repaint: canvasScope.viewport.cameraRevision,
                    style: canvasScope.tools.paperStyle,
                    color: canvasScope.tools.paperColor,
                    scheme: Theme.of(context).colorScheme,
                  ),
                ),
              ),
              _retainedWorld(d, dense),
              overlay(
                CanvasInkTail(
                  document: d,
                  gesture: canvasScope.input.inkGesture,
                  prediction: () => canvasScope.input.predicted,
                  shape: () => canvasScope.input.shapePreview,
                  dark: canvasScope.bars.dark,
                  repaint: Listenable.merge([liveInk, canvasScope.viewport.cameraRevision]),
                ),
              ),
            ],
          ),
        ),
        overlay(
          CanvasInteractionFeedback(
            canvasScope,
            Listenable.merge([canvasScope.input.cursor, revision, canvasScope.viewport.cameraRevision]),
          ),
          'study-feedback',
        ),
        overlay(CanvasEvidencePainter(canvasScope), 'study-evidence'),
      ],
    );
  }

  Widget _zoomControls() => ListenableBuilder(
    listenable: _drawerLayout,
    builder: (_, child) {
      final panel = canvasScope.drawer.panelKey.currentState;
      final width = panel?.expanded == true ? panel!.drawerWidth(canvasScope.viewport.size.width) : 0.0;
      return Positioned(right: studyZoomInset + width, bottom: studyZoomInset, child: child!);
    },
    child: GlassSurface(
      key: canvasScope.bars.zoomKey,
      radius: Corners.full,
      padding: const EdgeInsets.symmetric(horizontal: Space.xxs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.studyZoomOut,
            style: canvasToolFeedback(context),
            visualDensity: VisualDensity.compact,
            onPressed: () => canvasScope.viewport.zoomBy(1 / 1.2),
            icon: const Icon(Icons.remove_rounded, size: 18),
          ),
          Semantics(
            button: true,
            child: Tooltip(
              message: l10n.studyCanvasCommands,
              child: InkWell(
                onTap: () => openCanvasCommands(canvasScope),
                child: SizedBox(
                  width: kMinInteractiveDimension,
                  height: kMinInteractiveDimension,
                  child: Center(
                    child: ValueListenableBuilder<int>(
                      valueListenable: canvasScope.viewport.motion.zoomPercent,
                      builder: (_, value, child) => Text(
                        '$value%',
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: l10n.studyZoomIn,
            style: canvasToolFeedback(context),
            visualDensity: VisualDensity.compact,
            onPressed: () => canvasScope.viewport.zoomBy(1.2),
            icon: const Icon(Icons.add_rounded, size: 18),
          ),
          IconButton(
            tooltip: l10n.studyFit,
            style: canvasToolFeedback(context),
            visualDensity: VisualDensity.compact,
            onPressed: canvasScope.viewport.fit,
            icon: const Icon(Icons.fit_screen_outlined, size: 18),
          ),
        ],
      ),
    ),
  );
}
