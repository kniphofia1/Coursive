import 'canvas_commands.dart' show openCanvasCommands;
import 'canvas_actions.dart' show canvasActions;
import 'canvas_config.dart';
import 'canvas_pointer_contacts.dart' show CanvasGesture;
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'study_canvas_cards.dart';
import 'study_widget_card.dart';
import 'canvas_card_textures.dart';
import 'study_plugin_ui.dart';
import '../../core/platform_drop_target.dart';
import '../../core/ui_slots.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'retained_ink.dart';
import 'canvas_snap.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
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
  final _textures = CanvasCardTextures();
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
    _textures.clear();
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
            Expanded(child: _canvas(d)),
            if (canvasScope.edits.selectionToolbarDocked)
              SizedBox(height: 56, child: canvasScope.edits.selectionToolbar(docked: true)),
          ],
        );
        final overlay = widget.fullscreen
            ? widget.video
            : reader != null
            ? canvasScope.reader.materialReader(reader)
            : null;
        final workspace = Stack(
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
        // One backdrop outside the canvas (including the drawer capsule)
        // still requires a readback of the underlying scene on every frame.
        return ValueListenableBuilder<bool>(
          valueListenable: canvasScope.input.pinching,
          child: workspace,
          builder: (context, pinching, child) => GlassBackdropScope(
            enabled: defaultTargetPlatform != TargetPlatform.android ||
                overlay != null ||
                (!canvasScope.viewport.writing && !pinching && !dense),
            child: child!,
          ),
        );
      },
    ));
  }

  @override
  bool runningAside(StudyCard card) =>
      card.canvasAside && canvasScope.drawer.threadSessions[card.id]?.busy == true;

  Widget _canvasWorld(StudyDocument d, Widget Function(StudyCard) cardLayer) {
    final mounted = _mountedCards(d, canvasScope.viewport.visibleWorld);
    final budget = CanvasRasterBudget(defaultTargetPlatform, MediaQuery.devicePixelRatioOf(context));
    final stage = canvasScope.viewport.visibility.stage;

    return _cameraTransform(
      d,
      stage,
      Stack(
        clipBehavior: Clip.none,
        children: [
          for (final c in mounted) if (c.isSection) _placedCard(c, stage, cardLayer),
          ..._worldLinks(d, stage),
          for (final c in mounted) if (!c.isSection) _placedCard(c, stage, cardLayer),
          for (final o in d.pluginsIn(stage)) pluginObject(o, stage, enabledPlugins.contains(o.pluginId)),
          for (final preview in [false, true]) _worldInk(d, stage, budget, preview: preview),
        ],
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
        child: RepaintBoundary(child: world),
      ),
    );
  }

  List<StudyCard> _mountedCards(StudyDocument d, Rect view) {
    // The original bounds stay fixed during the preview. Keep the whole
    // selection mounted so a drag can bring a group member back into view.
    final input = canvasScope.input;
    final retained = <String>{
      ...?canvasScope.edits.transformSession?.cardIds,
      for (final entry in canvasScope.drawer.threadSessions.entries)
        if (entry.value.busy == true) entry.key,
      if (canvasScope.edits.textCard case final card? when !canvasScope.edits.newText) card.id,
      ?canvasScope.edits.editingPassage,
      if (input.drawingPointer != null && input.inkGesture.anchor.isNotEmpty) input.inkGesture.anchor,
      ?canvasScope.media.activeLocalVideo,
      if (widget.player?.playing == true)
        for (final card in d.cards) if (card.type == 'lecture') card.id,
    };
    cardHeaderActions.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.reader.pdfBodies.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.videoRates.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.localVideoKeys.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.reader.documentReaders.removeWhere((id, _) => d.cardById(id) == null);
    canvasScope.media.localVideoTimes.removeWhere((id, _) => d.cardById(id) == null);
    final cards = canvasScope.viewport.visibility.layout(view, d, retain: retained);
    if (canvasScope.edits.newText) cards.add(canvasScope.edits.textCard!);
    final visibility = canvasScope.viewport.visibility;
    _textures.layout(cards, {
      ...retained,
      ...canvasScope.edits.selection,
      if (canvasScope.edits.textCard case final card?) card.id,
      ?visibility.searchHit,
      if (visibility.capture case final rect?)
        for (final card in cards) if (rect.overlaps(card.visualBounds)) card.id,
    }, pixelRatio: MediaQuery.devicePixelRatioOf(context), zoom: d.zoom);
    visibility.maxTextureZoom = _textures.maxZoom;
    return cards;
  }

  Widget _placedCard(StudyCard c, Rect stage, Widget Function(StudyCard) cardLayer) {
    final session = canvasScope.edits.transformSession;
    final frame = c.visualBounds;
    return Positioned(
      key: ValueKey('study-frame/${c.id}'),
      left: frame.left - stage.left,
      top: frame.top - stage.top,
      width: frame.width,
      height: frame.height,
      child: TransientTransformLayer(
        session: session?.cardIds.contains(c.id) == true ? session : null,
        origin: frame.topLeft,
        card: true,
        child: cardLayer(c),
      ),
    );
  }

  Widget _cardLayer(StudyDocument d, StudyCard card, Widget face) {
    // Screen-sized controls stay reachable when a card's own header has
    // become too small to tap. Hit testing never changes the rendered face.
    bool compact() => compactCardControls(d.zoom * card.contentScale);
    return KeyedSubtree(
      key: ValueKey('study-card/${card.id}'),
      child: _rotatedCard(
        card,
        RawGestureDetector(
          key: ValueKey('study-face/${card.id}'),
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          gestures: {
            if (canvasScope.tools.activeTool == StudyTool.select)
              _CompactTap: GestureRecognizerFactoryWithHandlers<_CompactTap>(
                _CompactTap.new,
                (tap) {
                  tap.enabled = compact;
                  tap.onTapUp = (_) {
                    update(() {
                      canvasScope.edits.selection
                        ..clear()
                        ..add(card.id);
                      canvasScope.edits.detail.clear();
                      canvasScope.edits.selectionReady = false;
                      canvasScope.edits.regionSelection = canvasScope.edits.selectionBounds = null;
                      canvasScope.edits.selectionPolygon = [];
                    });
                  };
                },
              ),
            if (!canvasScope.viewport.inking && canvasScope.tools.activeTool != StudyTool.eraser)
              _CompactDoubleTap: GestureRecognizerFactoryWithHandlers<_CompactDoubleTap>(
                _CompactDoubleTap.new,
                (tap) {
                  tap.enabled = compact;
                  tap.onDoubleTap = () => canvasScope.viewport.centerCard(card);
                },
              ),
          },
          child: face,
        ),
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
              canvasScope.viewport.motion.paintZoom,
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
                  canvasScope.viewport.motion.paintZoom,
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
                final raw = preview
                    ? canvasScope.input.inkGesture.prefix.where((s) => s.bounds.overlaps(stage))
                    : d.inkIn(stage, include: session?.strokeIds ?? const [], markdown: false);
                final inline = canvasScope.reader.inlinePDF;
                final dark = canvasScope.bars.dark;
                final ink = CanvasInkScene.visible(d, raw, inline, dark);
                if (preview && ink.isEmpty) return const SizedBox.shrink();
                if (!preview && session != null && session.originalInk.isNotEmpty) {
                  return CanvasInkScene.dragging(
                    ink,
                    stage,
                    session,
                    canvasScope.viewport.visibility.pictures,
                  );
                }
                final history = _inkLayers(d, stage, ink, budget, preview: preview);
                if (preview) return history;
                return RetainedInk(
                  stage: stage,
                  pictures: canvasScope.viewport.visibility.pictures,
                  changes: d.inkChanges.world,
                  history: RepaintBoundary(child: history),
                  project: (added) => [
                    for (final (mark, tone) in CanvasInkScene.visible(d, added, inline, dark))
                      if (d.worldStroke(mark) case final world when world.bounds.overlaps(stage))
                        (world, tone),
                  ],
                );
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
    final pictures = canvasScope.viewport.visibility.pictures;
    final tiles = inkRasterTiles(ink, budget, preview: preview, zoom: d.zoom);
    if (tiles.isEmpty) return CustomPaint(painter: CanvasInkScene(ink, stage, pictures));
    final zoom = math.max(1.0, d.zoom);
    final single = tiles.length == 1;
    final ratio = single && budget.fullResolutionInk(tiles.first.area.size, zoom, preview: preview) ? zoom : 1.0;
    return Stack(
      fit: StackFit.expand,
      children: [
        for (final tile in tiles)
          Positioned.fromRect(
            // A single oversampled image must not enter a shared budget.
            key: ValueKey((single, tile.start)),
            rect: tile.area.shift(-stage.topLeft),
            child: CanvasStoredInkLayer(
              painter: CanvasInkScene(ink.sublist(tile.start, tile.end), tile.area, pictures),
              pixelRatio: budget.pixelRatio * ratio,
            ),
          ),
        if (tiles.last.end < ink.length)
          CustomPaint(painter: CanvasInkScene(ink.sublist(tiles.last.end), stage, pictures)),
      ],
    );
  }

  Widget _canvas(StudyDocument d) => RepaintBoundary(
    key: canvasScope.input.inputSurface,
    child: ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Bound camera semantics at viewport size. The unscaled stage can
          // be smaller than the hit area of a magnified reader.
          Semantics(
            container: true,
            explicitChildNodes: true,
            child: _paperInput(d, _paperLayers(d)),
          ),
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
          _isolateUpdates(_editingControls(d)),
          if (!canvasScope.transfer.snapshotting) _isolateUpdates(WidgetScreenLayer(canvasScope)),
          if (!canvasScope.edits.selectionToolbarDocked) canvasScope.edits.selectionToolbar(),
          if (!widget.standalone) canvasScope.bars.shelf(),
          _isolateUpdates(Stack(clipBehavior: Clip.none, children: [_zoomControls()])),
        ],
      ),
    ),
  );

  // Keep chrome in this build only. The workspace is rebuilt on theme, document
  // or settings changes. Moving the selection alone never alters tool buttons.
  Widget _editingControls(StudyDocument d) => ListenableBuilder(
    listenable: _drawerLayout,
    builder: (_, _) => _chromeControls(d),
  );

  Widget _chromeControls(StudyDocument d) {
    final palette = CanvasDockGroup(
      topInset: canvasScope.bars.topBarsBottom + Space.sm,
      rightInset: canvasScope.bars.drawerInset,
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
          actions ??= KeyedSubtree(key:canvasScope.edits.cardActionsKey,
            child:canvasScope.edits.selectionBar(directCard:card));
        }
        if (card == null && direct && !canvasScope.edits.selectionReady &&
            canvasScope.edits.transformSession == null &&
            (canvasScope.edits.selection.isNotEmpty || canvasScope.edits.detail.strokeIds.isNotEmpty)) {
          actions = KeyedSubtree(key:canvasScope.edits.cardActionsKey,child:canvasScope.edits.selectionBar());
        } else if (card == null) {
          actions = null;
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            palette,
            if (canvasScope.tools.activeTool != StudyTool.pan &&
                (direct || (canvasScope.edits.wholeCardSelected && canvasScope.input.drawingPointer == null)))
              canvasScope.edits.transformFrame(actions),
            if (canvasScope.edits.singleFrameCard case final target? when !canvasScope.transfer.snapshotting)
              canvasScope.edits.compactActions(d, target),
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

  String _thumbnailLabel(StudyCard card) {
    final title = cardHeader(card).trim();
    if (title.isNotEmpty) return title;
    final excerpt = card.text.trimLeft().characters.take(80).toString().split('\n').first.trim();
    return excerpt.isEmpty ? l10n.studyTextCard : excerpt;
  }

  Widget _retainedWorld(StudyDocument d) {
    // A workspace rebuild invalidates content, selection controls and theme.
    // Camera movement only changes the set of resident cards. In particular
    // the same reader, render objects and boundary survive a stage rebase.
    _textures.begin(d.cards.length);
    final viewport = canvasScope.viewport;
    final layers = <StudyCard, ((Object?, Size, double, int, double), Widget, {bool header})>{};
    final readers = <StudyCard, Widget>{};
    final capturing = <StudyCard>{};
    Widget layer(StudyCard card) {
      final frozen = _textures.frozen(card);
      final cached = layers[card];
      final flatten = _textures.cached(card);
      final geometry = (
        flatten ? _textures.allocation(card) : null, card.rect.size, card.rotation, card.quarterTurns, card.contentScale,
      );
      final image = frozen && !readers.containsKey(card) ? _textures.detachedFace(card) : null;
      // Only mount controls if the card could reach a tappable size before
      // the next natural layout. Keep them until departure once mounted.
      final header = image != null && !compactCardControls(
        viewport.visibility.visibleZoomBeforeLayout(card.visualBounds, viewport.size) * card.contentScale,
      );
      if (cached != null && cached.$1 == geometry && (!header || cached.header)) return cached.$2;

      Widget face;
      if (image != null) {
        face = RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.low);
      } else {
        face = readers[card] ??= buildCard(card);
        if (_textures.allocation(card) != null) capturing.add(card);
        if (capturing.contains(card)) {
          face = CanvasCardSnapshot(
            key: ObjectKey(card), pool: _textures, card: card, frozen: flatten, child: face,
          );
        }
      }
      if (capturing.contains(card) || image != null) {
        final size = CanvasCardSnapshot.size(card);
        face = OverflowBox(
          minWidth: size.width, maxWidth: size.width, minHeight: size.height, maxHeight: size.height,
          child: face,
        );
        if (header) {
          face = Stack(
            fit: StackFit.expand,
            children: [face, Opacity(opacity: 0, child: buildCard(card, headerOnly: true))],
          );
        }
        if (_textures.allocation(card) != null) {
          _textures.watch(
            card,
            Listenable.merge([d.inkChanges.paper(card.id), canvasScope.reader.markdownScroll[card.id]]),
            () => canvasScope.viewport.visibility.revision.value++,
          );
        }
        void activate() {
          if (_textures.allocation(card) == null) return;
          _textures.activate(card);
          canvasScope.viewport.visibility.revision.value++;
        }
        // A returning image has no Scrollable yet. Preserve the first drag in
        // the reader's own saved offset until the new scroll position attaches.
        final scroll = image == null ? null : canvasScope.reader.markdownScroll[card.id];
        void read(Offset delta) {
          if (canvasScope.input.contacts.role != CanvasGesture.contentReading) return;
          activate();
          if (scroll != null && scroll.hadScrollRange && delta.dy.abs() > delta.dx.abs()) {
            scroll.restore(math.max(0, scroll.readingOffset - delta.dy));
          }
        }
        face = Listener(
          onPointerDown: (event) {
            if (scroll?.hadScrollRange == true) {
              canvasScope.input.contacts.readerAxes(event, const {Axis.vertical});
            }
            // A camera pinch must not promote the two faces it starts on.
            if (event.kind != PointerDeviceKind.touch) activate();
          },
          onPointerMove: (event) => read(event.localDelta),
          onPointerUp: (event) {
            if (canvasScope.input.contacts.role == CanvasGesture.contentReading) activate();
          },
          onPointerPanZoomUpdate: (event) {
            if (event.scale == 1) read(event.localPanDelta);
          },
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) activate();
          },
          child: face,
        );
      }
      final child = Semantics(
        container: true,
        explicitChildNodes: !frozen,
        excludeSemantics: frozen,
        button: frozen ? true : null,
        label: frozen ? _thumbnailLabel(card) : null,
        hint: frozen ? l10n.studyCenterCard : null,
        onTap: frozen ? () {
          _textures.activate(card);
          canvasScope.viewport.visibility.revision.value++;
          canvasScope.viewport.centerCard(card);
        } : null,
        child: _cardLayer(d, card, face),
      );
      layers[card] = (geometry, child, header: header);
      return child;
    }

    return ValueListenableBuilder<int>(
      key: const ValueKey('study-world'),
      valueListenable: canvasScope.viewport.visibility.revision,
      builder: (_, _, _) {
        final resident = <StudyCard>{};
        final world = _canvasWorld(d, (card) {
          resident.add(card);
          return layer(card);
        });
        layers.removeWhere((card, _) => !resident.contains(card));
        readers.removeWhere((card, _) => !resident.contains(card));
        capturing.retainAll(resident);
        return world;
      },
    );
  }

  Widget _paperLayers(StudyDocument d) {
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
              _retainedWorld(d),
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
      if (!canvasScope.bars.showZoomControls) return const SizedBox.shrink();
      final width = canvasScope.bars.drawerInset;
      return Positioned(
        right: studyZoomInset + width,
        bottom: studyZoomInset + (canvasScope.bars.zoomAbovePens ? Space.huge : 0),
        child: child!,
      );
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
                onTap: () => openCanvasCommands(canvasScope, canvasActions),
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

// Decide at pointer down, not build time. A normal-size reader must never wait
// for a possible double tap before it can activate its own buttons and links.
class _CompactTap extends TapGestureRecognizer {
  late bool Function() enabled;
  @override
  bool isPointerAllowed(PointerDownEvent event) => enabled() && super.isPointerAllowed(event);
}

class _CompactDoubleTap extends DoubleTapGestureRecognizer {
  late bool Function() enabled;
  @override
  bool isPointerAllowed(PointerDownEvent event) => enabled() && super.isPointerAllowed(event);
}
