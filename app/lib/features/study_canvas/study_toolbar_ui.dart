part of 'study_canvas.dart';

const _paperColors = {
  0xffffffff: '白色',
  0xfffff6dd: '米色',
  0xffeef5e8: '浅绿',
  0xffeef0f4: '浅灰',
};

/// Only the foreground reacts. A selection action has a 44 dp hit target
/// over a 32 dp surface, so painting the target would spill onto the paper.
ButtonStyle _canvasToolFeedback(
  BuildContext context, {
  Color? color,
  bool alert = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final normal = color ?? scheme.onSurface;
  final active = alert
      ? Color.lerp(normal, scheme.onSurface, .24)!
      : scheme.primary;
  final foreground = WidgetStateProperty.resolveWith<Color>((states) {
    if (states.contains(WidgetState.disabled)) {
      return normal.withValues(alpha: .38);
    }
    if (states.contains(WidgetState.pressed)) {
      return active.withValues(alpha: .72);
    }
    if (states.contains(WidgetState.hovered) ||
        states.contains(WidgetState.focused)) {
      return active;
    }
    return normal;
  });
  return ButtonStyle(
    iconColor: foreground,
    foregroundColor: foreground,
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    animationDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 100),
  );
}

/// Pens, swatches and width samples already encode information in their colour.
Widget _artworkFeedback(
  BuildContext context,
  Set<WidgetState> states,
  Widget? child,
) {
  final focused = states.contains(WidgetState.focused);
  final opacity = states.contains(WidgetState.pressed)
      ? .72
      : states.contains(WidgetState.hovered)
      ? .82
      : 1.0;
  return DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(4),
      border: focused
          ? Border.all(color: Theme.of(context).colorScheme.primary)
          : null,
    ),
    child: AnimatedOpacity(
      opacity: opacity,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 100),
      child: child,
    ),
  );
}

/// Feed the same InkWell states to the custom-painted pen controls.
class _CanvasInkTool extends StatefulWidget {
  const _CanvasInkTool({
    this.inkKey,
    required this.onTap,
    this.onLongPress,
    required this.child,
  });
  final Key? inkKey;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<_CanvasInkTool> createState() => _CanvasInkToolState();
}

class _CanvasInkToolState extends State<_CanvasInkTool> {
  final states = WidgetStatesController();
  @override
  void dispose() {
    states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<Set<WidgetState>>(
        valueListenable: states,
        builder: _artworkFeedback,
        child: InkWell(
          key: widget.inkKey,
          statesController: states,
          overlayColor: const WidgetStatePropertyAll(Colors.transparent),
          splashFactory: NoSplash.splashFactory,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: widget.child,
        ),
      );
}

// Layout and interaction reference: Notein 1.2.607.0 on the user's tablet.
// Independently drawn controls; provenance is retained in drawing-controls.md.
extension _StudyToolbars on StudyCanvasState {
  Widget _action(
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
      style:
          _canvasToolFeedback(
            context,
            color: selected ? cs.onSecondaryContainer : cs.onSurface,
          ).merge(
            IconButton.styleFrom(
              minimumSize: compact ? const Size(32, 32) : const Size(40, 40),
              padding: EdgeInsets.all(compact ? 5 : 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: selected
                  ? cs.secondaryContainer
                  : Colors.transparent,
            ),
          ),
      icon: Icon(icon, size: compact ? 20 : 22),
    );
  }

