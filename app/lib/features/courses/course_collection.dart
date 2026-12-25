import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../../widgets/states.dart';
import '../../widgets/fold_chevron.dart';
import '../sources/sources_page.dart';
import '../materials/import_materials.dart';
import 'course_card.dart';
import 'course_page.dart';
import 'course_menu.dart';

/// The orders the course collection offers.
enum CourseSort {
  recent,
  name,
  progress,
  lectures,
  term,
  custom;

  String get label => switch (this) {
    recent => l10n.coursesSortRecent,
    name => l10n.coursesSortName,
    progress => l10n.coursesSortProgress,
    lectures => l10n.coursesSortLectures,
    term => l10n.coursesSortTerm,
    custom => l10n.coursesSortCustom,
  };

  IconData get icon => switch (this) {
    recent => Icons.history_rounded,
    name => Icons.sort_by_alpha_rounded,
    progress => Icons.donut_large_rounded,
    lectures => Icons.video_library_outlined,
    term => Icons.calendar_month_outlined,
    custom => Icons.drag_indicator_rounded,
  };

  static CourseSort of(UiPrefs p) =>
      CourseSort.values.asNameMap()[p.courseSort] ?? CourseSort.recent;
}

/// [courses] in the order [p] asks for: by the chosen key (the user's own
/// order for [CourseSort.custom], new courses after it by recency), turned
/// around when reversed, pinned ones first when asked.
List<Course> sortCourses(Iterable<Course> courses, UiPrefs p) {
  final sort = CourseSort.of(p);
  final order = {
    for (final (i, id) in (p.courseOrder ?? const <String>[]).indexed) id: i,
  };
  int recent(Course a, Course b) => b.lastLearnAt.compareTo(a.lastLearnAt);
  int key(Course a, Course b) => switch (sort) {
    CourseSort.recent => recent(a, b),
    CourseSort.name => a.title.compareTo(b.title),
    CourseSort.progress => b.progress.compareTo(a.progress),
    CourseSort.lectures => b.lectureTotal.compareTo(a.lectureTotal),
    CourseSort.term => b.term.compareTo(a.term),
    CourseSort.custom => (order[a.id] ?? 1 << 30).compareTo(
      order[b.id] ?? 1 << 30,
    ),
  };
  final reverse = p.courseReverse && sort != CourseSort.custom;
  return courses.toList()..sort((a, b) {
    if (p.coursePinnedFirst && a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final k = reverse ? key(b, a) : key(a, b);
    return k != 0 ? k : recent(a, b);
  });
}

bool get _mouseFirst => switch (defaultTargetPlatform) {
  TargetPlatform.linux ||
  TargetPlatform.macOS ||
  TargetPlatform.windows => true,
  _ => false,
};

/// The user's courses as the 资料 page shows them: a toolbar with their
/// count, the order and the view; then, grouped by term unless turned off,
/// grids of cards or rows. The current term, local courses and recently
/// studied terms are open; older ones fold. Dragging a course (with the
/// mouse at any time, by holding it on touch in the custom order) puts it
/// in place and keeps that order.
class CourseCollection extends StatefulWidget {
  const CourseCollection({
    super.key,
    this.query = '',
    this.onOpen,
    this.visibleIds,
    this.embedded = false,
  });
  final Set<String>? visibleIds;
  final bool embedded;
  final ValueChanged<Course>? onOpen;
  final String query;

  @override
  State<CourseCollection> createState() => _CourseCollectionState();
}

class _Section {
  _Section(this.key, this.title, this.courses, {this.folds = false});
  final String key;
  final String? title;
  final List<Course> courses;
  final bool folds;
}

class _CourseCollectionState extends State<CourseCollection> {
  /// Folding sections the user opened, and open ones the user folded.
  final _toggled = <String>{};

  List<_Section> _sections(List<Course> sorted, UiPrefs p) {
    if (!p.courseGroup) return [_Section('all', null, sorted)];
    final terms = sorted
        .where((c) => !c.isLocal && c.term.isNotEmpty)
        .map((c) => c.term)
        .toSet();
    final latest = terms.isEmpty
        ? null
        : terms.reduce((a, b) => a.compareTo(b) > 0 ? a : b);
    final recent = DateTime.now().subtract(const Duration(days: 30));
    final pinned = p.coursePinnedFirst
        ? sorted.where((c) => c.pinned).toList()
        : <Course>[];
    final byTerm = <String, List<Course>>{};
    for (final c in sorted) {
      if (pinned.contains(c)) continue;
      (byTerm[c.isLocal ? 'local' : c.term] ??= []).add(c);
    }
    final keys = byTerm.keys.toList()
      ..sort((a, b) {
        // The current term, then local courses, then the rest newest first.
        int rank(String k) => k == latest
            ? 0
            : k == 'local'
            ? 1
            : 2;
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : b.compareTo(a);
      });
    return [
      if (pinned.isNotEmpty)
        _Section('pinned', l10n.coursesPinnedSection, pinned),
      for (final k in keys)
        _Section(
          k,
          byTerm[k]!.first.termLabel,
          byTerm[k]!,
          folds:
              k.isNotEmpty &&
              k != latest &&
              k != 'local' &&
              !byTerm[k]!.any(
                (c) =>
                    DateTime.tryParse(c.lastLearnAt)?.isAfter(recent) == true,
              ),
        ),
    ];
  }

  /// Keeps [ids], dragged into a new order, in the custom order: the rest of
  /// the courses keep their places around them.
  void _reorder(List<String> ids, List<Course> shown) {
    final prefs = context.read<UiPrefs>();
    final all = sortCourses(
      context.read<AppState>().courses,
      prefs,
    ).map((c) => c.id).toList();
    // The courses as shown first (they may be grouped), then the others.
    final flat = [
      ...shown.map((c) => c.id),
      ...all.where((id) => !shown.any((c) => c.id == id)),
    ];
    // The dragged section's places, filled in its new order.
    final moved = ids.toSet();
    final it = ids.iterator;
    final next = [
      for (final id in flat) moved.contains(id) ? (it..moveNext()).current : id,
    ];
    HapticFeedback.selectionClick();
    prefs.update((p) {
      p.courseOrder = next;
      p.courseSort = CourseSort.custom.name;
    });
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final prefs = context.watch<UiPrefs>();
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final q = widget.query.trim().toLowerCase();
    final hidden = app.courses.where((c) => c.hidden).length;
    final courses = app.courses.where((c) {
      if (widget.visibleIds?.contains(c.id) == false) return false;
      if (c.hidden && !prefs.courseShowHidden) return false;
      if (q.isEmpty) return true;
      return c.title.toLowerCase().contains(q) ||
          c.rawTitle.toLowerCase().contains(q) ||
          c.teacher.toLowerCase().contains(q) ||
          c.teachers.any((t) => t.toLowerCase().contains(q));
    });
    final sorted = sortCourses(courses, prefs);
    final sections = _sections(sorted, prefs);
    final shown = [for (final s in sections) ...s.courses];
    final custom = CourseSort.of(prefs) == CourseSort.custom;
    final pad = context.isCompact ? Space.md : Space.lg;

    if (app.courses.isEmpty && !widget.embedded) {
      return EmptyState(
        icon: Icons.folder_outlined,
        title: l10n.coursesEmptyTitle,
        body: l10n.coursesEmptyBody,
        action: Wrap(
          alignment: WrapAlignment.center,
          children: [
            FilledButton.icon(
              onPressed: app.connected ? () => importMaterials(context) : null,
              icon: const Icon(Icons.add_rounded),
              label: Text(l10n.spaceImport),
            ),
            TextButton(
              onPressed: app.connected ? () => startLocalCourse(context) : null,
              child: Text(l10n.localCourseCreate),
            ),
          ],
        ),
      );
    }
    final body = Padding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Toolbar(
            count: sorted.length,
            hidden: hidden,
            custom: custom,
            embedded: widget.embedded,
          ),
          if (sorted.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.huge),
              child: Text(
                q.isEmpty
                    ? l10n.coursesAllHidden
                    : l10n.coursesNoMatch(widget.query),
                textAlign: TextAlign.center,
                style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          for (final s in sections)
            _SectionView(
              key: ValueKey('section-${s.key}'),
              section: s,
              // A search shows every match.
              open: q.isNotEmpty || s.folds == _toggled.contains(s.key),
              onToggle: () => setState(
                () => _toggled.contains(s.key)
                    ? _toggled.remove(s.key)
                    : _toggled.add(s.key),
              ),
              grid: _CourseGrid(
                courses: s.courses,
                onOpen: widget.onOpen,
                list: prefs.courseView == 'list',
                size: prefs.courseSize,
                custom: custom,
                onReorder: (ids) => _reorder(ids, shown),
              ),
            ),
        ],
      ),
    );
    if (widget.embedded) return body;
    return ListView(
      padding: EdgeInsets.only(
        top: Space.sm,
        bottom: Space.huge + MediaQuery.paddingOf(context).bottom,
      ),
      children: [ContentWidth(max: 1280, child: body)],
    );
  }
}

