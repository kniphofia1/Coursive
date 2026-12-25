import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/open_path.dart';
import '../../theme/tokens.dart';
import '../../widgets/selection.dart';
import '../../widgets/states.dart';
import '../player/player_page.dart';
import '../../l10n/l10n.dart';
import 'download_job.dart';
import 'file_actions.dart';

class _LocalItem {
  _LocalItem(Map m)
    : lectureId = '${m['lecture_id']}',
      courseId = '${m['course_id']}',
      courseTitle = '${m['course_title'] ?? ''}',
      lecture = '${m['lecture'] ?? ''}',
      date = '${m['date'] ?? ''}',
      kind = '${m['kind']}',
      bytes = (m['bytes'] as num?)?.toInt() ?? 0,
      files = (m['files'] as num?)?.toInt() ?? 0;
  final String lectureId, courseId, courseTitle, lecture, date, kind;
  final int bytes, files;
}

const _kindOrder = ['video', 'slides', 'courseware', 'transcript'];

/// Everything on disk, grouped by course then lecture, with per-kind delete.
class DownloadLocalView extends StatefulWidget {
  const DownloadLocalView({super.key, required this.header, required this.pad});
  final Widget header;
  final double pad;
  @override
  State<DownloadLocalView> createState() => _LocalViewState();
}

class _LocalViewState extends State<DownloadLocalView> {
  List<_LocalItem>? _items;
  Object? _error;
  String _filter = '';
  StreamSubscription? _sub;

  /// Picked lectures; the bar deletes their files of the filtered kind.
  final _pick = SelectionController();

  /// Courses folded or unfolded against their default: with more than two
  /// courses on disk each starts folded, so the list reads as an overview.
  final _toggled = <String>{};

