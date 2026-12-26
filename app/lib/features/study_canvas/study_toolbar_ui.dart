import 'canvas_actions.dart';
import 'canvas_shortcuts.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'study_shelf_ui.dart';
import '../../core/desktop_window.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'canvas_toolbar_layout.dart';

import 'dart:async';
import 'dart:math' as math;

import 'material_shelf.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_canvas_paint.dart';
import 'study_card.dart';
import 'study_conversation_card.dart';
import 'study_document.dart';

class CanvasChrome extends CanvasChromeBase with StudyShelf, CanvasPlaceChatCards {
  CanvasChrome(super.canvasScope);

  @override
  /// Dark paper: ink and paper are toned for the dark scheme.
  bool get dark => Theme.of(context).brightness == Brightness.dark;

  @override
  /// The overlay the learner opened, by registration key: a plugin refresh
  /// replaces contribution instances but keeps their keys.
  String? openOverlay;
  @override
  bool dockSmall = false;
  bool _keyboardFramePending = false;
  @override
  final draftBarKey = GlobalKey();
  @override
  final topBarKey = GlobalKey();
  @override
  final moduleKey = GlobalKey(), toolbarKey = GlobalKey();

  @override
  /// The open 课次素材 tab, or null when the shelf is away.
  ShelfTab? shelfTab, shelfShown;
  @override
  final shelfKey = GlobalKey();
  @override
  final dockKey = GlobalKey(), zoomKey = GlobalKey();
  @override
  Future<void> titlebar(bool canvas) async {
    try {
      await DesktopWindow.canvasTitleBar(canvas);
      if (canvas && !mounted) {
        await DesktopWindow.canvasTitleBar(false);
      }
    } on PlatformException catch (_) {
      // Window chrome is optional; canvas navigation remains in the toolbar.
    } on MissingPluginException catch (_) {
      // The embedded shell has no desktop title bar.
    }
  }