/// The count, a hint while the order is the user's own, and the sort and
/// view menus.
class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.count,
    required this.hidden,
    required this.custom,
    required this.embedded,
  });
  final int count, hidden;
  final bool custom, embedded;

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<UiPrefs>();
    final app = context.read<AppState>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final sort = CourseSort.of(prefs);
    Widget check(bool on) => Icon(on ? Icons.check_rounded : null, size: 20);
    void set(void Function(UiPrefs p) change) => prefs.update(change);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.sm),
      child: Row(
        children: [
          Text(
            embedded ? l10n.commonCourses : l10n.coursesCount(count),
            style: embedded
                ? tt.titleMedium?.copyWith(fontWeight: FontWeight.w600)
                : tt.titleSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: AnimatedSwitcher(
              duration: Motion.medium2,
              child: custom
                  ? Row(
                      key: const ValueKey('hint'),
                      children: [
                        Icon(
                          Icons.drag_indicator_rounded,
                          size: 16,
                          color: cs.outline,
                        ),
                        const SizedBox(width: Space.xxs),
                        Flexible(
                          child: Text(
                            _mouseFirst
                                ? l10n.coursesDragHint
                                : l10n.coursesHoldHint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.bodySmall?.copyWith(color: cs.outline),
                          ),
                        ),
                      ],
                    )
                  : const SizedBox.shrink(),
            ),
          ),
          MenuAnchor(
            builder: (context, menu, _) => TextButton.icon(
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              icon: Icon(sort.icon, size: 18),
              label: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(sort.label),
                  if (sort != CourseSort.custom)
                    AnimatedRotation(
                      turns: prefs.courseReverse ? 0.5 : 0,
                      duration: Motion.medium2,
                      curve: Motion.emphasized,
                      child: const Icon(Icons.arrow_downward_rounded, size: 16),
                    ),
                ],
              ),
            ),
            menuChildren: [
              for (final s in CourseSort.values)
                MenuItemButton(
                  leadingIcon: Icon(s.icon, size: 20),
                  trailingIcon: check(s == sort),
                  onPressed: () => set((p) => p.courseSort = s.name),
                  child: Text(s.label),
                ),
              const Divider(),
              CheckboxMenuButton(
                value: prefs.courseReverse,
                onChanged: sort == CourseSort.custom
                    ? null
                    : (v) => set((p) => p.courseReverse = v ?? false),
                closeOnActivate: false,
                child: Text(l10n.coursesSortReverse),
              ),
              CheckboxMenuButton(
                value: prefs.coursePinnedFirst,
                onChanged: (v) => set((p) => p.coursePinnedFirst = v ?? true),
                closeOnActivate: false,
                child: Text(l10n.coursesPinnedFirst),
              ),
            ],
          ),
          MenuAnchor(
            builder: (context, menu, _) => IconButton(
              tooltip: l10n.coursesView,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
              icon: Icon(
                prefs.courseView == 'list'
                    ? Icons.view_agenda_outlined
                    : Icons.grid_view_rounded,
              ),
            ),
            menuChildren: [
              MenuItemButton(
                leadingIcon: const Icon(Icons.grid_view_rounded, size: 20),
                trailingIcon: check(prefs.courseView == 'cards'),
                onPressed: () => set((p) => p.courseView = 'cards'),
                child: Text(l10n.coursesViewCards),
              ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.view_agenda_outlined, size: 20),
                trailingIcon: check(prefs.courseView == 'list'),
                onPressed: () => set((p) => p.courseView = 'list'),
                child: Text(l10n.coursesViewList),
              ),
              const Divider(),
              for (final (i, label) in [
                l10n.coursesSizeSmall,
                l10n.coursesSizeMedium,
                l10n.coursesSizeLarge,
              ].indexed)
                MenuItemButton(
                  leadingIcon: Icon(
                    Icons.crop_square_rounded,
                    size: 14.0 + i * 4,
                  ),
                  trailingIcon: check(
                    prefs.courseView == 'cards' && prefs.courseSize == i,
                  ),
                  onPressed: prefs.courseView == 'cards'
                      ? () => set((p) => p.courseSize = i)
                      : null,
                  child: Text(label),
                ),
              const Divider(),
              CheckboxMenuButton(
                value: prefs.courseGroup,
                onChanged: (v) => set((p) => p.courseGroup = v ?? true),
                closeOnActivate: false,
                child: Text(l10n.coursesGroupByTerm),
              ),
              CheckboxMenuButton(
                value: prefs.courseShowHidden,
                onChanged: hidden == 0 && !prefs.courseShowHidden
                    ? null
                    : (v) => set((p) => p.courseShowHidden = v ?? false),
                closeOnActivate: false,
                child: Text(
                  hidden == 0
                      ? l10n.coursesShowHidden
                      : '${l10n.coursesShowHidden} · $hidden',
                ),
              ),
              const Divider(),
              if (!embedded)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.add_rounded, size: 20),
                  onPressed: app.connected
                      ? () => startLocalCourse(context)
                      : null,
                  child: Text(l10n.localCourseCreate),
                ),
              if (app.anySignedIn)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.sync_rounded, size: 20),
                  onPressed: app.coursesLoading
                      ? null
                      : () => app.loadCourses(sync: true),
                  child: Text(l10n.coursesSync),
                ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.extension_outlined, size: 20),
                onPressed: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const SourcesPage())),
                child: Text(l10n.sourcesTitle),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A section's header — its title and count, with a chevron when it folds —
