import 'dart:async';

import '../../core/api.dart';
import '../export/bundle_exporter.dart';
import '../export/export_destination.dart';
import '../../core/platform_drop_target.dart';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/open_path.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/horizontal_scroller.dart';
import '../../widgets/states.dart';
import '../library/notebooks.dart';
import '../library/canvas_navigation.dart';
import 'canvas_preview.dart';
import 'new_canvas_card.dart';

final canvasBundleType = XTypeGroup(
  label: l10n.canvasBundleType,
  extensions: const ['coursive'],
  mimeTypes: const ['application/zip'],
  uniformTypeIdentifiers: const ['app.coursive.canvas-bundle'],
);

bool _isBundle(XFile f) => path.extension(f.name).toLowerCase() == '.coursive';

/// Opens dropped .coursive packages as new notebooks, the last one in the
/// editor; other files start a canvas of their own.
Future<void> importCanvasFiles(BuildContext context, List<XFile> files) async {
  if (files.isEmpty) return;
  final bundles = files.where(_isBundle).toList();
  files = files.where((f) => !_isBundle(f)).toList();
  Map? last;
  var shared = false;
  for (final file in bundles) {
    last = await context.read<AppState>().api.importCanvasBundle(
      file.openRead(),
      await file.length(),
    ) as Map;
    if (!context.mounted) return;
    shared |= last['bundle_mode'] == 'share';
  }
  if (shared) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.bundleSharedImport)),
    );
  }
  if (last != null && files.isEmpty) {
    await openCanvasSummary(context, last);
    return;
  }
  if (files.isEmpty) return;
  final title = path.basenameWithoutExtension(files.first.name);
  await startCanvas(
    context,
    title: title.characters.take(100).toString(),
    files: files,
  );
}

class CanvasGrid extends StatefulWidget {
  const CanvasGrid({super.key, this.dense = false});

  /// One row of compact cards, for a strip too low for paper-like ones.
  final bool dense;
  @override
  State<CanvasGrid> createState() => _CanvasGridState();
}

class _CanvasGridState extends State<CanvasGrid> {
  var working = false;
  var hovering = false;
  Future<List>? canvases;
  bool _preview = false;
  StreamSubscription? events;

