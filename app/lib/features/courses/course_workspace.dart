import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/api.dart';
import '../../core/space.dart' as domain;
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../library/canvas_folder_browser.dart';
import '../library/canvas_navigation.dart';
import '../library/notebooks.dart';
import '../library/markdown_material.dart';
import '../library/material_entry.dart';

class CourseDocuments extends StatefulWidget {
  const CourseDocuments({super.key, required this.courseId});
  final String courseId;
  @override
  State<CourseDocuments> createState() => _CourseDocumentsState();
}

class _CourseDocumentsState extends State<CourseDocuments> {
  late Future<List<Map>> documents;
  StreamSubscription? events;
  @override
  void initState() {
    super.initState();
    documents = load();
    events = context.read<AppState>().events.listen((e) {
      if (const {
        'canvas_changed',
        'notes_changed',
        'library_changed',
        'sync_done',
      }.contains(e['type'])) {
        refresh();
      }
    });
  }

  void refresh() {
    final result = load();
    setState(() {
      documents = result;
    });
  }

  // Explicit ownership can differ from the notebook's original pack links.
  Future<List<Map>> _canvases(AppState app) async {
    final api = app.api;
    if (app.connected) {
      try {
        final spaces = await api.spaces();
        final course = spaces
            .where((s) => s.courseId == widget.courseId)
            .firstOrNull;
        if (course != null) {
          final ids = {...course.canvases, ...course.linkedCanvases};
          if (ids.isEmpty) return [];
          final all = (await api.listCanvases() as List).cast<Map>();
          return all.where((row) => ids.contains(row['id'])).toList();
        }
      } on ApiError catch (error) {
        if (error.status != 404) rethrow;
      }
    }
    return (await api.listCanvases(packId: widget.courseId) as List)
        .cast<Map>();
  }

  Future<List<Map>> load() async {
    final api = context.read<AppState>().api;
    final q = {'course_id': widget.courseId};
    final lists = await Future.wait([
      api.get('/api/notes', q),
      _canvases(context.read<AppState>()),
    ]);
    return [
      for (final n in lists[1] as List? ?? []) {...n as Map, 'canvas': true},
      for (final n in lists[0] as List? ?? [])
        if ((n['lecture_id'] ?? '') == '') {...n as Map, 'canvas': false},
    ];
  }

  @override
  void dispose() {
    events?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              l10n.courseCanvases,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          TextButton.icon(
            icon: const Icon(Icons.add),
            label: Text(l10n.courseNewCanvas),
            onPressed: () => startCanvas(context, packIds: [widget.courseId]),
          ),
        ],
      ),
      FutureBuilder<List<Map>>(
        future: documents,
        builder: (_, snap) {
          if (snap.hasError) {
            return TextButton(
              onPressed: refresh,
              child: Text(l10n.commonRetry),
            );
          }
          return Column(
            children: [
              for (final canvas in [true, false]) ...[
                if (!canvas)
                  ListTile(
                    title: Text(l10n.documentMarkdown),
                    trailing: IconButton(
                      tooltip: l10n.documentCreate,
                      icon: const Icon(Icons.note_add_outlined),
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              MarkdownMaterialPage.create(widget.courseId),
                        ),
                      ),
                    ),
                  ),
                for (final n in (snap.data ?? <Map>[]).where(
                  (n) => n['canvas'] == canvas,
                ))
                  ListTile(
                    dense: true,
                    leading: MaterialBadge(
                      kind: n['canvas'] == true
                          ? MaterialKind.canvas
                          : MaterialKind.note,
                      size: 36,
                    ),
                    title: Text(n['title'] as String),
                    onTap: () => n['canvas'] == true
                        ? openCanvasSummary(context, n)
                        : Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) =>
                                  MarkdownMaterialPage.note(n['id']),
                            ),
                          ),
                  ),
              ],
            ],
          );
        },
      ),
      Padding(
        padding: const EdgeInsets.only(top: Space.sm),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(Corners.xl),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              final app = context.read<AppState>();
              Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (route) => Scaffold(
                    appBar: AppBar(title: Text(l10n.courseMaterialsFolder)),
                    body: CanvasFolderBrowser(
                      api: app.api,
                      canvas: app.courses
                          .singleWhere((c) => c.id == widget.courseId)
                          .spaceId,
                      libraryRoot: app.daemon.libraryRoot,
                      onAddToCanvas: (files) =>
                          addCourseItems(route, widget.courseId, files: files),
                    ),
                  ),
                ),
              );
            },
            child: Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: Row(
                children: [
                  const MaterialBadge(kind: MaterialKind.folder, size: 48),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.courseMaterialsFolder,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Text(
                          l10n.folderCourseHint,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(
                                  context,
                                ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

Future<void> addCourseItems(
  BuildContext context,
  String courseId, {
  List<String> files = const [],
  List<String> lectures = const [],
}) async {
  if (lectures.isEmpty && files.isEmpty) return;
  final api = context.read<AppState>().api;
  try {
    final canvases = (await api.listCanvases() as List).cast<Map>();
    if (!context.mounted) return;
    final selected = await showDialog<Map>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l10n.coursePlaceItems),
        children: [
          ListTile(
            leading: const Icon(Icons.add),
            title: Text(l10n.coursePlaceInNew),
            onTap: () => Navigator.pop(dialog, <String, dynamic>{}),
          ),
          for (final c in canvases)
            if (c['kind'] == 'notebook' ||
                (c['pack_ids'] as List? ?? []).contains(courseId))
              ListTile(
                leading: const Icon(Icons.gesture),
                title: Text(c['title'] as String),
                onTap: () => Navigator.pop(dialog, c),
              ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return;
    final created = selected.isEmpty;
    final target = created
        ? await api.createCanvas(packIds: [courseId]) as Map
        : selected;
    final id = target['id'] as String;
    late final Map placed;
    try {
      placed = await api.placeCourseItems(id, courseId, lectures, files);
    } catch (e) {
      if (created) {
        try {
          await api.deleteCanvas(id, onlyEmpty: true);
        } catch (_) {
          // Another client may have populated the canvas. Report the placement error.
        }
      }
      rethrow;
    }
    if (context.mounted) {
      await openCanvasSummary(
        context,
        target,
        initialCardId: (placed['card_ids'] as List).first as String,
      );
    }
  } catch (e) {
    if (context.mounted) showToast(context, errorText(e), kind: ToastKind.error);
  }
}