  @override
  void initState() {
    super.initState();
    _pick.addListener(() => setState(() {}));
    _load();
    _sub = context.read<AppState>().events.listen((e) {
      if (e['type'] == 'lecture_changed') _load();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    _pick.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = jsonList(await context.read<AppState>().api.get('/api/local'));
      if (!mounted) return;
      setState(() => _items = r.map((e) => _LocalItem(e as Map)).toList());
      _pick.retain(_items!.map((i) => i.lectureId));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _delete(String lectureId, List<String> kinds, String what) =>
      confirmDeleteFiles(
        context,
        what: what,
        run: () async {
          final app = context.read<AppState>();
          var freed = 0;
          for (final k in kinds) {
            freed += await app.removeAsset(lectureId, k);
          }
          await _load();
          return freed;
        },
      );

  /// Deletes the shown files of the picked lectures.
  Future<void> _deletePicked(List<_LocalItem> shown) async {
    final picked = shown.where((i) => _pick.contains(i.lectureId)).toList();
    if (picked.isEmpty) return;
    final lectures = {for (final i in picked) i.lectureId};
    await confirmDeleteFiles(
      context,
      what: l10n.downloadsPickedFiles(
        lectures.length,
        fmtBytes(picked.fold(0, (s, i) => s + i.bytes)),
      ),
      run: () async {
        final app = context.read<AppState>();
        var freed = 0;
        for (final i in picked) {
          freed += await app.removeAsset(i.lectureId, i.kind);
        }
        _pick.end();
        await _load();
        return freed;
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final pad = widget.pad;
    final items = _items;
    if (items == null) {
      return CustomScrollView(
        slivers: [
          widget.header,
          SliverFillRemaining(
            hasScrollBody: false,
            child: _error != null
                ? ErrorState(error: _error!, onRetry: _load)
                : const CenteredLoader(),
          ),
        ],
      );
    }
    final total = items.fold<int>(0, (s, i) => s + i.bytes);
    final byKind = {
      for (final k in _kindOrder)
        k: items.where((i) => i.kind == k).fold<int>(0, (s, i) => s + i.bytes),
    };
    final shown = _filter.isEmpty
        ? items
        : items.where((i) => i.kind == _filter).toList();
    // course -> lecture -> items
    final courses = <String, Map<String, List<_LocalItem>>>{};
    for (final i in shown) {
      courses
          .putIfAbsent(i.courseId, () => {})
          .putIfAbsent(i.lectureId, () => [])
          .add(i);
    }
    final kindColor = {
      'video': cs.primary,
      'slides': cs.tertiary,
      'courseware': cs.secondary,
      'transcript': cs.outline,
    };

    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        slivers: [
          widget.header,
          if (items.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: EmptyState(
                icon: Icons.inventory_2_outlined,
                title: l10n.downloadsLocalEmpty,
                body: l10n.downloadsLocalEmptyBody,
              ),
            )
          else ...[
            SliverToBoxAdapter(
              child: ContentWidth(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(pad, Space.sm, pad, Space.md),
                  child: Card(
                    margin: EdgeInsets.zero,
                    color: cs.surfaceContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                fmtBytes(total),
                                style: tt.headlineMedium?.copyWith(
                                  color: cs.onSurface,
                                ),
                              ),
                              const SizedBox(width: Space.sm),
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  l10n.homeStatStorage,
                                  style: tt.bodyMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              const Spacer(),
                              if (!_pick.active)
                                SelectionStartButton(onPressed: _pick.start),
                            ],
                          ),
                          const SizedBox(height: Space.md),
                          // Stacked usage bar by kind.
                          ClipRRect(
                            borderRadius: BorderRadius.circular(Corners.full),
                            child: SizedBox(
                              height: 10,
                              child: Row(
                                children: [
                                  for (final k in _kindOrder)
                                    if (byKind[k]! > 0)
                                      Expanded(
                                        flex: math.max(
                                          1,
                                          (byKind[k]! *
                                                  1000 /
                                                  math.max(total, 1))
                                              .round(),
                                        ),
                                        child: Container(
                                          margin: const EdgeInsets.only(
                                            right: 2,
                                          ),
                                          color: kindColor[k],
                                        ),
                                      ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: Space.md),
                          Wrap(
                            spacing: Space.sm,
                            runSpacing: Space.sm,
                            children: [
                              for (final k in _kindOrder)
                                if (byKind[k]! > 0)
                                  FilterChip(
                                    avatar: CircleAvatar(
                                      radius: 5,
                                      backgroundColor: kindColor[k],
                                    ),
                                    label: Text(
                                      '${kindLabels[k]} ${fmtBytes(byKind[k]!)}',
                                    ),
                                    selected: _filter == k,
                                    showCheckmark: false,
                                    onSelected: (v) =>
                                        setState(() => _filter = v ? k : ''),
                                  ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_pick.active)
              PinnedHeaderSliver(
                child: ContentWidth(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      pad - Space.xs,
                      Space.xs,
                      pad - Space.xs,
                      Space.sm,
                    ),
                    child: Builder(
                      builder: (context) {
                        final ids = {for (final i in shown) i.lectureId};
                        final picked = ids.where(_pick.contains).length;
                        return SelectionBar(
                          count: picked,
                          allSelected: picked == ids.length,
                          onClose: _pick.end,
                          onToggleAll: () => _pick.toggleAll(ids),
                          actions: [
                            SelectionAction(
                              icon: Icons.delete_forever_outlined,
                              label: _filter.isEmpty
                                  ? l10n.downloadsDeleteAllFiles
                                  : l10n.downloadsDeleteKindFiles(
                                      kindLabels[_filter] ?? _filter,
                                    ),
                              destructive: true,
                              onPressed: picked == 0
                                  ? null
                                  : () => _deletePicked(shown),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            for (final c in courses.entries)
              for (final open in [_pick.active || (courses.length > 2) == _toggled.contains(c.key)]) ...[
              SliverToBoxAdapter(
                child: ContentWidth(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(pad - Space.xs, Space.md, pad - Space.xs, Space.xs),
                    child: InkWell(
                      key: ValueKey('downloads-course-${c.key}'),
                      borderRadius: BorderRadius.circular(Corners.md),
                      onTap: _pick.active
                          ? null
                          : () => setState(
                              () => _toggled.contains(c.key) ? _toggled.remove(c.key) : _toggled.add(c.key),
                            ),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: Space.xs),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 48),
                          child: DownloadCourseHeading(
                            courseId: c.key,
                            fallback: c.value.values.first.first.courseTitle,
                            lectures: c.value.length,
                            open: open,
                            bytes: c.value.values
                                .expand((l) => l)
                                .fold(0, (s, i) => s + i.bytes),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SliverList.builder(
                itemCount: open ? c.value.length : 0,
                itemBuilder: (context, i) {
                  final entry = c.value.entries.elementAt(i);
                  final list = entry.value
                    ..sort(
                      (a, b) =>
                          _kindOrder.indexOf(a.kind) -
                          _kindOrder.indexOf(b.kind),
                    );
                  final first = list.first;
                  final picking = _pick.active;
                  final picked = _pick.contains(entry.key);
                  return ContentWidth(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: pad,
                        vertical: 2,
                      ),
                      child: Card(
                        margin: EdgeInsets.zero,
                        color: picked
                            ? cs.secondaryContainer
                            : cs.surfaceContainer,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(Corners.md),
                          onLongPress: picking
                              ? null
                              : () => _pick.start(entry.key),
                          onTap: picking
                              ? () => _pick.toggle(entry.key)
                              : list.any((x) => x.kind == 'video')
                              ? () => Navigator.of(context, rootNavigator: true)
                                    .push(
                                      MaterialPageRoute(
                                        builder: (_) =>
                                            PlayerPage(lectureId: entry.key),
                                      ),
                                    )
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              Space.lg,
                              Space.md,
                              Space.sm,
                              Space.md,
                            ),
                            child: Row(
                              children: [
                                if (picking) ...[
                                  Semantics(
                                    selected: picked,
                                    child: SelectionMark(
                                      selected: picked,
                                      size: 40,
                                    ),
                                  ),
                                  const SizedBox(width: Space.lg),
                                ],
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        // Lecture names often begin with their date.
                                        [
                                          if (!first.lecture.startsWith(first.date)) first.date,
                                          first.lecture,
                                        ].where((s) => s.isNotEmpty).join(' · '),
                                        style: tt.titleSmall,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: Space.sm),
                                      Wrap(
                                        spacing: Space.xs,
                                        runSpacing: Space.xs,
                                        children: [
                                          for (final it in list)
                                            InputChip(
                                              visualDensity:
                                                  VisualDensity.compact,
                                              avatar: CircleAvatar(
                                                radius: 4,
                                                backgroundColor:
                                                    kindColor[it.kind],
                                              ),
                                              label: Text(
                                                '${kindLabels[it.kind] ?? it.kind} · ${fmtBytes(it.bytes)}',
                                              ),
                                              deleteIcon: const Icon(
                                                Icons.close_rounded,
                                                size: 16,
                                              ),
                                              deleteButtonTooltipMessage: l10n
                                                  .downloadsDeleteKindFiles(
                                                    kindLabels[it.kind] ?? '',
                                                  ),
                                              onDeleted: picking
                                                  ? null
                                                  : () => _delete(
                                                      it.lectureId,
                                                      [it.kind],
                                                      l10n.downloadsLectureKind(
                                                        kindLabels[it.kind] ??
                                                            it.kind,
                                                        fmtBytes(it.bytes),
                                                      ),
                                                    ),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                                if (!picking)
                                  MenuAnchor(
                                    menuChildren: [
                                      if (canOpenFolders)
                                        MenuItemButton(
                                          leadingIcon: const Icon(
                                            Icons.folder_open_outlined,
                                          ),
                                          onPressed: () =>
                                              revealLecture(context, entry.key),
                                          child: Text(l10n.commonShowInFolder),
                                        ),
                                      MenuItemButton(
                                        leadingIcon: Icon(
                                          Icons.delete_forever_outlined,
                                          color: cs.error,
                                        ),
                                        onPressed: () => _delete(
                                          entry.key,
                                          [for (final x in list) x.kind],
                                          l10n.downloadsLectureAllFiles(
                                            fmtBytes(
                                              list.fold(
                                                0,
                                                (s, x) => s + x.bytes,
                                              ),
                                            ),
                                          ),
                                        ),
                                        child: Text(
                                          l10n.downloadsDeleteAllFiles,
                                          style: TextStyle(color: cs.error),
                                        ),
                                      ),
                                    ],
                                    builder: (context, m, _) => IconButton(
                                      tooltip: l10n.commonMore,
                                      onPressed: () =>
                                          m.isOpen ? m.close() : m.open(),
                                      icon: const Icon(Icons.more_vert_rounded),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
          SliverToBoxAdapter(
            child: SizedBox(
              height: Space.huge + MediaQuery.paddingOf(context).bottom,
            ),
          ),
        ],
      ),
    );
  }
}
