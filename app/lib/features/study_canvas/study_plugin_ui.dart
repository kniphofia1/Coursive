part of 'study_canvas.dart';

/// The slot target plugin canvas tools render in (`uiSlotCatalog`).
const _canvasTools = 'canvas.toolbar.tools';

// Plugin controls are live only under the selection tool. A drag has a
// transient preview and commits once on release.
extension _StudyPlugins on StudyCanvasState {
  /// The enabled plugin ids, or none outside the app shell.
  Set<String> _activePlugins() {
    try {
      return {
        for (final p in context.watch<PluginStore>().active) '${p['id']}',
      };
    } catch (_) {
      return const {};
    }
  }

  /// The canvas tools of enabled plugins, or none outside the app shell.
  List<UiSlotContribution> _canvasToolContributions(BuildContext context) {
    try {
      return context.watch<UiSlotRegistry>().contributions(_canvasTools);
    } catch (_) {
      return const [];
    }
  }

  /// The plugin sheet is offered when a plugin contributes a canvas tool or
  /// the canvas holds plugin objects.
  bool get _pluginsOffered =>
      document!.pluginObjects.isNotEmpty || _hasCanvasTools;

  String _pluginTitle(String id) {
    try {
      return '${context.read<PluginStore>().byId(id)?['title'] ?? id}';
    } catch (_) {
      return id;
    }
  }

  Iterable<Widget> _cardSlotItems(StudyCard card) sync* {
    final registry = context.read<UiSlotRegistry?>();
    if (registry == null) return;
    for (final c in registry.contributions('canvas.card.actions')) {
      yield PluginViewPatchScope(
        onPatch: _pluginPatch,
        child: SizedBox(
          width: 240,
          child: _CanvasSlot(c, {
            'card_id': card.id,
            'type': card.type,
            'title': _cardHeader(card),
            'canvas_revision': document!.pluginRevision,
          }),
        ),
      );
    }
  }

