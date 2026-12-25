import 'dart:async';
import 'dart:io';

import '../../core/platform_drop_target.dart';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../../core/android_bridge.dart';
import '../../core/api.dart';
import '../../core/models.dart';
import '../courseware/courseware_reader.dart';
import '../../core/reference_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../theme/glass.dart';
import '../../widgets/states.dart';
import '../../widgets/wavy_progress.dart';
import 'folder_previews.dart';
import 'material_entry.dart';
import 'material_folder_panel.dart';
import 'canvas_folder_watch.dart';

export 'material_folder_panel.dart' show MaterialFolderPanel;

/// The drawer and the library page browse the same daemon-owned directory.
class CanvasFolderBrowser extends StatefulWidget {
  const CanvasFolderBrowser({
    super.key,
    required this.api,
    required this.canvas,
    required this.libraryRoot,
    this.initialDirectory = '',
    this.moveToCourse,
    this.initialQuery = '',
    this.externalSearch = false,
    this.onPlace,
    this.onAddToCanvas,
    this.dragFile,
    this.legacy,
    this.active = true,
  });
  final String initialDirectory;
  final Future<void> Function(String)? moveToCourse;
  final String initialQuery;
  final bool externalSearch;
  final Api api;
  final String canvas;
  final String? libraryRoot;
  final ValueChanged<String>? onPlace;
  final Future<void> Function(List<String>)? onAddToCanvas;
  final Widget Function(String path, Widget tile)? dragFile;
  final Widget? legacy;
  final bool active;

  @override
  State<CanvasFolderBrowser> createState() => _CanvasFolderBrowserState();
}

