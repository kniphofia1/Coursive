import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/open_path.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/loading.dart';
import '../../widgets/states.dart';
import 'markdown_focus_reader.dart';
import 'markdown_material.dart';
import 'material_entry.dart';

/// Opens a folder file where the app can show it — library notes in the
/// note page, other text in a reader, images in a gallery of their folder —
/// and anything else in the system's app. Each page returns to the folder.
Future<void> openFolderEntry(
  BuildContext context, {
  required Api api,
  required String canvas,
  required String relative,
  required String? libraryRoot,
  required String libraryDir,
  List<String> images = const [],
  required bool Function() currentOwner,
}) async {
  final kind = MaterialKind.of(relative);
  final navigator = Navigator.of(context);
  Future<void> system(String rel) => openFolderOriginal(
    api,
    canvas,
    rel,
    libraryRoot,
    libraryDir,
    currentOwner: currentOwner,
  );
  if (libraryDir.isEmpty) return system(relative);
  final full = '$libraryDir/$relative';
  if (kind == MaterialKind.image) {
    final gallery = images.contains(relative) ? images : [relative];
    await navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => FolderImageViewer(
          api: api,
          libraryDir: libraryDir,
          files: gallery,
          initial: gallery.indexOf(relative),
          openOriginal: system,
        ),
      ),
    );
    return;
  }
  if (!kind.readable) return system(relative);
  if (kind == MaterialKind.note) {
    final notes = await api.get('/api/notes') as List? ?? const [];
    final id = notes.cast<Map>().where((n) => n['path'] == full).firstOrNull?['id'];
    if (id != null) {
      await navigator.push(
        MaterialPageRoute<void>(builder: (_) => MarkdownMaterialPage.note('$id')),
      );
      return;
    }
  }
  Uint8List? bytes;
  try {
    bytes = await api.studyImageBytes(full);
  } on FormatException {
    // Beyond the app's read limit.
  }
  if (bytes == null || bytes.length > _readableLimit) return system(relative);
  final body = utf8.decode(bytes, allowMalformed: true);
  if (!currentOwner()) return;
  final title = materialDisplayName(relative);
  await navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => kind == MaterialKind.note
          ? MarkdownFocusReader(document: Note({'id': '', 'title': title, 'body': body}))
          : FolderTextPage(
              title: title,
              body: body,
              openOriginal: () => system(relative),
            ),
    ),
  );
}

/// Larger text opens faster in a dedicated editor than in a selectable view.
const _readableLimit = 2 * 1024 * 1024;

Future<void> _openOriginal(BuildContext context, Future<void> Function() open) async {
  try {
    await open();
  } catch (_) {
    if (context.mounted) {
      showToast(context, l10n.studyOriginalUnavailable, kind: ToastKind.warning);
    }
  }
}