/// over its grid.
class _SectionView extends StatelessWidget {
  const _SectionView({
    super.key,
    required this.section,
    required this.open,
    required this.onToggle,
    required this.grid,
  });
  final _Section section;
  final bool open;
  final VoidCallback onToggle;
  final Widget grid;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final title = section.title;
    final body = AnimatedSize(
      duration: Motion.medium4,
      curve: Motion.emphasized,
      alignment: Alignment.topCenter,
      child: open
          ? Padding(
              padding: const EdgeInsets.only(bottom: Space.lg),
              child: grid,
            )
          : const SizedBox(width: double.infinity),
    );
    if (title == null) return body;
    // The title and count share one Expanded, so the chevron always sits at
    // the row's end, under the toolbar's last icon button.
    final header = Row(
      children: [
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: Space.sm),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 1),
                decoration: BoxDecoration(
                  color: cs.secondaryContainer,
                  borderRadius: BorderRadius.circular(Corners.full),
                ),
                child: Text(
                  '${section.courses.length}',
                  style: tt.labelMedium?.copyWith(color: cs.onSecondaryContainer),
                ),
              ),
            ],
          ),
        ),
        FoldChevron(open: open),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(Corners.md),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(start: Space.xs),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: header,
            ),
          ),
        ),
        body,
      ],
    );
  }
}