  Widget _divider(bool vertical, {bool compact = false}) => SizedBox(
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

  Widget _topAction(
    String label,
    IconData icon,
    VoidCallback? action, {
    Key? key,
    bool selected = false,
  }) =>
      _action(label, icon, action, key: key, selected: selected, compact: true);

  static const _topBarHeight = CanvasToolbarLayout.height;
  double get _topBarsInset => CanvasToolbarLayout.top;
  bool get _stackTopBars => CanvasToolbarLayout.stacked(_viewport.width);
  bool get _showZoomControls => _viewport.width >= 600;
  double get _topBarsBottom => CanvasToolbarLayout.bottom(_viewport.width);

  /// Related buttons share one glass capsule, as iOS 26 toolbars group
  /// them; a lone action keeps its own circle. Fewer panes also means fewer
  /// backdrop blurs over a playing video.
  Widget _topButtons(String id, List<List<Widget>> groups, {Key? key}) =>
      SizedBox(
        key: key,
        height: _topBarHeight,
        child: Row(
          key: ValueKey('study-top-$id'),
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var g = 0; g < groups.length; g++) ...[
              if (g > 0)
                SizedBox(width: _viewport.width < 360 ? Space.xs : Space.sm),
              GlassSurface(
                radius: Corners.full,
                padding: EdgeInsets.symmetric(
                  horizontal: groups[g].length > 1 ? Space.xxs : 0,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final a in groups[g])
                      SizedBox.square(
                        dimension: _topBarHeight,
                        child: Center(child: a),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      );

  Widget _fixedTopBars() {
    // 返回 stands alone; the rest of each side is one group.
    final nav = _navigationActions();
    final navigation = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _topButtons('navigation', [
          nav.take(1).toList(),
          nav.skip(1).toList(),
        ], key: _moduleKey),
        AnimatedSize(
          duration: Motion.durationOf(context, Motion.short3),
          child: _bookmarks.isEmpty || _focusedMaterial != null
              ? const SizedBox.shrink()
              : GlassSurface(
                  radius: Corners.full,
                  child: TextButton.icon(
                    onPressed: _goBack,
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
      key: _toolbarKey,
      radius: Corners.full,
      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
      child: SizedBox(
        key: const ValueKey('study-top-tools'),
        height: _topBarHeight,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: _toolbarActions(),
          ),
        ),
      ),
    );
    return Positioned(
      top: _topBarsInset,
      left: Space.sm,
      right: Space.sm,
      child: SizedBox(
        key: _topBarKey,
        child: _stackTopBars
            ? Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: navigation,
                          ),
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
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: navigation,
                      ),
                    ),
                  ),
                  Expanded(flex: 3, child: Center(child: tools)),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: actions,
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  List<Widget> _navigationActions() => [
    _topAction('返回', Icons.arrow_back, widget.onBack),
    _topAction('页面与材料', Icons.view_sidebar_outlined, _pageIndex),
    _topAction(
      l10n.folderRoot,
      Icons.folder_open_outlined,
      _openMaterialFolder,
    ),
    _topAction(l10n.studyPasteLink, Icons.add_link, _importMediaLink,
        key: const ValueKey('study-paste-link')),
    _topAction(l10n.studyOpenAIConversation, Icons.forum_outlined, () {
      final archive = _threads
          .where((c) => !c.canvasAside && c.id == _activeConversation)
          .firstOrNull;
      if (archive != null && _selection.isEmpty && _regionSelection == null) {
        _activateThread(archive.id);
      } else {
        unawaited(_ask());
      }
    }, key: const ValueKey('study-ai-tab')),
    if (!widget.standalone)
      _topAction(
        l10n.studyShelf,
        Icons.inventory_2_outlined,
        () => _toggleShelf(),
        key: const ValueKey('study-open-shelf'),
        selected: _shelfTab != null,
      ),
  ];

  // During a gesture only the history and mode buttons can change. Keep
  // both appearances local to the current document, theme and layout.
  Widget _toolbarChoice(bool Function() active, Widget Function(bool) button) {
    final on = button(true), off = button(false);
    return ValueListenableBuilder(
      valueListenable: _transform.controls,
      builder: (_, _, _) => active() ? on : off,
    );
  }

  List<Widget> _toolbarActions() {
    final d = document!;
    return [
      _toolbarChoice(
        () => d.canUndo,
        (enabled) =>
            _topAction(l10n.commonUndo, Icons.undo, enabled ? d.undo : null),
      ),
      _toolbarChoice(
        () => d.canRedo,
        (enabled) =>
            _topAction(l10n.studyRedo, Icons.redo, enabled ? d.redo : null),
      ),
      _divider(false, compact: true),
      _toolbarChoice(
        () => _tool == StudyTool.pan,
        (selected) => _topAction(
          l10n.studyPanTool,
          Icons.pan_tool_outlined,
          () => _chooseTool(StudyTool.pan),
          key: const ValueKey('study-tool-pan'),
          selected: selected,
        ),
      ),
      _toolbarChoice(
        () => _tool == StudyTool.select,
        (selected) => _topAction(
          l10n.studyReadTool,
          Icons.near_me_outlined,
          () => _chooseTool(StudyTool.select),
          key: const ValueKey('study-tool-select'),
          selected: selected,
        ),
      ),
      _divider(false, compact: true),
      _topAction('插入文字笔记', Icons.text_fields, () => _text()),
      _topAction('插入图片、PDF 或文件', Icons.image_outlined, () => _import()),
      _divider(false, compact: true),
      _topAction(l10n.studyLayers, Icons.layers_outlined, _layers),
      if (_pluginsOffered)
        _topAction(
          l10n.studyPlugins,
          Icons.extension_outlined,
          _plugins,
          key: const ValueKey('study-plugins'),
        ),
      _topAction('纸张背景', Icons.wallpaper_outlined, _paperSettings),
      if (_remotePending) ...[
        TextButton(
          onPressed: () => _resolveRemote(true),
          child: const Text('保留本机'),
        ),
        TextButton(
          onPressed: () => _resolveRemote(false),
          child: const Text('采用另一端'),
        ),
      ],
    ];
  }

  Widget _canvasMenu() => PopupMenuButton<String>(
    tooltip: _saveError == null ? '画布菜单' : l10n.studySaveFailed,
    padding: EdgeInsets.zero,
    style:
        _canvasToolFeedback(
          context,
          color: _saveError == null
              ? null
              : Theme.of(context).colorScheme.error,
          alert: _saveError != null,
        ).merge(
          IconButton.styleFrom(
            minimumSize: const Size(32, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
    icon: const Icon(Icons.more_horiz, size: 20),
    onSelected: (v) {
      switch (v) {
        case 'sessions':
          unawaited(_manageDeskSessions());
        case 'desk':
          unawaited(_openDesk());
        case 'save':
          flush();
        case 'fit':
          _fit();
        case 'record':
          unawaited(_recordingCard == null ? _startRecording() : _finishRecording());
        case 'paste':
          unawaited(_import(fromClipboard: true));
        case 'fork':
          unawaited(_forkCard());
        case 'brush':
          _advancedPenSettings();
        case 'links':
          _connectionSettings();
        case 'export':
          exportRecovery();
        case 'new-canvas':
          widget.onNewCanvas?.call();
      }
    },
    itemBuilder: (_) => [
      PopupMenuItem(
        enabled: false,
        child: Text(
          widget.title ?? widget._player?.lecture?.shortTitle ?? '学习画布',
        ),
      ),
      if (_saveError != null)
        PopupMenuItem(value: 'save', child: Text(l10n.studySaveFailed))
      else if (_status != l10n.studySaved)
        PopupMenuItem(enabled: false, child: Text(_status)),
      PopupMenuItem(value: 'sessions', child: Text(l10n.bridgeSessions)),
      PopupMenuItem(value: 'desk', child: Text(_deskRun == null ? '整理当前画布' : '查看整理进度')),
      if (!_showZoomControls)
        PopupMenuItem(value: 'fit', child: Text(l10n.studyFit)),
      PopupMenuItem(value:'record', enabled: !_recordingTransition, child:Text(_recordingCard == null ? l10n.studyRecordStart : l10n.studyRecordStop)),
      PopupMenuItem(value: 'paste', child: Text(l10n.commonPaste)),
      PopupMenuItem(value: 'fork', child: Text(l10n.studyForkCard)),
      const PopupMenuItem(value: 'brush', child: Text('画笔与橡皮设置')),
      const PopupMenuItem(value: 'links', child: Text('管理知识关联')),
      const PopupMenuItem(value: 'export', child: Text('导出画布副本')),
      if (widget.onNewCanvas != null)
        PopupMenuItem(value: 'new-canvas', child: Text(l10n.studyCreateBlankCanvas)),
    ],
  );

  Future<void> _paperSettings() async {
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) {
          void change(VoidCallback action) {
            _update(action);
            refresh(() {});
            unawaited(_saveLayout());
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
                            selected: _paperStyle == entry.key,
                            child: InkWell(
                              onTap: () =>
                                  change(() => _paperStyle = entry.key),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                width: 126,
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: _paperStyle == entry.key
                                        ? StudyChrome.of(context).accent
                                        : StudyChrome.of(context).line,
                                    width: 1.5,
                                  ),
                                ),
                                child: Column(
                                  children: [
                                    CustomPaint(
                                      size: const Size(108, 48),
                                      painter: _Paper(
                                        style: entry.key,
                                        color: _paperColor,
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
                        for (final entry in _paperColors.entries)
                          ChoiceChip(
                            label: Text(entry.value),
                            backgroundColor: Color(entry.key),
                            selectedColor: Color(entry.key),
                            selected: _paperColor == entry.key,
                            onSelected: (_) =>
                                change(() => _paperColor = entry.key),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: const Text('完成'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _pageIndex() async {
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
                        onTap: () => Navigator.pop(c, _courseMaterials),
                      ),
                      ListTile(
                        leading: const Icon(Icons.video_library_outlined),
                        title: const Text('视频'),
                        onTap: () => Navigator.pop(c, _videoModules),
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
                          _cardHeader(card).isEmpty ? card.type : _cardHeader(card),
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
      _centerInReadingArea(card.visualBounds, fromStart: true);
      return;
    }
    document!.camera =
        _viewport.center(Offset.zero) - card.rect.center * document!.zoom;
    _cameraChanged();
  }
}

/// Leave native macOS window controls free to receive clicks.
class _MacWindowDragStrip extends StatelessWidget {
  const _MacWindowDragStrip();

  @override
  Widget build(BuildContext context) => const Padding(
        padding: EdgeInsets.only(left: 80),
        child: DragToMoveArea(child: SizedBox.expand()),
      );
}