  Widget _pluginObject(StudyPluginObject o, Rect stage, bool active) =>
      Positioned(
        key: ValueKey('study-plugin/${o.id}'),
        left: o.rect.left - stage.left,
        top: o.rect.top - stage.top,
        width: o.rect.width,
        height: o.rect.height,
        child: ValueListenableBuilder<bool>(
          valueListenable: _pinching,
          builder: (context, pinching, child) {
            final enabled =
                !pinching &&
                _tool == StudyTool.select &&
                !_snapshotting &&
                o.mode != 'fixed';
            return IgnorePointer(
              ignoring: !enabled,
              child: _PluginGesture(
                object: o,
                enabled: enabled,
                document: document!,
                open: () => _openPluginReader(o.id),
                child: child!,
              ),
            );
          },
          child: RepaintBoundary(
            child: RotatedBox(
              quarterTurns: o.quarterTurns,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRect(child: _pluginBody(o, active)),
                  if (o.mode != 'fixed') ...[
                    Positioned(
                      top: 0,
                      right: 40,
                      child: IconButton(
                        tooltip: l10n.studyOpenMaterial,
                        icon: const Icon(Icons.open_in_full_rounded, size: 16),
                        onPressed: () => _openPluginReader(o.id),
                      ),
                    ),
                    Positioned(
                      top: 0,
                      right: 0,
                      child: PopupMenuButton<String>(
                        tooltip: l10n.commonMore,
                        icon: const Icon(Icons.more_horiz, size: 16),
                        onSelected: (value) async {
                          final d = document!;
                          if (value == 'delete') {
                            d.removePluginObject(o.id);
                            return;
                          }
                          final title = await _askCardTitle(o.title);
                          if (mounted && document == d && title != null) {
                            d.renamePluginObject(o, title);
                          }
                        },
                        itemBuilder: (_) => [
                          if (o.mode == 'edit')
                            PopupMenuItem(
                              value: 'rename',
                              child: Text(l10n.commonRename),
                            ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(l10n.studyCardDelete),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );

  Widget _pluginBody(StudyPluginObject object, bool active) {
    final fallback = SingleChildScrollView(
      child: CanvasFallback(model: object.fallback),
    );
    if (!active) return fallback;
    final key = '${object.pluginId}/${object.rendererId}';
    final registry = context.read<UiSlotRegistry?>();
    final matches =
        registry
            ?.contributions('canvas.card.renderer')
            .where((c) => c.slotKey == key && c.pluginId == object.pluginId)
            .toList() ??
        [];
    if (matches.isEmpty &&
        !(object.json()['content']['data'] as Map? ?? {}).containsKey(
          'renderer',
        )) {
      return _StudyPluginCard(
        object: object,
        plugin: _pluginTitle(object.pluginId),
      );
    }
    if (matches.length != 1) return fallback;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: PluginRenderFallback(
        fallback: fallback,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 40, 12, 12),
          child: PluginViewPatchScope(
            onPatch: (id, patch) async {
              if (id != object.pluginId ||
                  document?.pluginById(object.id) != object) {
                return;
              }
              if (patch.patch['canvas'] != null && object.mode != 'edit') {
                return;
              }
              await _pluginPatch(id, patch);
            },
            child: _CanvasSlot(matches.single, {
              'object': object.json(),
              'canvas_revision': document!.pluginRevision,
            }, fallback: fallback),
          ),
        ),
      ),
    );
  }

  void _openPluginReader(String id) {
    final d = document!;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (route) => PluginViewPatchScope(
          onPatch: _pluginPatch,
          child: ListenableBuilder(
            listenable: d,
            builder: (route, _) {
              final object = d.pluginById(id);
              final active =
                  route.watch<PluginStore?>()?.active.any(
                    (p) => p['id'] == object?.pluginId,
                  ) ??
                  false;
              if (object != null && active) {
                final page = route.watch<PluginNavigationRegistry?>()?.byRoute(
                  'plugin:${object.pluginId}:${object.rendererId}',
                );
                if (page != null &&
                    page.pluginId == object.pluginId &&
                    page.renderer == 'web-ui' &&
                    route.read<PluginPageBuilderRegistry?>() != null) {
                  return PluginPageOutlet(page: page);
                }
              }
              return Scaffold(
                appBar: AppBar(
                  title: Text(object?.title ?? l10n.studyEvidenceMissing),
                ),
                body: object == null
                    ? Center(child: Text(l10n.studyEvidenceMissing))
                    : _pluginBody(object, active),
              );
            },
          ),
        ),
      ),
    );
  }

  /// What a canvas tool may read as `context.*`: this lecture, the revision a
  /// batch is checked against, the centre of the view in canvas units and the
  /// plugin's own objects. Nothing of another plugin is passed.
  Map<String, dynamic> _pluginContext(String pluginId) {
    final d = document!, centre = _world(_viewport.center(Offset.zero));
    return {
      'lecture_id': widget.ctl.lectureId,
      'canvas_revision': d.pluginRevision,
      'canvas_x': centre.dx,
      'canvas_y': centre.dy,
      'canvas_objects': [
        for (final o in d.pluginObjects)
          if (o.pluginId == pluginId) {'id': o.id, 'revision': o.revision},
      ],
    };
  }

  void _plugins() {
    final d = document!;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => PluginViewPatchScope(
        onPatch: _pluginPatch,
        child: ListenableBuilder(
          listenable: d,
          builder: (sheet, _) {
            final tools = _canvasToolContributions(sheet);
            return SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheet).height * .75,
                ),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: Space.md),
                  children: [
                    ListTile(title: Text(l10n.studyPlugins)),
                    for (final c in tools)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                          vertical: Space.xs,
                        ),
                        child: c.builder(sheet, _pluginContext(c.pluginId)),
                      ),
                    if (tools.isEmpty)
                      ListTile(
                        dense: true,
                        title: Text(l10n.studyPluginsNoTools),
                      ),
                    if (d.pluginObjects.isNotEmpty)
                      ListTile(title: Text(l10n.studyPluginObjects)),
                    for (final o in d.pluginObjects)
                      ListTile(
                        key: ValueKey('study-plugin-entry/${o.id}'),
                        leading: const Icon(Icons.extension_outlined),
                        title: Text(o.title),
                        subtitle: Text(
                          [
                            _pluginTitle(o.pluginId),
                            if (o.source.isNotEmpty) o.source,
                          ].join(' · '),
                        ),
                        onTap: () {
                          Navigator.pop(sheet);
                          _flyTo(
                            _viewport.center(Offset.zero) -
                                o.rect.center * d.zoom,
                            d.zoom,
                          );
                        },
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: l10n.studyPluginObjectExport,
                              icon: const Icon(Icons.download_rounded),
                              onPressed: () => _exportPluginObject(o),
                            ),
                            IconButton(
                              tooltip: l10n.studyPluginObjectRemove,
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => d.removePluginObject(o.id),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// Commits a tool's `canvas` batch: checked whole against the current plugin
  /// objects, shown for approval when it overwrites or deletes, and refused
  /// whole when the canvas changed in between.
  Future<void> _pluginPatch(String pluginId, PluginViewPatch patch) async {
    final d = document, raw = patch.patch['canvas'];
    if (d == null || raw == null || !_enabledPlugins.contains(pluginId)) return;
    try {
      final batch = d.checkPluginBatch(pluginId, raw);
      if (batch.needsApproval && !await _approvePluginBatch(batch)) return;
      if (!mounted || d != document || !_enabledPlugins.contains(pluginId)) {
        return;
      }
      d.commitPluginBatch(batch);
    } on FormatException catch (e) {
      _toast(l10n.studyPluginBatchFailed(e.message));
    }
  }

  Future<bool> _approvePluginBatch(StudyPluginBatch batch) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.studyPluginBatchTitle(_pluginTitle(batch.pluginId))),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (batch.label.isNotEmpty) Text(batch.label),
              for (final o in batch.created)
                Text(l10n.studyPluginBatchCreate(o.title)),
              for (final o in batch.updated)
                Text(l10n.studyPluginBatchUpdate(o.title)),
              for (final o in batch.deleted)
                Text(l10n.studyPluginBatchDelete(o.title)),
              for (final edge in batch.edges)
                Text('+ ${edge.from} → ${edge.to}  ${edge.label}'),
              for (final edge in batch.removedEdges)
                Text('− ${edge.from} → ${edge.to}  ${edge.label}'),
              const SizedBox(height: Space.sm),
              Text(l10n.studyPluginBatchUndo),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.pluginProposalReject),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.studyPluginBatchApply),
          ),
        ],
      ),
    );
    return approved == true;
  }

  Future<void> _exportPluginObject(StudyPluginObject o) async {
    try {
      final saved = await _saveCanvasText(
        const JsonEncoder.withIndent('  ').convert(o.json()),
        name: '${o.title}.json',
        mime: 'application/json',
      );
      if (saved && mounted) _toast(l10n.studyPluginObjectExported(o.title));
    } catch (e) {
      if (mounted) _toast(l10n.studyExportError('$e'));
    }
  }
}