class _CanvasFolderBrowserState extends State<CanvasFolderBrowser>
    with WidgetsBindingObserver {
  String _dir = '', _libraryDir = '', _query = '';
  final _selected = <String>{};
  final _search = TextEditingController();
  List<Map>? _items;
  Object? _error;
  bool _busy = false, _showLegacy = false, _truncated = false;
  bool _choosingCanvas = false, _dragging = false, _opening = false;
  int _request = 0;
  StreamSubscription? _events;
  late final _watch = CanvasFolderWatch(_schedule);
  Timer? _refresh, _typing;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _dir = widget.initialDirectory;
    _search.text = _query = widget.initialQuery;
    _listen();
  }

  void _listen() {
    _events = widget.api.sse('/api/events').listen((event) {
      if (event['type'] == 'canvas_folder_changed' ||
          event['type'] == 'lecture_changed' ||
          event['type'] == 'sync_done') {
        _schedule();
      }
    }, onError: (_) {});
    unawaited(_load());
  }

  @override
  void didUpdateWidget(CanvasFolderBrowser old) {
    super.didUpdateWidget(old);
    if (old.canvas != widget.canvas ||
        old.api != widget.api ||
        old.initialQuery != widget.initialQuery) {
      _request++;
      _watch.stop();
      _events?.cancel();
      _selected.clear();
      _tiles.clear();
      _dir = '';
      _search.text = _query = widget.initialQuery;
      _items = null;
      _error = null;
      _showLegacy = false;
      _listen();
    } else if (old.active && !widget.active) {
      _request++;
      _watch.stop();
    } else if (!old.active && widget.active ||
        old.libraryRoot != widget.libraryRoot) {
      unawaited(_load());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.active) _schedule();
  }

  void _schedule() {
    if (!mounted || !widget.active) return;
    _refresh?.cancel();
    _refresh = Timer(const Duration(milliseconds: 120), _load);
  }

  Future<void> _load() async {
    if (!mounted || !widget.active) return;
    final ticket = ++_request;
    try {
      final result = await widget.api.listCanvasFolder(
        widget.canvas,
        _dir,
        _query,
      );
      if (!mounted || ticket != _request) return;
      setState(() {
        _libraryDir = result['library_dir'] as String;
        final items = (result['items'] as List).cast<Map>();
        _items = items;
        if (_tiles.isNotEmpty) {
          final visible = {for (final entry in items) entry['path']};
          _tiles.removeWhere((path, _) => !visible.contains(path));
        }
        _truncated = result['truncated'] == true;
        _error = null;
      });
      unawaited(_watch.watch(widget.libraryRoot, _libraryDir, _dir));
    } catch (e) {
      if (mounted && ticket == _request) setState(() => _error = e);
    }
  }

  void _navigate(String dir) {
    _watch.stop();
    _request++;
    setState(() {
      _query = '';
      _search.clear();
      _items = null;
      _tiles.clear();
      _dir = dir;
      _error = null;
    });
    unawaited(_load());
  }

  Future<String?> _prompt(String label, String initial) async {
    var text = initial;
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: TextFormField(
          initialValue: initial,
          autofocus: true,
          onChanged: (v) => text = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, text.trim()),
            child: Text(l10n.commonSave),
          ),
        ],
      ),
    );
  }

  Future<void> _work(Future<void> Function() run) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await run();
    } catch (e) {
      if (mounted) _report(errorText(e));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        await _load();
      }
    }
  }

  Future<void> _addToCanvas(List<String> files) async {
    if (_choosingCanvas || widget.onAddToCanvas == null) return;
    _choosingCanvas = true;
    try {
      await widget.onAddToCanvas!(files);
    } finally {
      _choosingCanvas = false;
    }
  }

  void _report(String message) =>
      showToast(context, message, kind: ToastKind.error);

  Future<void> _mkdir() async {
    final canvas = widget.canvas, dir = _dir;
    final name = await _prompt(l10n.folderNew, '');
    if (name == null || name.isEmpty || !mounted || widget.canvas != canvas) {
      return;
    }
    await _work(() async {
      await widget.api.createCanvasFolder(canvas, _join(dir, name));
    });
  }

  Future<void> _move(String source) async {
    final canvas = widget.canvas;
    final target = await _prompt(l10n.folderMovePath, source);
    if (target == null ||
        target.isEmpty ||
        target == source ||
        !mounted ||
        widget.canvas != canvas) {
      return;
    }
    await _work(() async {
      await widget.api.moveCanvasFile(canvas, source, target);
    });
  }

  String _join(String dir, String leaf) => dir.isEmpty ? leaf : '$dir/$leaf';

  Future<void> _upload([List<XFile>? provided]) => _work(() async {
    final failures = <String>[];
    final dir = _dir, canvas = widget.canvas, api = widget.api;
    Future<void> add(
      String name,
      Stream<List<int>> Function() read,
      Future<int> Function() length,
    ) async {
      try {
        if (path.posix.basename(name) != name || name.contains('\\')) {
          throw FormatException(l10n.folderInvalidName);
        }
        final size = await length();
        await api.uploadCanvasFile(canvas, _join(dir, name), read(), size);
      } catch (e) {
        failures.add('$name · ${errorText(e, fallback: l10n.spaceImportFailed)}');
      }
    }

    if (provided == null && defaultTargetPlatform == TargetPlatform.android) {
      final picked = await AndroidBridge.pickCanvasMaterials(
        const [],
        multiple: true,
      );
      try {
        for (final item in picked) {
          await add(item.name, item.openRead, () async => item.length ?? -1);
        }
      } finally {
        if (picked.isNotEmpty) {
          await AndroidBridge.releaseCanvasMaterials(picked);
        }
      }
    } else {
      final files = provided ?? await openFiles();
      for (final f in files) {
        Uint8List? access;
        try {
          if (Platform.isMacOS &&
              f is DropItemFile &&
              f.extraAppleBookmark != null) {
            if (await DesktopDrop.instance.startAccessingSecurityScopedResource(
              bookmark: f.extraAppleBookmark!,
            )) {
              access = f.extraAppleBookmark;
            }
          }
          await add(f.name, f.openRead, f.length);
        } finally {
          if (access != null) {
            await DesktopDrop.instance.stopAccessingSecurityScopedResource(
              bookmark: access,
            );
          }
        }
      }
    }
    if (failures.isNotEmpty && mounted) _report(failures.join('\n'));
  });

  Future<void> _parsePDF(String relative) async {
    final api = widget.api, canvas = widget.canvas;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.folderParsePDF),
        content: Text(l10n.folderParseDescription),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.folderParsePDF),
          ),
        ],
      ),
    );
    if (proceed != true || !mounted || widget.canvas != canvas) return;
    Map? result;
    await _work(() async {
      result = await api.parseFolderPDF(canvas, relative);
    });
    if (!mounted || widget.canvas != canvas || result == null) return;
    final file = CoursewareFile({
      'name': path.posix.basename(relative),
      'path': relative,
      'parse': result,
    });
    await openCoursewareReader(
      context,
      file,
      lectureId: '',
      preparedBy: api,
      onRef: openRef,
    );
  }

  bool _owns(String canvas) => mounted && widget.canvas == canvas;

  /// Notes, text and images open in the app; the rest in the system's app.
  /// The opened page stays up while this awaits, so it holds no busy state.
  Future<void> _open(String relative, {List<String> images = const []}) async {
    if (_busy || _opening) return;
    final canvas = widget.canvas;
    _opening = true;
    try {
      await openFolderEntry(
        context,
        api: widget.api,
        canvas: canvas,
        relative: relative,
        libraryRoot: widget.libraryRoot,
        libraryDir: _libraryDir,
        images: images,
        currentOwner: () => _owns(canvas),
      );
    } catch (e) {
      if (mounted) _report(errorText(e));
    } finally {
      _opening = false;
    }
  }

  Future<void> _openOriginal(String relative) {
    final canvas = widget.canvas;
    return _work(
      () => openFolderOriginal(
        widget.api,
        canvas,
        relative,
        widget.libraryRoot,
        _libraryDir,
        currentOwner: () => _owns(canvas),
      ),
    );
  }

  void _up() => _navigate(
    path.posix.dirname(_dir) == '.' ? '' : path.posix.dirname(_dir),
  );

  void _toggle(String rel) => setState(
    () => _selected.contains(rel) ? _selected.remove(rel) : _selected.add(rel),
  );

  List<PopupMenuEntry<String>> _actions(String rel, bool isDir) {
    PopupMenuItem<String> item(String value, IconData icon, String label) =>
        PopupMenuItem(
          value: value,
          child: Row(
            children: [
              Icon(icon, size: 20),
              const SizedBox(width: Space.md),
              Flexible(child: Text(label)),
            ],
          ),
        );
    final kind = MaterialKind.of(rel, directory: isDir);
    return [
      if (!isDir && widget.onPlace != null)
        item('place', Icons.add_to_photos_rounded, l10n.studyShelfPlace),
      if (!isDir && widget.onAddToCanvas != null)
        item('canvas', Icons.add_to_photos_rounded, l10n.coursePlaceItems),
      if (!isDir && widget.moveToCourse != null)
        item('course', Icons.drive_file_move_rounded, l10n.shelfMove),
      if (kind == MaterialKind.pdf)
        item('parse', Icons.auto_awesome_rounded, l10n.folderParsePDF),
      if (!isDir && (kind.readable || kind == MaterialKind.image))
        item('system', Icons.open_in_new_rounded, l10n.folderOpenSystem),
      item('move', Icons.drive_file_rename_outline_rounded, l10n.folderMove),
    ];
  }

  void _act(String action, String rel) {
    switch (action) {
      case 'canvas':
        _addToCanvas([rel]);
      case 'course':
        _work(() => widget.moveToCourse!(rel));
      case 'move':
        _move(rel);
      case 'parse':
        _parsePDF(rel);
      case 'system':
        _openOriginal(rel);
      default:
        widget.onPlace?.call(rel);
    }
  }

  Future<void> _menuAt(String rel, bool isDir, Offset at) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: _actions(rel, isDir),
    );
    if (action != null && mounted) _act(action, rel);
  }

  void _menuAtTile(String rel) {
    final box = _tiles[rel]?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    _menuAt(rel, false, box.localToGlobal(box.size.center(Offset.zero)));
  }

  final _tiles = <String, GlobalKey>{};

  Widget _menu(String rel, bool isDir) => PopupMenuButton<String>(
    tooltip: l10n.commonMore,
    icon: const Icon(Icons.more_vert_rounded),
    onSelected: (action) => _act(action, rel),
    itemBuilder: (_) => _actions(rel, isDir),
  );

  String _imageUrl(String rel) => widget.api.fileUrl('$_libraryDir/$rel');

  Widget _thumbnail(String rel, double width) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Image.network(
      _imageUrl(rel),
      fit: BoxFit.cover,
      cacheWidth: (width * dpr).round(),
      errorBuilder: (_, _, _) =>
          const Center(child: MaterialBadge(kind: MaterialKind.image, size: 36)),
    );
  }

  Widget _header() {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final parts = _dir.isEmpty ? <String>[] : _dir.split('/');
    Widget crumb(String label, String? target, {IconData? icon}) {
      final current = target == null;
      final style = current
          ? theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)
          : theme.textTheme.labelLarge?.copyWith(color: cs.primary);
      return InkWell(
        borderRadius: BorderRadius.circular(Corners.full),
        onTap: current ? null : () => _navigate(target),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 18, color: current ? cs.onSurface : cs.primary),
                const SizedBox(width: Space.xs),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(label, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            ],
          ),
        ),
      );
    }

    final chevron = Icon(Icons.chevron_right_rounded, size: 18, color: cs.outline);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(Space.xs, Space.xs, Space.sm, Space.xs),
      child: Row(
        children: [
          AnimatedSwitcher(
            duration: Motion.durationOf(context, Motion.short4),
            child: _dir.isEmpty
                ? const SizedBox(width: Space.xs)
                : IconButton(
                    tooltip: l10n.folderUp,
                    onPressed: _up,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              reverse: true,
              child: Row(
                children: [
                  crumb(
                    l10n.folderAll,
                    parts.isEmpty ? null : '',
                    icon: Icons.home_rounded,
                  ),
                  for (var i = 0; i < parts.length; i++) ...[
                    chevron,
                    crumb(
                      materialDisplayName(parts[i]),
                      i == parts.length - 1 ? null : parts.take(i + 1).join('/'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: l10n.folderNew,
            onPressed: _busy ? null : _mkdir,
            icon: const Icon(Icons.create_new_folder_rounded),
          ),
          IconButton.filledTonal(
            tooltip: l10n.folderUpload,
            onPressed: _busy ? null : () => _upload(),
            icon: const Icon(Icons.upload_rounded),
          ),
        ],
      ),
    );
  }

  void _searchChanged(String value) {
    _request++;
    setState(() => _query = value.trim());
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 200), _load);
  }

  Widget _folderCard(Map item) {
    final theme = Theme.of(context);
    final rel = item['path'] as String;
    final kind = MaterialKind.of(rel, directory: true);
    return Material(
      key: ValueKey('material-entry-$rel'),
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.lg)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _navigate(rel),
        onSecondaryTapUp: (d) => _menuAt(rel, true, d.globalPosition),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: Space.md),
          child: Row(
            children: [
              MaterialBadge(kind: kind, size: 40),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      materialDisplayName(rel),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    Text(
                      // A folder already named for its role says what it is.
                      kind.label == materialDisplayName(rel) ? l10n.folderKindFolder : kind.label,
                      maxLines: 1,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              _menu(rel, true),
            ],
          ),
        ),
      ),
    );
  }

  Widget _imageTile(String rel, List<String> gallery) {
    final cs = Theme.of(context).colorScheme;
    final selected = _selected.contains(rel);
    final select = widget.onAddToCanvas == null ? null : () => _toggle(rel);
    final tile = Material(
      key: _tiles.putIfAbsent(rel, GlobalKey.new),
      color: cs.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.md)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: select != null && _selected.isNotEmpty
            ? select
            : () => _open(rel, images: gallery),
        // Touch has no secondary click: a long press opens the actions.
        onLongPress: select ?? () => _menuAtTile(rel),
        onSecondaryTapUp: (d) => _menuAt(rel, false, d.globalPosition),
        child: Stack(
          fit: StackFit.expand,
          children: [
            _thumbnail(rel, 160),
            PositionedDirectional(
              start: 0,
              end: 0,
              bottom: 0,
              child: DecoratedBox(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black54],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Space.sm, Space.md, Space.sm, Space.xs),
                  child: Text(
                    materialDisplayName(rel),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: Colors.white),
                  ),
                ),
              ),
            ),
            if (selected)
              ColoredBox(
                color: cs.primary.withValues(alpha: .35),
                child: Center(
                  child: MaterialBadge(kind: MaterialKind.image, size: 36, selected: true),
                ),
              ),
            if (widget.onPlace != null)
              PositionedDirectional(
                top: Space.xs,
                end: Space.xs,
                child: IconButton.filledTonal(
                  tooltip: l10n.studyShelfPlace,
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.onPlace!(rel),
                  icon: const Icon(Icons.add_to_photos_rounded, size: 18),
                ),
              ),
          ],
        ),
      ),
    );
    final keyed = KeyedSubtree(key: ValueKey('material-entry-$rel'), child: tile);
    return widget.dragFile?.call(rel, keyed) ?? keyed;
  }

  Widget _fileRow(Map item, {required bool searching, List<String> gallery = const []}) {
    final rel = item['path'] as String, isDir = item['directory'] == true;
    final kind = MaterialKind.of(rel, directory: isDir);
    final parent = path.posix.dirname(rel);
    final selectable = !isDir && widget.onAddToCanvas != null;
    final row = MaterialEntryRow(
      key: ValueKey('material-entry-$rel'),
      kind: kind,
      title: materialDisplayName(rel),
      meta: materialMeta(
        kind,
        item,
        place: searching && parent != '.'
            ? parent.split('/').map(materialDisplayName).join(' › ')
            : null,
      ),
      leading: kind == MaterialKind.image
          ? ClipRRect(
              borderRadius: BorderRadius.circular(Corners.sm),
              child: _thumbnail(rel, 44),
            )
          : null,
      selected: _selected.contains(rel),
      selectKey: ValueKey('material-select-$rel'),
      onSelect: selectable ? () => _toggle(rel) : null,
      onTap: isDir
          ? () => _navigate(rel)
          : selectable && _selected.isNotEmpty
          ? () => _toggle(rel)
          : () => _open(rel, images: gallery),
      trailing: [
        if (!isDir && widget.onPlace != null)
          IconButton.filledTonal(
            tooltip: l10n.studyShelfPlace,
            onPressed: () => widget.onPlace!(rel),
            icon: const Icon(Icons.add_to_photos_rounded),
          ),
        _menu(rel, isDir),
      ],
    );
    return isDir ? row : widget.dragFile?.call(rel, row) ?? row;
  }

  Widget _content(List<Map> items) {
    final searching = _query.isNotEmpty;
    if (items.isEmpty) {
      return searching
          ? EmptyState(icon: Icons.search_off_rounded, title: l10n.folderNoResults)
          : EmptyState(
              icon: Icons.folder_open_rounded,
              title: l10n.folderEmpty,
              body: l10n.folderEmptyBody,
              action: FilledButton.tonalIcon(
                onPressed: _busy ? null : () => _upload(),
                icon: const Icon(Icons.upload_rounded),
                label: Text(l10n.folderUpload),
              ),
            );
    }
    final folders = [for (final i in items) if (i['directory'] == true) i];
    final files = [for (final i in items) if (i['directory'] != true) i];
    final images = [
      for (final f in files)
        if (MaterialKind.of(f['path'] as String) == MaterialKind.image) f['path'] as String,
    ];
    // Slide captures and photos read better as a contact sheet.
    final gallery = !searching && images.length >= 4;
    final listed = [
      if (searching) ...folders,
      for (final f in files)
        if (!gallery || !images.contains(f['path'])) f,
    ];
    final sections = [!searching && folders.isNotEmpty, gallery, listed.isNotEmpty].where((s) => s).length;
    const pad = EdgeInsets.symmetric(horizontal: Space.md);
    return Scrollbar(
      child: CustomScrollView(
        slivers: [
          if (!searching && folders.isNotEmpty) ...[
            if (sections > 1) MaterialFolderSection(l10n.folderFolders, folders.length),
            SliverPadding(
              padding: pad.copyWith(top: sections > 1 ? 0 : Space.sm),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 280,
                  mainAxisExtent: 64,
                  mainAxisSpacing: Space.sm,
                  crossAxisSpacing: Space.sm,
                ),
                itemCount: folders.length,
                itemBuilder: (_, i) => _folderCard(folders[i]),
              ),
            ),
          ],
          if (gallery) ...[
            MaterialFolderSection(l10n.folderImages, images.length),
            SliverPadding(
              padding: pad,
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 160,
                  childAspectRatio: 4 / 3,
                  mainAxisSpacing: Space.sm,
                  crossAxisSpacing: Space.sm,
                ),
                itemCount: images.length,
                itemBuilder: (_, i) => _imageTile(images[i], images),
              ),
            ),
          ],
          if (listed.isNotEmpty) ...[
            if (sections > 1) MaterialFolderSection(l10n.folderFiles, listed.length),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xs),
              sliver: SliverList.builder(
                itemCount: listed.length,
                itemBuilder: (_, i) => _fileRow(listed[i], searching: searching, gallery: images),
              ),
            ),
          ],
          if (_truncated)
            SliverPadding(
              padding: const EdgeInsets.all(Space.lg),
              sliver: SliverToBoxAdapter(
                child: Text(
                  l10n.folderRefineSearch,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.only(
              bottom: (_selected.isEmpty ? Space.lg : Space.huge + Space.xl) +
                  MediaQuery.paddingOf(context).bottom,
            ),
          ),
        ],
      ),
    );
  }

  Widget _selectionBar() {
    final theme = Theme.of(context);
    return GlassSurface(
      depth: GlassDepth.float,
      radius: Corners.full,
      padding: const EdgeInsets.all(Space.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.commonClear,
            onPressed: () => setState(_selected.clear),
            icon: const Icon(Icons.close_rounded),
          ),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Space.md),
            child: Text(l10n.selectionCount(_selected.length), style: theme.textTheme.titleSmall),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : () => _addToCanvas(_selected.toList()),
            icon: const Icon(Icons.add_to_photos_rounded),
            label: Text(l10n.coursePlaceItems),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_showLegacy && widget.legacy != null) {
      return Column(
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: BackButton(
              onPressed: () => setState(() => _showLegacy = false),
            ),
          ),
          Expanded(child: widget.legacy!),
        ],
      );
    }
    final cs = Theme.of(context).colorScheme;
    final items = _items;
    return PopScope(
      // Back climbs out of a subfolder before it leaves the browser.
      canPop: _dir.isEmpty || !widget.active,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _up();
      },
      child: PlatformDropTarget(
        enable: widget.active && !_busy,
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (e) {
          setState(() => _dragging = false);
          unawaited(_upload(e.files.whereType<DropItemFile>().toList()));
        },
        child: Stack(
          children: [
            Column(
              children: [
                _header(),
                if (!widget.externalSearch)
                  MaterialFolderSearch(controller: _search, onChanged: _searchChanged),
                SizedBox(
                  height: 6,
                  child: _busy ? const WavyProgress(strokeWidth: 3, amplitude: 2) : null,
                ),
                if (widget.legacy != null)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _showLegacy = true),
                      icon: const Icon(Icons.history_edu_rounded),
                      label: Text(l10n.folderCourseSources),
                    ),
                  ),
                Expanded(
                  child: _error != null
                      ? ErrorState(error: _error!, onRetry: _load)
                      : items == null
                      ? const CenteredLoader()
                      : _content(items),
                ),
              ],
            ),
            PositionedDirectional(
              start: Space.md,
              end: Space.md,
              bottom: Space.md + MediaQuery.paddingOf(context).bottom,
              child: Center(
                child: AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.medium1),
                  transitionBuilder: (child, a) => SlideTransition(
                    position: Tween(begin: const Offset(0, .6), end: Offset.zero)
                        .animate(CurvedAnimation(parent: a, curve: Motion.emphasized)),
                    child: FadeTransition(opacity: a, child: child),
                  ),
                  child: _selected.isEmpty ? const SizedBox.shrink() : _selectionBar(),
                ),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _dragging ? 1 : 0,
                  duration: Motion.durationOf(context, Motion.short4),
                  child: Container(
                    margin: const EdgeInsets.all(Space.sm),
                    decoration: ShapeDecoration(
                      color: cs.primaryContainer.withValues(alpha: .72),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(Corners.xl),
                        side: BorderSide(color: cs.primary, width: 2),
                      ),
                    ),
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.file_download_rounded, size: 40, color: cs.onPrimaryContainer),
                          const SizedBox(height: Space.sm),
                          Text(
                            l10n.folderDropHint,
                            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              color: cs.onPrimaryContainer,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _request++;
    _refresh?.cancel();
    _typing?.cancel();
    _events?.cancel();
    _watch.stop();
    _search.dispose();
    super.dispose();
  }
}
