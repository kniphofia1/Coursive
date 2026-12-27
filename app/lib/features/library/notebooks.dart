import '../../core/api.dart' show errorText;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../widgets/states.dart';
import '../study_canvas/study_canvas.dart';
import '../study_canvas/study_canvas_surface.dart';
import 'markdown_material.dart';

// Independent documents share the editor and identity across both entry points.
// Design: docs/decisions/0038-independent-canvas-documents.md.
Future<void> createDocument(BuildContext context, String courseId) async {
  final canvas = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.edit_note),
            title: Text(l10n.documentMarkdown),
            onTap: () => Navigator.pop(sheet, false),
          ),
          ListTile(
            leading: const Icon(Icons.gesture),
            title: Text(l10n.documentCanvas),
            onTap: () => Navigator.pop(sheet, true),
          ),
        ],
      ),
    ),
  );
  if (canvas == null || !context.mounted) return;
  if (!canvas) {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => MarkdownMaterialPage.create(courseId)),
    );
    return;
  }
  await createBlankCanvas(context, courseId);
}

Future<void> createBlankCanvas(BuildContext context, String courseId) async {
  String title = '';
  final name = await showDialog<String>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (_, update) => AlertDialog(
        title: Text(l10n.documentCanvasTitle),
        content: TextField(
          autofocus: true,
          maxLength: 100,
          onChanged: (v) => update(() => title = v.trim()),
          onSubmitted: (_) {
            if (title.isNotEmpty) Navigator.pop(dialog, title);
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: title.isEmpty
                ? null
                : () => Navigator.pop(dialog, title),
            child: Text(l10n.documentCreate),
          ),
        ],
      ),
    ),
  );
  if (name == null || !context.mounted) return;
  try {
    final created=await context.read<AppState>().api.createCanvas(title:name,packIds:[courseId]);
    if (context.mounted) {
      await openNotebook(context, created['id'] as String, name);
    }
  } catch (e) {
    if (context.mounted) showToast(context, errorText(e), kind: ToastKind.error);
  }
}

/// Creates a notebook and opens it. Without a title the notebook is
/// untitled and removed again if it is left empty.
Future<void> startCanvas(
  BuildContext context, {
  String? title,
  List<String> packIds = const [],
  List<XFile> files = const [],
}) async {
  try {
    final created = await context.read<AppState>().api.createCanvas(
      title: title,
      packIds: packIds,
    ) as Map;
    if (!context.mounted) return;
    await openNotebook(
      context,
      created['id'] as String,
      created['title'] as String,
      files: files,
      discardIfEmpty: title == null && files.isEmpty,
    );
  } catch (e) {
    if (context.mounted) showToast(context, errorText(e), kind: ToastKind.error);
  }
}

Future<void> openNotebook(
  BuildContext context,
  String id,
  String title, {
  String? initialCardId,
  List<XFile> files = const [],
  bool discardIfEmpty = false,
  RouteSettings? routeSettings,
}) async {
  final api = context.read<AppState>().api;
  final raw = id;
  final settled = await Navigator.of(context, rootNavigator: true).push<bool>(
    MaterialPageRoute(
      settings: routeSettings,
      builder: (_) => _NotebookPage(
        id: raw,
        title: title,
        initialCardId: initialCardId,
        files: files,
      ),
    ),
  );
  // The daemon keeps the notebook unless it is still untitled and blank; a
  // local recovery draft also keeps it.
  if (discardIfEmpty && settled == true) {
    try {
      await api.deleteCanvas(raw, onlyEmpty: true);
    } catch (_) {
      // Keeping a blank notebook is safe if the daemon cannot prove it is empty.
    }
  }
}

class _NotebookPage extends StatefulWidget {
  const _NotebookPage({
    required this.id,
    required this.title,
    this.initialCardId,
    this.files = const [],
  });
  final String? initialCardId;
  final String id, title;
  final List<XFile> files;
  @override
  State<_NotebookPage> createState() => _NotebookPageState();
}

class _NotebookPageState extends State<_NotebookPage> {
  final canvas = GlobalKey<StudyCanvasState>();
  bool leaving = false;
  Future<void> close() async {
    if (leaving) return;
    leaving = true;
    if (await canvas.currentState?.flush(allowLocalRecovery: true) == false) {
      leaving = false;
      return;
    }
    if (mounted) {
      Navigator.pop(context, canvas.currentState?.settled ?? false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !leaving && !(canvas.currentState?.returnFromSource() ?? false)) close();
    },
    child: Scaffold(
      body: StudyCanvasSurface(
        prefs: context.watch<UiPrefs>(),
        child: StudyCanvas.notebook(
          pdfLibraryRoot: context.read<AppState>().daemon.libraryRoot,
          key: canvas,
          api: context.read<AppState>().api,
          id: widget.id,
          name: widget.title,
          initialCardId: widget.initialCardId,
          initialFiles: widget.files,
          onNewCanvas: () async {
            if (await canvas.currentState?.flush() != true || !context.mounted) return;
            await createBlankCanvas(context, '');
          },
          onBack: close,
        ),
      ),
    ),
  );
}