/// A plugin object whose plugin is enabled: its title, text, source and owner,
/// drawn by the host from the stored content.
class _StudyPluginCard extends StatelessWidget {
  const _StudyPluginCard({required this.object, required this.plugin});

  final StudyPluginObject object;
  final String plugin;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme, tt = Theme.of(context).textTheme;
    final muted = tt.labelSmall?.copyWith(color: cs.onSurfaceVariant);
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: Corners.all(Corners.lg),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension_outlined, size: 16, color: cs.primary),
              const SizedBox(width: Space.xs),
              Expanded(
                child: Text(
                  plugin,
                  style: muted,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.xs),
          Text(
            object.title,
            style: tt.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          if (object.text.isNotEmpty) ...[
            const SizedBox(height: Space.xs),
            Expanded(
              child: Text(
                object.text,
                style: tt.bodySmall,
                overflow: TextOverflow.fade,
              ),
            ),
          ] else
            const Spacer(),
          if (object.source.isNotEmpty)
            Text(
              object.source,
              style: muted,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
        ],
      ),
    );
  }
}

class _CanvasSlot extends StatelessWidget {
  const _CanvasSlot(
    this.slot,
    this.data, {
    this.fallback = const SizedBox.shrink(),
  });
  final UiSlotContribution slot;
  final Map<String, dynamic> data;
  final Widget fallback;
  @override
  Widget build(BuildContext context) {
    final registered = context.watch<UiSlotRegistry?>()?.contributions(
      slot.target,
    );
    if (registered == null || !registered.contains(slot)) return fallback;
    try {
      return KeyedSubtree(
        key: ValueKey(slot.registrationKey),
        child: slot.builder(context, Map.unmodifiable(data)),
      );
    } catch (_) {
      return fallback;
    }
  }
}

class _PluginGesture extends StatefulWidget {
  const _PluginGesture({
    required this.object,
    required this.document,
    required this.enabled,
    required this.open,
    required this.child,
  });
  final StudyPluginObject object;
  final StudyDocument document;
  final bool enabled;
  final VoidCallback open;
  final Widget child;
  @override
  State<_PluginGesture> createState() => _PluginGestureState();
}

class _PluginGestureState extends State<_PluginGesture> {
  Offset delta = Offset.zero;
  bool moving = false;
  @override
  void didUpdateWidget(_PluginGesture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled ||
        widget.object != oldWidget.object ||
        widget.document != oldWidget.document) {
      moving = false;
      delta = Offset.zero;
    }
  }

  void reset() => setState(() {
    moving = false;
    delta = Offset.zero;
  });
  @override
  Widget build(BuildContext context) {
    final canMove = widget.enabled && widget.object.movable;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
      },
      onTap: widget.enabled ? widget.open : null,
      onPanStart: canMove ? (_) => moving = true : null,
      onPanUpdate: canMove
          ? (e) {
              if (moving) setState(() => delta += e.delta);
            }
          : null,
      onPanCancel: reset,
      onPanEnd: canMove
          ? (_) {
              if (moving) {
                widget.document.movePluginObject(widget.object, delta);
              }
              reset();
            }
          : null,
      child: Transform.translate(offset: delta, child: widget.child),
    );
  }
}
