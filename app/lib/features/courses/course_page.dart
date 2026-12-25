import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/ui_slots.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../../widgets/page_fab.dart';
import '../../widgets/report_screen.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_presentation.dart';
import '../player/player_page.dart';
import '../lms/lms_course.dart';
import 'course_workspace.dart';
import '../plugins/plugin_views.dart';
import 'course_menu.dart';
import 'download_sheet.dart';
import 'local_course_dialog.dart';
import '../../l10n/l10n.dart';
import 'course_header.dart';

/// Creates a course on this device and opens it. [onCreated] runs once the
/// course exists, before it opens.
Future<void> startLocalCourse(
  BuildContext context, {
  ValueChanged<String>? onCreated,
}) async {
  final app = context.read<AppState>();
  final id = await openLocalCourseDialog(context, app.api);
  if (!context.mounted || id == null) return;
  onCreated?.call(id);
  await app.loadCourses();
  if (!context.mounted) return;
  await Navigator.of(context)
      .push(MaterialPageRoute(builder: (_) => CoursePage(courseId: id)));
}

class CoursePage extends StatefulWidget {
  const CoursePage({super.key, required this.courseId});
  final String courseId;
  @override
  State<CoursePage> createState() => _CoursePageState();
}

class _CoursePageState extends State<CoursePage> {
  Course? _course;
  List<Lecture> _lectures = [];
  Object? _error;
  bool _loading = true;
  bool _syncing = false;
  bool _localNewestFirst = false;
  final Set<String> _sel = {};
  StreamSubscription? _sub;
  // The loader waits out the route transition: a quick read shows no
  // spinner under the course art flying into the header.
  bool _slow = false;
  Timer? _slowTimer;