/// [courses] on a grid of equal cells that reflows as they move: cards
/// sized by [size], or rows when [list]. A course dragged over another takes
/// its place; dropped, the new order goes to [onReorder].
class _CourseGrid extends StatefulWidget {
  const _CourseGrid({
    required this.courses,
    required this.list,
    required this.size,
    required this.custom,
    required this.onReorder,
    required this.onOpen,
  });
  final List<Course> courses;
  final bool list, custom;
  final int size;
  final ValueChanged<List<String>> onReorder;
  final ValueChanged<Course>? onOpen;

  @override
  State<_CourseGrid> createState() => _CourseGridState();
}

class _CourseGridState extends State<_CourseGrid> {
  final _box = GlobalKey();
  List<String>? _preview;
  String? _dragging;

  static const _gap = Space.md;

  @override
  Widget build(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final byId = {for (final c in widget.courses) c.id: c};
    final order = [
      for (final id in _preview ?? const <String>[])
        if (byId.containsKey(id)) id,
      for (final c in widget.courses)
        if (!(_preview?.contains(c.id) ?? false)) c.id,
    ];
    // Touch drags need a hold, which then can't open the course menu.
    final draggable = _mouseFirst || widget.custom;
    return LayoutBuilder(
      builder: (context, c) {
        final target = widget.list
            ? 360.0
            : const [208.0, 264.0, 352.0][widget.size];
        final cols = math.max(
          1,
          ((c.maxWidth + _gap) / (target + _gap)).floor(),
        );
        final w = (c.maxWidth - _gap * (cols - 1)) / cols;
        final h = widget.list
            ? 72 + (scale - 1) * 40
            : const [204.0, 236.0, 300.0][widget.size] + (scale - 1) * 64;
        final rows = (order.length / cols).ceil();
        Rect rect(int i) => Rect.fromLTWH(
          (i % cols) * (w + _gap),
          (i ~/ cols) * (h + _gap),
          w,
          h,
        );
        final reduce = MediaQuery.disableAnimationsOf(context);
        return DragTarget<String>(
          onWillAcceptWithDetails: (d) => byId.containsKey(d.data),
          onMove: (d) {
            final box = _box.currentContext?.findRenderObject() as RenderBox?;
            if (box == null) return;
            final p = box.globalToLocal(d.offset + Offset(w / 2, h / 2));
            final col = (p.dx / (w + _gap)).floor().clamp(0, cols - 1);
            final row = (p.dy / (h + _gap)).floor().clamp(
              0,
              math.max(0, rows - 1),
            );
            final to = (row * cols + col).clamp(0, order.length - 1).toInt();
            final from = order.indexOf(d.data);
            if (from < 0 || from == to) return;
            setState(
              () => _preview = [...order]
                ..removeAt(from)
                ..insert(to, d.data),
            );
            HapticFeedback.selectionClick();
          },
          onAcceptWithDetails: (_) {
            final next = _preview;
            setState(() {
              _preview = null;
              _dragging = null;
            });
            if (next != null &&
                !listEquals(next, widget.courses.map((c) => c.id).toList())) {
              widget.onReorder(next);
            }
          },
          builder: (context, _, _) => SizedBox(
            key: _box,
            height: rows == 0 ? 0 : rows * (h + _gap) - _gap,
            child: Stack(
              children: [
                for (final (i, id) in order.indexed)
                  AnimatedPositioned.fromRect(
                    key: ValueKey(id),
                    duration: reduce ? Duration.zero : Motion.medium4,
                    curve: Motion.emphasized,
                    rect: rect(i),
                    // Laid out at its new size at once, not squeezed on the way.
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.topLeft,
                        minWidth: w,
                        maxWidth: w,
                        minHeight: h,
                        maxHeight: h,
                        child: _item(context, byId[id]!, Size(w, h), draggable),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _item(BuildContext context, Course course, Size size, bool draggable) {
    final cs = Theme.of(context).colorScheme;
    void open() {
      final onOpen = widget.onOpen;
      if (onOpen != null) {
        onOpen(course);
      } else {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => CoursePage(courseId: course.id)),
        );
      }
    }

    final touchDrag = draggable && !_mouseFirst;
    void Function(Offset)? menu = touchDrag
        ? null
        : (pos) => showCourseMenu(context, course, pos);
    Widget card() => widget.list
        ? CourseRow(course: course, onTap: open, onMenu: menu)
        : CourseCard(course: course, fill: true, onTap: open, onMenu: menu);
    final child = AnimatedOpacity(
      opacity: course.hidden ? 0.55 : 1,
      duration: Motion.medium1,
      child: card(),
    );
    if (!draggable) return child;
    final feedback = SizedBox.fromSize(
      size: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 1, end: 1.04),
        duration: Motion.short4,
        curve: Motion.emphasizedDecelerate,
        builder: (context, s, child) => Transform.scale(scale: s, child: child),
        child: Material(
          elevation: 8,
          shadowColor: cs.shadow.withValues(alpha: 0.4),
          borderRadius: BorderRadius.circular(Corners.xl),
          clipBehavior: Clip.antiAlias,
          color: cs.surfaceContainer,
          child: card(),
        ),
      ),
    );
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        color: cs.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(Corners.xl),
        border: Border.all(
          color: cs.primary.withValues(alpha: 0.45),
          width: 1.5,
        ),
      ),
    );
    void start() {
      setState(() => _dragging = course.id);
      HapticFeedback.mediumImpact();
    }

    void end(DraggableDetails d) {
      if (d.wasAccepted) return;
      setState(() {
        _preview = null;
        _dragging = null;
      });
    }

    final region = MouseRegion(
      cursor: _dragging == course.id
          ? SystemMouseCursors.grabbing
          : SystemMouseCursors.click,
      child: child,
    );
    return _mouseFirst
        ? Draggable<String>(
            data: course.id,
            feedback: feedback,
            childWhenDragging: placeholder,
            onDragStarted: start,
            onDragEnd: end,
            child: region,
          )
        : LongPressDraggable<String>(
            data: course.id,
            delay: const Duration(milliseconds: 200),
            feedback: feedback,
            childWhenDragging: placeholder,
            onDragStarted: start,
            onDragEnd: end,
            child: region,
          );
  }
}

/// A course in a row: its glyph, title, teachers and term, and progress.
class CourseRow extends StatefulWidget {
  const CourseRow({
    super.key,
    required this.course,
    required this.onTap,
    this.onMenu,
  });
  final Course course;
  final VoidCallback onTap;
  final void Function(Offset globalPos)? onMenu;
  @override
  State<CourseRow> createState() => CourseRowState();
}

class CourseRowState extends State<CourseRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.course;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final s = courseScheme(context, c);
    final teachers = c.teachers.isNotEmpty
        ? c.teachers.join(l10n.listSeparator)
        : c.teacher;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.medium1,
        curve: Motion.emphasized,
        decoration: BoxDecoration(
          color: _hover
              ? Color.alphaBlend(
                  s.primary.withValues(alpha: 0.06),
                  cs.surfaceContainer,
                )
              : cs.surfaceContainer,
          borderRadius: BorderRadius.circular(_hover ? Corners.xl : Corners.lg),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(Corners.lg),
            onTap: widget.onTap,
            onSecondaryTapUp: widget.onMenu == null
                ? null
                : (d) => widget.onMenu!(d.globalPosition),
            onLongPress: widget.onMenu == null
                ? null
                : () {
                    final box = context.findRenderObject() as RenderBox;
                    widget.onMenu!(
                      box.localToGlobal(box.size.center(Offset.zero)),
                    );
                  },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md),
              child: Row(
                children: [
                  CourseGlyph(course: c, size: 44, hover: _hover),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (c.pinned) ...[
                              Icon(
                                Icons.push_pin_rounded,
                                size: 14,
                                color: s.primary,
                              ),
                              const SizedBox(width: Space.xxs),
                            ],
                            Flexible(
                              child: Text(
                                c.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: tt.titleSmall,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          [
                            if (teachers.isNotEmpty) teachers,
                            c.termLabel,
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: Space.xs),
                        Row(
                          children: [
                            Expanded(
                              child: LinearProgressIndicator(
                                value: c.progress.clamp(0.0, 1.0),
                                color: s.primary,
                                backgroundColor: s.primaryContainer.withValues(
                                  alpha: 0.5,
                                ),
                                minHeight: 3,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            const SizedBox(width: Space.sm),
                            Text(
                              l10n.courseLectureCount(c.lectureTotal),
                              style: tt.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