  Future<List> load() => context.read<AppState>().dashboardCanvases();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.watch<AppState>();
    if (!app.previewing && (canvases == null || _preview)) canvases = load();
    _preview = app.previewing;
  }

  @override
  void initState() {
    super.initState();
    events = context.read<AppState>().events.listen((e) {
      if ([
        'canvas_changed',
        'canvas_opened',
        'sync_done',
        'notes_changed',
        'lecture_changed',
      ].contains(e['type'])) {
        refresh();
      }
    });
  }

  void refresh() {
    if (mounted) {
      setState(() {
        canvases = load();
      });
    }
  }

  Future<void> _importFiles(List<XFile> files) async {
    if (working || files.isEmpty || context.read<AppState>().previewing) return;
    setState(() => working = true);
    try {
      await importCanvasFiles(context, files);
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    } finally {
      if (mounted) {
        setState(() => working = false);
        refresh();
      }
    }
  }

  Future<void> _pickBundle() async {
    final XFile? file;
    try {
      file = await openFile(acceptedTypeGroups: [canvasBundleType]);
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
      return;
    }
    if (file != null) await _importFiles([file]);
  }

  Future<void> _export(Map item, String mode) async {
    final api = context.read<AppState>().api;
    const destination = ExportDestination();
    setState(() => working = true);
    try {
      final target = await destination.save(
        context,
        '${item['title'] ?? l10n.canvasUntitled}',
        CanvasFormat.bundle,
        (file) =>
            BundleExporter(api).write(item['id'] as String, file, mode: mode),
      );
      if (mounted && target != null) {
        showToast(
          context,
          l10n.canvasBundleSaved,
          action: destination.mobile ? null : l10n.commonShowInFolder,
          onAction: destination.mobile ? null : () => revealPath(target),
          kind: ToastKind.success,
        );
      }
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _togglePin(Map item) async {
    final id = item['id'] as String;
    final pinned = item['pinned'] == true;
    try {
      await context.read<AppState>().api.patchCanvas(id, {'pinned': !pinned});
      refresh();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  Future<void> _rename(Map item) async {
    final id = item['id'] as String;
    final form = GlobalKey<FormState>();
    var name = '${item['title'] ?? ''}';
    final next = await showDialog<String>(
      context: context,
      builder: (c) {
        void save() {
          if (form.currentState!.validate()) Navigator.pop(c, name.trim());
        }
        return AlertDialog(
          title: Text(l10n.commonRename),
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: name,
              autofocus: true,
              maxLength: 100,
              onChanged: (value) => name = value,
              onFieldSubmitted: (_) => save(),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (v) => v == null || v.trim().isEmpty ? l10n.canvasNameRequired : null,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(l10n.commonCancel)),
            FilledButton(onPressed: save, child: Text(l10n.commonSave)),
          ],
        );
      },
    );
    if (!mounted || next == null || next.isEmpty || next == item['title']) {
      return;
    }
    try {
      await context.read<AppState>().api.patchCanvas(id, {'title': next});
      refresh();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  Future<void> _delete(Map item) async {
    final id = item['id'] as String;
    final title = '${item['title'] ?? l10n.canvasUntitled}';
    final isLecture = item['kind'] == 'lecture';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l10n.canvasDeleteTitle),
        content: Text(
          isLecture
              ? l10n.canvasDeleteLectureBody(title)
              : l10n.canvasDeleteBody(title),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(c).colorScheme.error,
              foregroundColor: Theme.of(c).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(c, true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await context.read<AppState>().api.deleteCanvas(id);
      refresh();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  @override
  void dispose() {
    events?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return PlatformDropTarget(
      onDragEntered: (_) => setState(() => hovering = true),
      onDragExited: (_) => setState(() => hovering = false),
      onDragDone: (detail) {
        setState(() => hovering = false);
        if (detail.files.isNotEmpty) _importFiles(detail.files);
      },
      child: LayoutBuilder(
        builder: (context, box) {
          // Cards keep a paper-like ratio within whatever height they get.
          final dense = widget.dense;
          final h = box.maxHeight.isFinite
              ? box.maxHeight
              : (dense ? 64.0 : 196.0);
          final w = dense ? 228.0 : (h * 1.08).clamp(176.0, 232.0);
          final first = dense ? 176.0 : w;
          return FutureBuilder<List>(
            future: canvases,
            initialData: app.home?.valid == true ? app.home!.canvases : null,
            builder: (context, snap) {
              final loading =
                  snap.connectionState != ConnectionState.done && !snap.hasData;
              final items = snap.data ?? const [];
              final count =
                  1 + (loading ? 2 : items.length) + (snap.hasError ? 1 : 0);
              return SizedBox(
                height: h,
                child: HorizontalScroller(
                  builder: (controller) => ListView.separated(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    padding: EdgeInsets.only(
                      right: Space.lg,
                      top: dense ? Space.xxs : Space.sm,
                      bottom: dense ? Space.xxs : Space.sm,
                      left: Space.xs,
                    ),
                    itemCount: count,
                    separatorBuilder: (_, _) => const SizedBox(width: Space.md),
                    itemBuilder: (context, i) {
                      if (i == 0) {
                        return SizedBox(
                          width: first,
                          child: CanvasNewCanvasCard(
                            dense: dense,
                            dropping: hovering,
                            working: working,
                            empty: !loading && items.isEmpty,
                            onTap: () async {
                              await startCanvas(context);
                              refresh();
                            },
                            onImport: _pickBundle,
                          ),
                        );
                      }
                      if (loading) {
                        return SizedBox(
                          width: w,
                          child: const CanvasCardSkeleton(),
                        );
                      }
                      if (i > items.length) {
                        return Center(
                          child: TextButton.icon(
                            onPressed: refresh,
                            icon: const Icon(Icons.refresh_rounded, size: 16),
                            label: Text(l10n.commonRetry),
                          ),
                        );
                      }
                      final item = items[i - 1] as Map;
                      return SizedBox(
                        width: w,
                        child: CanvasCanvasPreviewCard(
                          key: ValueKey(item['id']),
                          dense: dense,
                          item: item,
                          app: app,
                          onTap: () async {
                            await openCanvasSummary(context, item);
                            refresh();
                          },
                          onPin: () => _togglePin(item),
                          onRename: () => _rename(item),
                          onDelete: () => _delete(item),
                          onExport: (mode) => _export(item, mode),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Starts a canvas: a solid primary tile whose organic mark blooms under the
/// pointer and grows to take files dragged over the desk.