  bool get _selecting => _sel.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _course = context.read<AppState>().course(widget.courseId);
    _load();
    _slowTimer = Timer(Motion.medium4, () {
      if (mounted) setState(() => _slow = true);
    });
    _sub = context.read<AppState>().events.listen((e) {
      final d = e['data'];
      if (e['type'] == 'library_changed' ||
          e['type'] == 'lecture_changed' &&
              d is Map &&
              d['course_id'] == widget.courseId) {
        _load(quiet: true);
      }
    });
  }

  @override
  void dispose() {
    _slowTimer?.cancel();
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load({bool sync = false, bool quiet = false}) async {
    if (sync) setState(() => _syncing = true);
    try {
      final r = await context.read<AppState>().api.get(
        '/api/courses/${widget.courseId}/lectures',
        sync ? {'sync': '1'} : null,
      ) as Map;
      if (!mounted) return;
      setState(() {
        _course = Course((r['course'] as Map).cast<String, dynamic>());
        _lectures = jsonList(r['lectures'])
            .map((e) => Lecture((e as Map).cast<String, dynamic>()))
            .toList();
        _error = null;
      });
    } catch (e) {
      if (mounted && !quiet) setState(() => _error = e);
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _syncing = false;
        });
      }
    }
  }

  void _open(Lecture l) => Navigator.of(context, rootNavigator: true)
      .push(
        MaterialPageRoute(
          builder: (_) => PlayerPage(
            lectureId: l.id,
            startInCanvas: context.read<UiPrefs>().lectureCanvas,
          ),
        ),
      )
      .then((_) => _load(quiet: true));

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final course = app.course(widget.courseId) ?? _course;
    final base = Theme.of(context);
    final s = course == null ? base.colorScheme : courseScheme(context, course);
    final tt = base.textTheme;
    final compact = context.isCompact;
    final pad = compact ? Space.lg : Space.xl;

    final prefs = context.watch<UiPrefs>();
    final newestFirst = course?.isLocal == true
        ? _localNewestFirst
        : prefs.lecturesNewestFirst;
    // Lectures are numbered from the first to the last, whichever way they are shown.
    final ordered = [..._lectures]
      ..sort(
        (a, b) => a.beginAt != b.beginAt
            ? a.beginAt - b.beginAt
            : a.id.compareTo(b.id),
      );
    final ordinal = {for (final (i, l) in ordered.indexed) l.id: i + 1};
    final list = newestFirst ? ordered.reversed.toList() : ordered;
    final playable = list.where((l) => l.hasPlayback).toList();
    final local = list.where((l) => l.assets.isNotEmpty).length;
    // Resume where the student left off: the last lecture with progress if
    // unfinished, else the next playable one; first lecture when untouched.
    final chrono = ordered.where((l) => l.hasPlayback).toList();
    Lecture? resume;
    final lastIdx = chrono.lastIndexWhere((l) => l.positionMs > 0);
    if (lastIdx < 0) {
      resume = chrono.isEmpty ? null : chrono.first;
    } else {
      final l = chrono[lastIdx];
      final done = l.durationS > 0 && l.positionMs >= l.durationS * 900;
      resume = done
          ? (lastIdx + 1 < chrono.length ? chrono[lastIdx + 1] : null)
          : l;
    }
    // Interleave month headings with lectures.
    final rows = <Object>[];
    String? month;
    for (final l in list) {
      final d = l.begin;
      final m = course?.isLocal == true
          ? l10n.localCourse
          : d == null
          ? l10n.courseUnscheduled
          : l10n.dateYearMonth(d.year, d.month);
      if (m != month) rows.add(m);
      month = m;
      rows.add(l);
    }

    return ReportScreen(
      value: {
        'screen': l10n.screenCourse,
        'course_id': widget.courseId,
        if (course != null) 'course': course.title,
      },
      child: Theme(
        data: base.copyWith(
          colorScheme: base.colorScheme.copyWith(
            primary: s.primary,
            primaryContainer: s.primaryContainer,
            onPrimaryContainer: s.onPrimaryContainer,
            secondaryContainer: s.secondaryContainer,
            onSecondaryContainer: s.onSecondaryContainer,
          ),
        ),
        child: Scaffold(
          backgroundColor: base.colorScheme.surface,
          body: CustomScrollView(
            slivers: [
              SliverAppBar(
                pinned: true,
                backgroundColor: base.colorScheme.surfaceContainerLowest,
                title: AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.short4),
                  child: _selecting
                      ? Text(
                          l10n.courseSelectedCount(_sel.length),
                          key: const ValueKey(1),
                        )
                      : const SizedBox.shrink(key: ValueKey(0)),
                ),
                leading: _selecting
                    ? IconButton(
                        onPressed: () => setState(_sel.clear),
                        icon: const Icon(Icons.close_rounded),
                      )
                    : null,
                actions: _selecting
                    ? [
                        IconButton(
                          tooltip: l10n.coursePlaceItems,
                          icon: const Icon(Icons.add_to_photos_outlined),
                          onPressed: _sel.isEmpty
                              ? null
                              : () => addCourseItems(
                                  context,
                                  widget.courseId,
                                  lectures: _sel.toList(),
                                ),
                        ),
                        TextButton(
                          onPressed: () => setState(
                            () => _sel.length == list.length
                                ? _sel.clear()
                                : _sel.addAll(list.map((l) => l.id)),
                          ),
                          child: Text(
                            _sel.length == list.length
                                ? l10n.commonDeselectAll
                                : l10n.commonSelectAll,
                          ),
                        ),
                      ]
                    : [
                        if (course?.isLocal == true)
                          IconButton(
                            tooltip: l10n.localVideosAdd,
                            icon: const Icon(Icons.video_call_outlined),
                            onPressed: () async {
                              await openLocalCourseDialog(
                                context,
                                app.api,
                                courseId: widget.courseId,
                              );
                              if (!mounted) return;
                              await _load();
                              await app.loadCourses(quiet: true);
                            },
                          ),
                        // Wide windows reach the course agent from the
                        // assistant launcher's course segment instead.
                        if (course != null && context.sizeClass.index < SizeClass.expanded.index)
                          Padding(
                            padding: const EdgeInsets.only(right: Space.xs),
                            child: FilledButton.tonalIcon(
                              onPressed: () => openCourseAssistant(
                                context,
                                widget.courseId,
                                course.title,
                              ),
                              icon: const Icon(Icons.forum_outlined, size: 18),
                              label: Text(l10n.courseAssistant),
                            ),
                          ),
                        IconButton(
                          tooltip: l10n.courseRefreshSchedule,
                          onPressed: _syncing ? null : () => _load(sync: true),
                          icon: _syncing
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.5,
                                  ),
                                )
                              : const Icon(Icons.sync_rounded),
                        ),
                        if (course != null)
                          PluginMenuButton(
                            surface: 'course.menu',
                            exportScope: 'course',
                            context_: {'course_id': widget.courseId},
                          ),
                        if (course != null)
                          Builder(
                            builder: (ctx) => IconButton(
                              tooltip: l10n.commonMore,
                              onPressed: () {
                                final box = ctx.findRenderObject() as RenderBox;
                                showCourseMenu(
                                  context,
                                  course,
                                  box.localToGlobal(
                                    box.size.bottomCenter(Offset.zero),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.more_vert_rounded),
                            ),
                          ),
                        const SizedBox(width: Space.sm),
                      ],
              ),
              if (course != null)
                SliverToBoxAdapter(
                  child: ContentWidth(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(pad, 0, pad, Space.lg),
                      child: CourseHeader(
                        course: course,
                        scheme: s,
                        lectures: list.length,
                        local: local,
                        resume: resume,
                        resumeStarted: resume != null && resume.positionMs > 0,
                        onResume: resume == null ? null : () => _open(resume!),
                      ),
                    ),
                  ),
                ),
              if (course != null)
                SliverToBoxAdapter(
                  child: ContentWidth(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: pad),
                      child: CourseDocuments(
                        key: ValueKey(widget.courseId),
                        courseId: widget.courseId,
                      ),
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: ContentWidth(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, 0),
                    child: LmsCourseSection(courseId: widget.courseId),
                  ),
                ),
              ),
              SliverToBoxAdapter(
                child: ContentWidth(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(pad, 0, pad, 0),
                    child: UiSlotOutlet(
                      target: 'course.detail.sections',
                      context_: {'course_id': widget.courseId},
                    ),
                  ),
                ),
              ),
              if (_loading && !_slow)
                const SliverToBoxAdapter(child: SizedBox.shrink())
              else if (_loading)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: CenteredLoader(label: l10n.courseLoadingSchedule),
                )
              else if (_error != null && list.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: ErrorState(
                    error: _error!,
                    onRetry: () => _load(sync: true),
                  ),
                )
              else ...[
                SliverToBoxAdapter(
                  child: ContentWidth(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        pad,
                        Space.sm,
                        pad - Space.sm,
                        Space.sm,
                      ),
                      child: Row(
                        children: [
                          Text(
                            l10n.courseLectureTotal(list.length),
                            style: tt.titleMedium,
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: () => course?.isLocal == true
                                ? setState(
                                    () => _localNewestFirst = !newestFirst,
                                  )
                                : prefs.update(
                                    (p) => p.lecturesNewestFirst = !newestFirst,
                                  ),
                            icon: AnimatedRotation(
                              turns: newestFirst ? 0 : 0.5,
                              duration: Motion.durationOf(
                                context,
                                Motion.medium2,
                              ),
                              curve: Motion.emphasized,
                              child: const Icon(
                                Icons.arrow_downward_rounded,
                                size: 18,
                              ),
                            ),
                            label: Text(
                              newestFirst
                                  ? l10n.courseNewestFirst
                                  : l10n.courseOldestFirst,
                            ),
                          ),
                          TextButton.icon(
                            onPressed: playable.isEmpty
                                ? null
                                : () {
                                    // Start with the lectures that have nothing downloaded; when all have something, with all of them.
                                    final missing = playable.where(
                                      (l) => l.assets.isEmpty,
                                    );
                                    setState(
                                      () => _sel.addAll(
                                        (missing.isEmpty ? playable : missing)
                                            .map((l) => l.id),
                                      ),
                                    );
                                  },
                            icon: const Icon(Icons.checklist_rounded, size: 18),
                            label: Text(l10n.courseBatchDownload),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(pad, 0, pad, 120),
                  sliver: SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) {
                      final row = rows[i];
                      if (row is String) {
                        return ContentWidth(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              Space.xs,
                              i == 0 ? 0 : Space.lg,
                              0,
                              Space.sm,
                            ),
                            child: Row(
                              children: [
                                Text(
                                  row,
                                  style: tt.labelLarge?.copyWith(
                                    color: s.primary,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                                const SizedBox(width: Space.md),
                                Expanded(
                                  child: Divider(
                                    height: 1,
                                    color: base.colorScheme.outlineVariant
                                        .withValues(alpha: 0.6),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }
                      final l = row as Lecture;
                      return ContentWidth(
                        child: _LectureTile(
                          key: ValueKey(l.id),
                          lecture: l,
                          ordinal: ordinal[l.id]!,
                          selecting: _selecting,
                          selected: _sel.contains(l.id),
                          onTap: () {
                            if (_selecting) {
                              setState(
                                () => _sel.contains(l.id)
                                    ? _sel.remove(l.id)
                                    : _sel.add(l.id),
                              );
                            } else if (l.hasStudyMaterial) {
                              _open(l);
                            }
                          },
                          onLongPress: () => setState(() => _sel.add(l.id)),
                          onAdd: () => addCourseItems(
                            context,
                            widget.courseId,
                            lectures: [l.id],
                          ),
                          onDownload: () => showDownloadSheet(context, [
                            l.id,
                          ], title: l.shortTitle),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
          floatingActionButton: PageFab(
            visible: _selecting,
            child: AnimatedScale(
              scale: _selecting ? 1 : 0,
              duration: Motion.durationOf(context, Motion.medium2),
              curve: _selecting
                  ? Motion.emphasizedDecelerate
                  : Motion.emphasizedAccelerate,
              child: FloatingActionButton.extended(
                heroTag: null,
                onPressed: !playable.any((l) => _sel.contains(l.id))
                    ? null
                    : () async {
                        final ids = playable
                            .where((l) => _sel.contains(l.id))
                            .map((l) => l.id)
                            .toList();
                        if (ids.isEmpty) return;
                        await showDownloadSheet(context, ids);
                        if (mounted) setState(_sel.clear);
                      },
                icon: const Icon(Icons.download_rounded),
                label: Text(l10n.courseDownloadSelected(_sel.length)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LectureTile extends StatefulWidget {
  const _LectureTile({
    super.key,
    required this.lecture,
    required this.ordinal,
    required this.selecting,
    required this.selected,
    required this.onTap,
    required this.onLongPress,
    required this.onDownload,
    required this.onAdd,
  });
  final Lecture lecture;
  final int ordinal;
  final bool selecting, selected;
  final VoidCallback onTap, onDownload, onAdd;
  final VoidCallback? onLongPress;

  @override
  State<_LectureTile> createState() => _LectureTileState();
}

class _LectureTileState extends State<_LectureTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final l = widget.lecture;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final app = context.watch<AppState>();
    final active = ['video', 'slides', 'courseware', 'transcript']
        .map((k) => app.jobFor(l.id, k))
        .whereType<Job>()
        .where((j) => j.active)
        .toList();
    final d = l.begin;
    final watched = l.durationS > 0 && l.positionMs > 0
        ? (l.positionMs / (l.durationS * 1000)).clamp(0.0, 1.0)
        : 0.0;
    final disabled = !l.hasStudyMaterial;

    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xs),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedContainer(
          duration: Motion.durationOf(context, Motion.medium1),
          curve: Motion.emphasized,
          decoration: BoxDecoration(
            color: widget.selected
                ? cs.secondaryContainer
                : _hover && !disabled
                ? cs.surfaceContainerHigh
                : cs.surfaceContainer,
            borderRadius: BorderRadius.circular(
              widget.selected ? Corners.xl : Corners.lg,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(Corners.lg),
              onTap: widget.onTap,
              onLongPress: widget.onLongPress,
              child: Opacity(
                opacity: disabled ? 0.55 : 1,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.md,
                    Space.md,
                    Space.sm,
                    Space.md,
                  ),
                  child: Row(
                    children: [
                      AnimatedSwitcher(
                        duration: Motion.durationOf(context, Motion.short4),
                        transitionBuilder: (c, a) =>
                            ScaleTransition(scale: a, child: c),
                        child: widget.selecting
                            ? SizedBox(
                                key: const ValueKey('cb'),
                                width: 52,
                                child: Checkbox(
                                  value: widget.selected,
                                  onChanged: (_) => widget.onTap(),
                                ),
                              )
                            : _DateBlock(key: const ValueKey('date'), date: d),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              l.shortTitle,
                              style: tt.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              [
                                l10n.lectureOrdinal(widget.ordinal),
                                if (d != null) fmtLectureDate(d),
                                if (l.durationS > 0) fmtDuration(l.durationS),
                                if (l.room.isNotEmpty) l.room,
                                if (disabled)
                                  (l.upcoming
                                      ? l10n.lectureNotStarted
                                      : l10n.lectureNoReplay),
                              ].join(' · '),
                              style: tt.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (l.assets.isNotEmpty || l.segments > 0) ...[
                              const SizedBox(height: Space.xs),
                              AssetBadges(
                                assets: l.assets,
                                segments: l.segments,
                              ),
                            ],
                            if (watched > 0) ...[
                              const SizedBox(height: Space.sm),
                              SizedBox(
                                width: 120,
                                child: LinearProgressIndicator(
                                  value: watched,
                                  minHeight: 3,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ],
                            AnimatedSize(
                              duration: Motion.durationOf(
                                context,
                                Motion.medium2,
                              ),
                              curve: Motion.emphasized,
                              child: active.isEmpty
                                  ? const SizedBox(width: double.infinity)
                                  : Padding(
                                      padding: const EdgeInsets.only(
                                        top: Space.sm,
                                      ),
                                      child: Column(
                                        children: [
                                          for (final j in active)
                                            JobProgressLine(job: j),
                                        ],
                                      ),
                                    ),
                            ),
                          ],
                        ),
                      ),
                      if (!widget.selecting)
                        IconButton(
                          tooltip: l10n.coursePlaceItems,
                          onPressed: widget.onAdd,
                          icon: const Icon(Icons.add_to_photos_outlined),
                        ),
                      if (!widget.selecting && !disabled) ...[
                        IconButton(
                          tooltip: l10n.commonDownload,
                          onPressed: l.hasPlayback ? widget.onDownload : null,
                          icon: const Icon(Icons.download_outlined),
                        ),
                        IconButton.filledTonal(
                          tooltip: l10n.commonPlay,
                          onPressed: widget.onTap,
                          icon: const Icon(Icons.play_arrow_rounded),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DateBlock extends StatelessWidget {
  const _DateBlock({super.key, required this.date});
  final DateTime? date;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      width: 52,
      height: 56,
      decoration: BoxDecoration(
        color: cs.primaryContainer,
        borderRadius: BorderRadius.circular(Corners.md),
      ),
      child: date == null
          ? Icon(Icons.play_circle_outline, color: cs.onPrimaryContainer)
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  l10n.dateMonth(date!.month),
                  style: tt.labelSmall?.copyWith(color: cs.onPrimaryContainer),
                ),
                Text(
                  '${date!.day}',
                  style: tt.titleLarge?.copyWith(
                    color: cs.onPrimaryContainer,
                    height: 1.1,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
    );
  }
}