  @override
  void revealKeyboardComposer() {
    if (!mounted || document == null || _keyboardFramePending) return;
    final view = View.of(context);
    if (view.viewInsets.bottom == 0 && document!.keyboardLift == 0) return;
    _keyboardFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardFramePending = false;
      if (!mounted || document == null) return;
      final doc = document!;
      final stage = FocusManager.instance.primaryFocus?.context
          ?.findAncestorStateOfType<CanvasConversationCardViewState>();
      final inset = view.viewInsets.bottom;
      var lift = 0.0;
      if (inset > 0 &&
          stage?.owner == canvasScope &&
          stage?.widget.thread?.canvasAside == true &&
          canvasScope.reader.focusedMaterial == null &&
          !widget.fullscreen) {
        Rect? bounds(GlobalKey key) {
          final box = key.currentContext?.findRenderObject();
          return box is RenderBox && box.attached && box.hasSize
              ? MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size)
              : null;
        }

        final input = bounds(stage!.composer);
        final surface = bounds(canvasScope.input.inputSurface);
        if (input != null && surface != null) {
          var bottom = math.min(surface.bottom, (view.physicalSize.height - inset) / view.devicePixelRatio);
          final dock = bounds(dockKey);
          if (canvasScope.tools.penPlacement.edge == StudyDockEdge.bottom &&
              dock != null &&
              dock.left < input.right &&
              input.left < dock.right) {
            bottom = math.min(bottom, dock.top);
          }
          lift = math.max(0.0, doc.keyboardLift + input.bottom + Space.sm - bottom);
        }
      }
      if ((lift - doc.keyboardLift).abs() < .5) return;
      doc.keyboardLift = lift;
      canvasScope.viewport.motion.queueFrame();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  KeyEventResult earlyCanvasKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        !mounted ||
        document == null ||
        widget.fullscreen ||
        canvasScope.reader.focusedMaterial != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && canvasScope.input.contacts.active) {
      canvasScope.input.cancelInteraction();
      return KeyEventResult.handled;
    }
    return canvasShortcut(canvasScope,event.logicalKey,early:true)
        ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  @override
  bool handleKey(KeyEvent e) {
    if (document == null || (e is! KeyDownEvent && e is! KeyRepeatEvent)) {
      return false;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && canvasScope.input.contacts.active) {
      canvasScope.input.cancelInteraction();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && canvasScope.evidence.closeAnchor()) return true;
    if (e.logicalKey == LogicalKeyboardKey.escape && canvasScope.edits.editingConnectionId != null) {
      canvasScope.edits.dismissConnection();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape &&
        canvasScope.drawer.panelKey.currentState?.expanded == true) {
      canvasScope.drawer.panelKey.currentState?.dismiss();
      return true;
    }
    // Typing in the composer or a card must not switch tools.
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        (focus.widget is EditableText || focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    final k = e.logicalKey;
    final keys = HardwareKeyboard.instance;
    if (canvasScope.reader.focusedMaterial != null) {
      if (widget.fullscreen) return false;
      if (k != LogicalKeyboardKey.escape) return false;
      return canvasScope.evidence.returnFromSource();
    }
    // Esc steps back one level: composer, selection, then a followed citation.
    if (k == LogicalKeyboardKey.escape) {
      final edits = canvasScope.edits;
      if (edits.selectionReady || edits.selection.isNotEmpty ||
          (edits.detail.region == null && edits.detail.strokeIds.isNotEmpty)) {
        edits.clearSelection();
        return true;
      }
      if (canvasScope.viewport.visibility.clearSearchHit()) return true;
      return canvasScope.evidence.goBack();
    }
    if (canvasScope.input.contacts.active) return false;
    // Only arrow nudges repeat. Each view command gets one stop per press.
    if (e is KeyRepeatEvent && !const [
      LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown,
    ].contains(k)) {
      return false;
    }
    if (!keys.isAltPressed && canvasScope.edits.keyboardTransform(k, keys)) return true;
    return e is KeyDownEvent && canvasShortcut(canvasScope,k);
  }

  @override
  Widget buildAction(
    String label,
    IconData icon,
    VoidCallback? action, {
    Key? key,
    bool selected = false,
    bool compact = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    // A chosen tool sits in a tonal pill (M3 selected icon button).
    return IconButton(
      key: key,
      tooltip: label,
      onPressed: action,
      isSelected: selected,
      style: canvasToolFeedback(context, color: selected ? cs.onSecondaryContainer : cs.onSurface).merge(
        IconButton.styleFrom(
          minimumSize: compact ? const Size(32, 32) : const Size(40, 40),
          padding: EdgeInsets.all(compact ? 5 : 8),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          backgroundColor: selected ? cs.secondaryContainer : Colors.transparent,
        ),
      ),
      icon: Icon(icon, size: compact ? 20 : 22),
    );
  }

  @override
  Widget divider(bool vertical, {bool compact = false}) => SizedBox(
    width: vertical ? 28 : (compact ? 8 : 16),
    height: vertical ? (compact ? 8 : 16) : 28,
    child: Center(
      child: Container(
        width: vertical ? 28 : 1,
        height: vertical ? 1 : 28,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .14),
      ),
    ),
  );

  Widget _topAction(String label, IconData icon, VoidCallback? action, {Key? key, bool selected = false}) =>
      buildAction(label, icon, action, key: key, selected: selected, compact: true);

  static const topBarHeight = CanvasToolbarLayout.height;
  @override
  double get topBarsInset => CanvasToolbarLayout.top;
  bool get _stackTopBars => CanvasToolbarLayout.stacked(canvasScope.viewport.size.width);
  @override
  bool get showZoomControls => canvasScope.viewport.size.width >= 600;
  @override
  double get topBarsBottom => CanvasToolbarLayout.bottom(canvasScope.viewport.size.width);

  /// Related buttons share one glass capsule, as iOS 26 toolbars group
  /// them; a lone action keeps its own circle. Fewer panes also means fewer
  /// backdrop blurs over a playing video.
  Widget _topButtons(String id, List<List<Widget>> groups, {Key? key}) => SizedBox(
    key: key,
    height: topBarHeight,
    child: Row(
      key: ValueKey('study-top-$id'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var g = 0; g < groups.length; g++) ...[
          if (g > 0) SizedBox(width: canvasScope.viewport.size.width < 360 ? Space.xs : Space.sm),
          GlassSurface(
            radius: Corners.full,
            padding: EdgeInsets.symmetric(horizontal: groups[g].length > 1 ? Space.xxs : 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final a in groups[g])
                  SizedBox.square(
                    dimension: topBarHeight,
                    child: Center(child: a),
                  ),
              ],
            ),
          ),
        ],
      ],
    ),
  );

  @override
  Widget fixedTopBars() {
    // 返回 stands alone; the rest of each side is one group.
    final nav = _navigationActions();
    final navigation = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _topButtons('navigation', [nav.take(1).toList(), nav.skip(1).toList()], key: moduleKey),
        AnimatedSize(
          duration: Motion.durationOf(context, Motion.short3),
          child: canvasScope.evidence.bookmarks.isEmpty || canvasScope.reader.focusedMaterial != null
              ? const SizedBox.shrink()
              : GlassSurface(
                  radius: Corners.full,
                  child: TextButton.icon(
                    key: const ValueKey('study-previous-view'),
                    onPressed: canvasScope.evidence.goBack,
                    icon: const Icon(Icons.reply_rounded, size: 16),
                    label: Text(l10n.studyPreviousView),
                  ),
                ),
        ),
      ],
    );
    final actions = _topButtons('actions', [
      [_canvasMenu()],
    ]);
    final tools = GlassSurface(
      key: toolbarKey,
      radius: Corners.full,
      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
      child: SizedBox(
        key: const ValueKey('study-top-tools'),
        height: topBarHeight,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: _toolbarActions()),
        ),
      ),
    );
    return Positioned(
      top: topBarsInset,
      left: Space.sm,
      right: Space.sm,
      child: SizedBox(
        key: topBarKey,
        child: _stackTopBars
            ? Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(fit: BoxFit.scaleDown, child: navigation),
                        ),
                      ),
                      actions,
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  Align(alignment: Alignment.topCenter, child: tools),
                ],
              )
            : Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(fit: BoxFit.scaleDown, child: navigation),
                    ),
                  ),
                  Expanded(flex: 3, child: Center(child: tools)),
                  Expanded(
                    child: Align(alignment: Alignment.centerRight, child: actions),
                  ),
                ],
              ),
      ),
    );
  }

  VoidCallback _run(String name) => () {
    unawaited(canvasActions(canvasScope).execute('canvas/$name'));
  };

  List<Widget> _navigationActions() => [
    _topAction('返回', Icons.arrow_back, widget.onBack),
    _topAction('页面与材料', Icons.view_sidebar_outlined, _run('pages')),
    _topAction(l10n.folderRoot, Icons.folder_open_outlined, _run('folder')),
    _topAction(l10n.studyOpenAIConversation, Icons.forum_outlined, _run('conversation'), key: const ValueKey('study-ai-tab')),
    if (!widget.standalone)
      _topAction(l10n.studyShelf, Icons.inventory_2_outlined, _run('shelf'),
        key: const ValueKey('study-open-shelf'), selected: shelfTab != null),
  ];

  // During a gesture only the history and mode buttons can change. Keep
  // both appearances local to the current document, theme and layout.
  @override
  Widget toolbarChoice(bool Function() active, Widget Function(bool) button) {
    final on = button(true), off = button(false);
    return ValueListenableBuilder(
      valueListenable: canvasScope.edits.selectionTransform.controls,
      builder: (_, _, _) => active() ? on : off,
    );
  }

  List<Widget> _toolbarActions() {
    final d = document!;
    return [
      toolbarChoice(
        () => d.canUndo,
        (enabled) => _topAction(l10n.commonUndo, Icons.undo, enabled ? _run('undo') : null),
      ),
      toolbarChoice(
        () => d.canRedo,
        (enabled) => _topAction(l10n.studyRedo, Icons.redo, enabled ? _run('redo') : null),
      ),
      divider(false, compact: true),
      toolbarChoice(
        () => canvasScope.tools.activeTool == StudyTool.pan,
        (selected) => _topAction(
          l10n.studyPanTool,
          Icons.pan_tool_outlined,
          _run('pan'),
          key: const ValueKey('study-tool-pan'),
          selected: selected,
        ),
      ),
      toolbarChoice(
        () => canvasScope.tools.activeTool == StudyTool.select,
        (selected) => _topAction(
          l10n.studyReadTool,
          Icons.near_me_outlined,
          _run('select'),
          key: const ValueKey('study-tool-select'),
          selected: selected,
        ),
      ),
      divider(false, compact: true),
      _topAction(l10n.studyInsertTextNote, Icons.text_fields, _run('new-text')),
      _topAction(
        l10n.studyInsertMedia,
        Icons.add,
        _run('media'),
        key: const ValueKey('study-insert'),
      ),
      divider(false, compact: true),
      _topAction(l10n.studyLayers, Icons.layers_outlined, _run('layers')),
      _topAction('纸张背景', Icons.wallpaper_outlined, _run('paper')),
      if (canvasScope.repository.remotePending) ...[
        TextButton(onPressed: () => canvasScope.repository.resolveRemote(true), child: const Text('保留本机')),
        TextButton(onPressed: () => canvasScope.repository.resolveRemote(false), child: const Text('采用另一端')),
      ],
    ];
  }

  Widget _canvasMenu() => PopupMenuButton<String>(
    key: const ValueKey('study-menu'),
    tooltip: canvasScope.repository.saveError == null ? '画布菜单' : l10n.studySaveFailed,
    padding: EdgeInsets.zero,
    style:
        canvasToolFeedback(
          context,
          color: canvasScope.repository.saveError == null ? null : Theme.of(context).colorScheme.error,
          alert: canvasScope.repository.saveError != null,
        ).merge(
          IconButton.styleFrom(
            minimumSize: const Size(32, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
    icon: const Icon(Icons.more_horiz, size: 20),
    onSelected: (id) => unawaited(canvasActions(canvasScope).execute(id)),
    itemBuilder: (_) => [
      PopupMenuItem(enabled:false, child:Text(widget.title ?? widget.player?.lecture?.shortTitle ?? '学习画布')),
      if (canvasScope.repository.saveError == null && canvasScope.repository.status != l10n.studySaved)
        PopupMenuItem(enabled:false,child:Text(canvasScope.repository.status)),
      for (final a in canvasActions(canvasScope).actions.where((a)=>a.global))
        PopupMenuItem(value:a.id,enabled:a.enabled,key:ValueKey('study-menu-${a.id.substring(7)}'),child:Text(a.label)),
    ],
  );

  @override
  Future<void> paperSettings() async {
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          void change(VoidCallback action) {
            update(action);
            refresh(() {});
            unawaited(canvasScope.drawer.saveLayout());
          }

          return AlertDialog(
            title: const Text('纸张背景'),
            content: SizedBox(
              width: 280,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        for (final entry in const {
                          'blank': '空白',
                          'ruled': '横线',
                          'dots': '点阵',
                          'grid': '方格',
                        }.entries)
                          Semantics(
                            selected: canvasScope.tools.paperStyle == entry.key,
                            child: InkWell(
                              onTap: () => change(() => canvasScope.tools.paperStyle = entry.key),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                width: 126,
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: canvasScope.tools.paperStyle == entry.key
                                        ? StudyChrome.of(context).accent
                                        : StudyChrome.of(context).line,
                                    width: 1.5,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    CustomPaint(
                                      size: const Size(108, 48),
                                      painter: CanvasPaper(
                                        style: entry.key,
                                        color: canvasScope.tools.paperColor,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    Text(entry.value),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    const Text('底色'),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final entry in paperColors.entries)
                          ChoiceChip(
                            label: Text(entry.value),
                            backgroundColor: Color(entry.key),
                            selectedColor: Color(entry.key),
                            selected: canvasScope.tools.paperColor == entry.key,
                            onSelected: (_) => change(() => canvasScope.tools.paperColor = entry.key),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(c), child: const Text('完成'))],
          );
        },
      ),
    );
  }

  @override
  Future<void> pageIndex() async {
    final selected = await showDialog<VoidCallback>(
      context: context,
      builder: (c) => Dialog(
        child: SizedBox(
          width: 360,
          height: math.min(620, MediaQuery.sizeOf(c).height - 48),
          child: Column(
            children: [
              const ListTile(title: Text('页面与材料')),
              Expanded(
                child: ListView(
                  children: [
                    if (!widget.standalone) ...[
                      ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: const Text('课程资料'),
                        onTap: () => Navigator.pop(c, canvasScope.drawer.courseMaterials),
                      ),
                      ListTile(
                        leading: const Icon(Icons.video_library_outlined),
                        title: const Text('视频'),
                        onTap: () => Navigator.pop(c, canvasScope.drawer.videoModules),
                      ),
                    ],
                    for (final card in document!.cards)
                      ListTile(
                        leading: Icon(
                          card.type == 'pdf' || card.type == 'pdfdoc'
                              ? Icons.picture_as_pdf_outlined
                              : card.type == 'lecture' || card.type == 'video'
                              ? Icons.play_circle_outline
                              : Icons.description_outlined,
                        ),
                        title: Text(
                          canvasScope.scene.cardHeader(card).isEmpty
                              ? card.type
                              : canvasScope.scene.cardHeader(card),
                          maxLines: 2,
                        ),
                        onTap: () => Navigator.pop<VoidCallback>(c, () => _locateMaterial(card)),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted) selected?.call();
  }

  void _locateMaterial(StudyCard card) {
    if (document?.cards.contains(card) != true) return;
    if (card.derivedAsideCard) {
      canvasScope.evidence.centerInReadingArea(card.visualBounds, fromStart: true);
      return;
    }
    document!.camera = canvasScope.viewport.size.center(Offset.zero) - card.rect.center * document!.zoom;
    canvasScope.viewport.cameraChanged();
  }
}