/// Plain text, subtitles and code, selectable and in a fixed-width face.
class FolderTextPage extends StatelessWidget {
  const FolderTextPage({
    super.key,
    required this.title,
    required this.body,
    required this.openOriginal,
  });
  final String title, body;
  final Future<void> Function() openOriginal;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: l10n.folderOpenSystem,
            onPressed: () => _openOriginal(context, openOriginal),
            icon: const Icon(Icons.open_in_new_rounded),
          ),
          const SizedBox(width: Space.sm),
        ],
      ),
      body: Scrollbar(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.huge),
          child: ContentWidth(
            max: 960,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.all(Space.lg),
              decoration: ShapeDecoration(
                color: theme.colorScheme.surfaceContainerLow,
                shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.xl)),
              ),
              child: SelectableText(
                body,
                style: theme.textTheme.bodyMedium?.copyWith(fontFamily: 'monospace', height: 1.6),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The images of one folder — usually a lecture's slide captures — paged
/// side by side, each zoomable.
class FolderImageViewer extends StatefulWidget {
  const FolderImageViewer({
    super.key,
    required this.api,
    required this.libraryDir,
    required this.files,
    required this.initial,
    required this.openOriginal,
  });
  final Api api;
  final String libraryDir;
  final List<String> files;
  final int initial;
  final Future<void> Function(String) openOriginal;

  @override
  State<FolderImageViewer> createState() => _FolderImageViewerState();
}

class _FolderImageViewerState extends State<FolderImageViewer> {
  late final _pages = PageController(initialPage: widget.initial);
  late int _index = widget.initial;

  void _step(int delta) {
    final to = (_index + delta).clamp(0, widget.files.length - 1);
    if (to == _index) return;
    _pages.animateToPage(
      to,
      duration: Motion.durationOf(context, Motion.medium2),
      curve: Motion.emphasized,
    );
  }

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final rel = widget.files[_index];
    final many = widget.files.length > 1;
    Widget arrow(int delta, IconData icon, String tip) => AnimatedOpacity(
      opacity: (delta < 0 ? _index > 0 : _index < widget.files.length - 1) ? 1 : 0,
      duration: Motion.durationOf(context, Motion.short4),
      child: IconButton.filledTonal(
        tooltip: tip,
        onPressed: () => _step(delta),
        icon: Icon(icon),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _step(-1),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _step(1),
      },
      child: Focus(
        autofocus: true,
        child: Theme(
          data: theme.copyWith(
            colorScheme: ColorScheme.fromSeed(
              seedColor: theme.colorScheme.primary,
              brightness: Brightness.dark,
            ),
          ),
          child: Scaffold(
            backgroundColor: Colors.black,
            extendBodyBehindAppBar: true,
            appBar: AppBar(
              backgroundColor: Colors.black.withValues(alpha: .4),
              foregroundColor: Colors.white,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(materialDisplayName(rel), maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (many)
                    Text(
                      '${_index + 1} / ${widget.files.length}',
                      style: theme.textTheme.labelMedium?.copyWith(color: Colors.white70),
                    ),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: l10n.folderOpenSystem,
                  onPressed: () => _openOriginal(context, () => widget.openOriginal(rel)),
                  icon: const Icon(Icons.open_in_new_rounded),
                ),
                const SizedBox(width: Space.sm),
              ],
            ),
            body: Stack(
              children: [
                PageView.builder(
                  controller: _pages,
                  itemCount: widget.files.length,
                  onPageChanged: (i) => setState(() => _index = i),
                  itemBuilder: (_, i) => InteractiveViewer(
                    maxScale: 6,
                    child: Center(
                      child: Image.network(
                        widget.api.fileUrl('${widget.libraryDir}/${widget.files[i]}'),
                        fit: BoxFit.contain,
                        loadingBuilder: (_, child, progress) =>
                            progress == null ? child : const ExpressiveLoader(),
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.broken_image_rounded,
                          size: 48,
                          color: Colors.white54,
                        ),
                      ),
                    ),
                  ),
                ),
                if (many) ...[
                  PositionedDirectional(
                    start: Space.lg,
                    top: 0,
                    bottom: 0,
                    child: Center(child: arrow(-1, Icons.chevron_left_rounded, l10n.folderPrevious)),
                  ),
                  PositionedDirectional(
                    end: Space.lg,
                    top: 0,
                    bottom: 0,
                    child: Center(child: arrow(1, Icons.chevron_right_rounded, l10n.folderNext)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> openFolderOriginal(
  Api api,
  String id,
  String relative,
  String? root,
  String libraryDir, {
  required bool Function() currentOwner,
}) async {
  if (root == null || libraryDir.isEmpty) {
    throw UserFacingError(l10n.studyEvidenceMissing);
  }
  // Recheck the owning folder and canonical local path before handing a file to the OS.

  final current = await api.listCanvasFolder(
    id,
    path.posix.dirname(relative) == '.' ? '' : path.posix.dirname(relative),
  );
  if (!currentOwner() ||
      current['library_dir'] != libraryDir ||
      !(current['items'] as List).any(
        (it) => it['path'] == relative && it['directory'] == false,
      )) {
    throw UserFacingError(l10n.studyEvidenceMissing);
  }
  final base = await Directory(root).resolveSymbolicLinks();
  final local = path.normalize(
    path.joinAll([
      base,
      ...path.posix.split(libraryDir),
      ...path.posix.split(relative),
    ]),
  );
  if (!path.isWithin(base, local) ||
      !path.equals(await File(local).resolveSymbolicLinks(), local)) {
    throw UserFacingError(l10n.studyEvidenceMissing);
  }
  if (!currentOwner() || !(await openStudyOriginal(local))) {
    throw UserFacingError(l10n.studyEvidenceMissing);
  }
}
