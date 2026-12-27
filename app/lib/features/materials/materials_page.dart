import 'dart:async';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/open_path.dart';
import '../../core/space.dart' as domain;
import '../../core/ui_slots.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../courses/course_collection.dart';
import '../courses/course_page.dart';
import '../courses/local_course_dialog.dart';
import '../library/canvas_folder_browser.dart';
import '../library/canvas_navigation.dart';
import '../library/folder_previews.dart';
import '../library/material_entry.dart';
import 'import_materials.dart';
import 'unified_search.dart';

part 'materials_shelf.dart';

class MaterialsPage extends StatefulWidget {
  const MaterialsPage({super.key, this.pickFiles});
  final Future<List<XFile>> Function()? pickFiles;
  @override
  State<MaterialsPage> createState() => _MaterialsPageState();
}

class _MaterialsPageState extends State<MaterialsPage> {
  String personal = "";
  String query = '';
  Api? session;
  bool get connected => session != null;
  String? loadError;
  Set<String>? activeCourses;
  List<Map> files = const [], notebooks = const [];
  String directory = '';
  late final StreamSubscription events;
  int version = 0;
  bool moving = false;

  @override
  void initState() {
    super.initState();
    events = context.read<AppState>().events.listen((event) {
      if (const {
        'sync_done',
        'courses_changed',
        'canvas_folder_changed',
        'canvas_changed',
        'library_changed',
      }.contains(event['type'])) {
        _refresh();
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = Provider.of<AppState>(context);
    final next = app.connected ? app.api : null;
    if (identical(session, next)) return;
    session = next;
    if (connected) {
      _refresh();
    } else {
      version++;
      activeCourses = null;
      files = notebooks = const [];
      loadError = l10n.spaceUnavailable;
    }
  }

  @override
  void dispose() {
    events.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final app = context.read<AppState>();
    final request = ++version;
    if (!app.connected) return;
    final api = app.api;
    try {
      List<domain.Space> catalog;
      try {
        catalog = await api.spaces();
      } on ApiError catch (error) {
        if (error.status != 404) rethrow;
        if (!mounted || request != version) return;
        setState(() {
          activeCourses = null;
          files = notebooks = const [];
          loadError = null;
        });
        return;
      }
      final active = catalog.where((s) => s.state == 'active');
      final owner = active.singleWhere((s)=>s.personal);
      if(!mounted || request!=version) return;
      personal=owner.id;
      final folder = await api.listCanvasFolder(personal);
      final ids = owner.canvases.toSet();
      final rows = ids.isEmpty
          ? const <Map>[]
          : (await api.listCanvases() as List).cast<Map>();
      if (!mounted || request != version) return;
      final originals = List<Map>.from(folder['items']);
      final loose = rows.where((row) => ids.contains(row['id'])).toList();
      setState(() {
        activeCourses = active
            .map((s) => s.courseId)
            .whereType<String>()
            .toSet();
        files = originals;
        directory = folder['library_dir'] as String? ?? '';
        notebooks = loose;
        loadError = null;
      });
    } catch (error) {
      if (!mounted || request != version) return;
      setState(
        () => loadError = error is ApiError && error.status == 422
            ? l10n.spaceDamaged
            : l10n.spaceUnavailable,
      );
    }
  }

  List<Course> _courses(AppState app, UiPrefs prefs) => sortCourses(
    app.courses.where(
      (c) =>
          (activeCourses?.contains(c.id) ?? true) &&
          (!c.hidden || prefs.courseShowHidden),
    ),
    prefs,
  );

  Future<String?> _destination({required bool importing}) async {
    final app = context.read<AppState>();
    final courses = _courses(app, context.read<UiPrefs>());
    if (courses.isEmpty) {
      if (importing) return personal;
      final id = await openLocalCourseDialog(context, app.api);
      if (id == null) return null;
      await app.loadCourses();
      return app.api.spaceIdFor(id);
    }
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.md),
              child: Text(
                importing ? l10n.shelfImportDestination : l10n.shelfMove,
                style: Theme.of(sheet).textTheme.titleLarge,
              ),
            ),
            if (importing)
              ListTile(
                minTileHeight: 52,
                leading: const Icon(Icons.inbox_outlined),
                title: Text(l10n.shelfUnfiledDefault),
                onTap: () => Navigator.pop(sheet, personal),
              ),
            for (final course in courses)
              ListTile(
                minTileHeight: 52,
                leading: const Icon(Icons.school_outlined),
                title: Text(course.title),
                subtitle: course.term.isEmpty ? null : Text(course.term),
                onTap: () => Navigator.pop(sheet, course.spaceId),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _import() async {
    final target = await _destination(importing: true);
    if (!mounted || target == null || !connected) return;
    if (await importMaterials(context, owner: target, pick: widget.pickFiles) &&
        mounted) {
      await _refresh();
    }
  }

  Future<void> _move({String? path, String? canvas}) async {
    if (moving || !connected) return;
    final app = context.read<AppState>();
    try {
      final target = await _destination(importing: false);
      if (target == null || !mounted || !connected || moving) return;
      moving = true;
      final course = await app.api.changeSpace(
        target,
        canvas == null ? 'moveMaterial' : 'moveCanvas',
        path: path,
        canvasId: canvas,
      );
      if (!mounted) return;
      showToast(
        context,
        l10n.shelfMoved(course.title),
        kind: ToastKind.success,
      );
      await _refresh();
    } catch (error) {
      if (mounted) {
        showToast(
          context,
          error is ApiError && error.status == 409
              ? l10n.shelfMoveConflict
              : l10n.shelfMoveFailed,
          kind: ToastKind.error,
        );
      }
    } finally {
      moving = false;
    }
  }

  void _openCourse(Course course) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => CoursePage(courseId: course.id)),
    );
  }

  Future<void> _openFolder([String initial = '']) async {
    final app = context.read<AppState>();
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(l10n.shelfUnfiled)),
          body: CanvasFolderBrowser(
            api: app.api,
            canvas: personal,
            libraryRoot: app.daemon.libraryRoot,
            initialDirectory: initial,
            moveToCourse: (path) => _move(path: path),
          ),
        ),
      ),
    );
    if (mounted) await _refresh();
  }

  Future<void> _openFile(String path) async {
    final app = context.read<AppState>();
    try {
      await openFolderEntry(
        context,
        api: app.api,
        canvas: personal,
        relative: path,
        libraryRoot: app.daemon.libraryRoot,
        libraryDir: directory,
        images: [
          for (final f in files)
            if (MaterialKind.of(f['path']) == MaterialKind.image) f['path'],
        ],
        currentOwner: () => mounted && connected,
      );
    } catch (_) {
      if (mounted) {
        showToast(
          context,
          l10n.studyOriginalUnavailable,
          kind: ToastKind.warning,
        );
      }
    }
  }

  Widget _search(AppState app, List<Course> courses) {
    final q = query.toLowerCase();
    final matches = courses
        .where(
          (c) => [
            c.title,
            c.rawTitle,
            c.teacher,
            ...c.teachers,
          ].any((v) => v.toLowerCase().contains(q)),
        )
        .toList();
    return Column(
      children: [
        if (matches.isNotEmpty)
          SizedBox(
            height: 80 + Space.sm * 2,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
              itemCount: matches.length,
              separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
              itemBuilder: (_, i) => SizedBox(
                width: 280,
                child: CourseRow(
                  course: matches[i],
                  onTap: () => _openCourse(matches[i]),
                ),
              ),
            ),
          ),
        Expanded(
          child: UnifiedResults(
            api: app.api,
            query: query,
            hasCourseMatches: matches.isNotEmpty,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final prefs = context.watch<UiPrefs>();
    final courses = _courses(app, prefs);
    final count = files.length + notebooks.length;
    final showCourses = app.courses.any(
      (c) => activeCourses?.contains(c.id) ?? true,
    );
    final empty = !showCourses && count == 0;
    final theme = Theme.of(context);
    final pad = context.isCompact ? Space.md : Space.lg;
    final actions = _ShelfActions(
      onImport: connected ? _import : null,
      onCreate: connected
          ? () => startLocalCourse(context, onCreated: (_) => _refresh())
          : null,
      centered: empty,
    );
    final error =
        loadError ?? (app.coursesError == null ? null : l10n.spaceUnavailable);
    return Theme(
      data: theme.copyWith(
        visualDensity: VisualDensity.standard,
        materialTapTargetSize: MaterialTapTargetSize.padded,
      ),
      child: Column(
        children: [
          ContentWidth(
            max: 1280,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                pad,
                Space.md,
                context.isCompact ? pad : 104,
                Space.md,
              ),
              child: SearchBar(
                constraints: const BoxConstraints(minHeight: 52),
                leading: const Icon(Icons.search),
                hintText: l10n.catalogSearchHint,
                onChanged: (value) => setState(() => query = value.trim()),
              ),
            ),
          ),
          Expanded(
            child: error != null
                ? ErrorState(
                    error: UserFacingError(error),
                    onRetry: () {
                      if (app.coursesError != null) app.loadCourses();
                      _refresh();
                    },
                  )
                : query.isNotEmpty
                ? _search(app, courses)
                : ListView(
                    padding: EdgeInsets.only(
                      bottom: Space.huge + MediaQuery.paddingOf(context).bottom,
                    ),
                    children: [
                      ContentWidth(
                        max: 1280,
                        child: Container(
                          width: double.infinity,
                          padding: EdgeInsets.symmetric(horizontal: pad),
                          child: _ShelfHeader(
                            summary: empty
                                ? l10n.shelfStart
                                : [
                                    if (showCourses)
                                      l10n.coursesCount(courses.length),
                                    if (count > 0)
                                      l10n.shelfUnfiledCount(count),
                                  ].join(' · '),
                            actions: empty ? null : actions,
                          ),
                        ),
                      ),
                      const UiSlotOutlet(target: 'pack.sources'),
                      if (empty) _EmptyShelf(actions: actions),
                      if (showCourses)
                        ContentWidth(
                          max: 1280,
                          child: CourseCollection(
                            embedded: true,
                            onOpen: _openCourse,
                            visibleIds: activeCourses,
                          ),
                        ),
                      if (count > 0) ...[
                        ContentWidth(
                          max: 1280,
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(pad, Space.lg, pad, Space.sm),
                            child: _UnfiledHeader(onOpen: () => _openFolder()),
                          ),
                        ),
                        ContentWidth(
                          max: 1280,
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: pad),
                            child: _UnfiledList(
                              children: [
                                for (final item in files)
                                  _UnfiledItem(
                                    path: item['path'],
                                    kind: MaterialKind.of(
                                      item['path'],
                                      directory: item['directory'] == true,
                                    ),
                                    meta: materialMeta(
                                      MaterialKind.of(
                                        item['path'],
                                        directory: item['directory'] == true,
                                      ),
                                      item,
                                    ),
                                    onOpen: () => item['directory'] == true
                                        ? _openFolder(item['path'])
                                        : _openFile(item['path']),
                                    onMove: item['directory'] == true
                                        ? null
                                        : () => _move(path: item['path']),
                                  ),
                                for (final item in notebooks)
                                  _UnfiledItem(
                                    title:
                                        item['title'] as String? ??
                                        l10n.canvasUntitled,
                                    kind: MaterialKind.canvas,
                                    meta: l10n.fileKindCanvas,
                                    onOpen: () => openCanvasSummary(context, item),
                                    onMove: () => _move(canvas: item['id']),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

class _LibraryIndex extends StatefulWidget {
  const _LibraryIndex({required this.api});
  final Api api;

  @override
  State<_LibraryIndex> createState() => _LibraryIndexState();
}

class _LibraryIndexState extends State<_LibraryIndex> {
  late Future<dynamic> library = widget.api.get('/api/library');
  bool rebuilding = false;
  String? result;

  Future<void> rebuild() async {
    if (rebuilding) return;
    setState(() {
      rebuilding = true;
      result = null;
    });
    try {
      final response = await widget.api.post('/api/library/reindex');
      if (!mounted) return;
      setState(() {
        result = l10n.libraryReindexed(response['indexed']);
        library = widget.api.get('/api/library');
      });
    } catch (error) {
      if (mounted) setState(() => result = l10n.shelfReindexFailed);
    } finally {
      if (mounted) setState(() => rebuilding = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.screenLibrary),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FutureBuilder<dynamic>(
            future: library,
            builder: (_, snapshot) {
              if (snapshot.hasError) {
                return Column(
                  children: [
                    Text(l10n.shelfIndexFailed),
                    TextButton(
                      onPressed: () => setState(
                        () => library = widget.api.get('/api/library'),
                      ),
                      child: Text(l10n.commonRetry),
                    ),
                  ],
                );
              }
              if (!snapshot.hasData) return const LinearProgressIndicator();
              final data = snapshot.data as Map;
              final stats = data['stats'] as Map? ?? {};
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "${stats['local_lectures'] ?? 0} ${l10n.libraryStatLocal} · ${fmtBytes(stats['bytes'] as num? ?? 0)}",
                  ),
                  if (canOpenFolders && data['root'] is String)
                    TextButton.icon(
                      onPressed: () => openPath(data['root']),
                      icon: const Icon(Icons.folder_open_outlined),
                      label: Text(l10n.commonOpenFolder),
                    ),
                ],
              );
            },
          ),
          if (result != null) Text(result!),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: rebuilding ? null : rebuild,
        child: Text(l10n.libraryReindex),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.commonClose),
      ),
    ],
  );
}
