import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../../widgets/horizontal_scroller.dart';
import '../player/player_page.dart';
import 'home_layout.dart';
import 'home_tile_frame.dart';

class HomeContinueTile extends StatefulWidget {
  const HomeContinueTile({super.key, required this.form});
  final TileForm form;
  @override
  State<HomeContinueTile> createState() => _ContinueTileState();
}

class _ContinueTileState extends State<HomeContinueTile> {
  List<Lecture>? _recent;
  int _request = 0;
  bool _started = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!context.watch<AppState>().previewing && !_started) {
      _started = true;
      _load();
    }
  }
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = context.read<AppState>().events.listen((e) {
      if (e['type'] == 'lecture_changed' || e['type'] == 'notes_changed') {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final request = ++_request;
    try {
      final r = jsonList(await context.read<AppState>().api.get('/api/recent'));
      if (!mounted || request != _request) return;
      setState(
        () => _recent = [
          for (final e in r) Lecture((e as Map).cast<String, dynamic>()),
        ],
      );
    } catch (_) {
      if (mounted && request == _request) setState(() => _recent ??= []);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final recent = _recent;
    final form = widget.form;
    final empty = HomeEmpty(
      icon: Icons.play_circle_outline_rounded,
      text: l10n.homeContinueEmpty,
      action: form == TileForm.small ? null : l10n.canvasMaterials,
      onAction: () => homeGo(Tabs.materials),
      dense: form.strip,
    );
    if (form == TileForm.small) {
      if (recent == null || recent.isEmpty) {
        return Material(
          color: cs.surfaceContainerLow,
          borderRadius: BorderRadius.circular(Corners.xl),
          child: recent == null
              ? null
              : Padding(padding: const EdgeInsets.all(Space.sm), child: empty),
        );
      }
      return _ContinueGlance(
        lecture: recent.first,
        course: app.course(recent.first.courseId),
      );
    }
    final hero = form == TileForm.hero;
    return HomeTileFrame(
      module: HomeModule.continueWatching,
      dense: form.strip,
      padding: form.strip
          ? const EdgeInsets.fromLTRB(Space.md, Space.sm, 0, Space.md)
          : EdgeInsets.fromLTRB(
              Space.lg,
              Space.md,
              hero ? Space.lg : 0,
              Space.lg,
            ),
      child: recent == null
          ? const SizedBox.shrink()
          : recent.isEmpty
          ? Padding(
              padding: const EdgeInsets.only(right: Space.lg),
              child: empty,
            )
          : hero
          ? LayoutBuilder(
              builder: (context, c) {
                const row = 68.0, gap = Space.sm;
                final rest = recent
                    .skip(1)
                    .take(((c.maxHeight + gap) / (row + gap)).floor())
                    .toList();
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _ContinueCard(
                        lecture: recent.first,
                        course: app.course(recent.first.courseId),
                        large: true,
                      ),
                    ),
                    if (rest.isNotEmpty) ...[
                      const SizedBox(width: Space.md),
                      Expanded(
                        flex: 2,
                        child: Column(
                          children: [
                            for (final (i, l) in rest.indexed) ...[
                              if (i > 0) const SizedBox(height: gap),
                              SizedBox(
                                height: row,
                                child: _ContinueRow(
                                  lecture: l,
                                  course: app.course(l.courseId),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                );
              },
            )
          : HorizontalScroller(
              builder: (controller) => ListView.separated(
                controller: controller,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.lg, Space.xs),
                itemCount: recent.length,
                separatorBuilder: (_, _) =>
                    SizedBox(width: form.strip ? Space.sm : Space.md),
                itemBuilder: (context, i) => SizedBox(
                  width: form.strip ? 272 : 232,
                  child: form.strip
                      ? _ContinueRow(
                          lecture: recent[i],
                          course: app.course(recent[i].courseId),
                        )
                      : _ContinueCard(
                          lecture: recent[i],
                          course: app.course(recent[i].courseId),
                        ),
                ),
              ),
            ),
    );
  }
}

void _play(BuildContext context, Lecture lecture) {
  final startInCanvas = context.read<UiPrefs>().lectureCanvas;
  final tile = context.findAncestorStateOfType<_ContinueTileState>();
  Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute(
      builder: (_) => PlayerPage(
        lectureId: lecture.id,
        startInCanvas: startInCanvas,
        onClosed: tile?._load,
      ),
    ),
  );
}

double _played(Lecture l) {
  final dur = l.durationS * 1000;
  return dur > 0 ? (l.positionMs / dur).clamp(0.0, 1.0) : 0.0;
}

/// A lecture's frame, or its course's art while it has none.
Widget _thumb(BuildContext context, Lecture lecture, Course? course) {
  final fallback = course == null
      ? ColoredBox(color: Theme.of(context).colorScheme.primaryContainer)
      : CourseArt(course: course, layout: 3);
  return lecture.thumb.isNotEmpty
      ? Image.network(
          lecture.thumb,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => fallback,
        )
      : fallback;
}

/// The play mark: a soft eight-pointed star in the course's colours.
class _PlayMark extends StatelessWidget {
  const _PlayMark({required this.scheme, this.size = 36});
  final ColorScheme scheme;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: ShapeDecoration(
      color: scheme.primaryContainer,
      shape: const StarBorder(
        points: 8,
        innerRadiusRatio: 0.86,
        pointRounding: 0.6,
        valleyRounding: 0.4,
      ),
    ),
    child: Icon(
      Icons.play_arrow_rounded,
      size: size * 0.6,
      color: scheme.onPrimaryContainer,
    ),
  );
}

/// The last lecture filling a small square, its progress along the foot.
class _ContinueGlance extends StatefulWidget {
  const _ContinueGlance({required this.lecture, required this.course});
  final Lecture lecture;
  final Course? course;
  @override
  State<_ContinueGlance> createState() => _ContinueGlanceState();
}

class _ContinueGlanceState extends State<_ContinueGlance> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final lecture = widget.lecture, course = widget.course;
    final scheme = course == null ? cs : courseScheme(context, course);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        borderRadius: BorderRadius.circular(Corners.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _play(context, lecture),
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedScale(
                scale: _hover ? 1.06 : 1,
                duration: Motion.durationOf(context, Motion.medium4),
                curve: Motion.emphasized,
                child: _thumb(context, lecture, course),
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.black12, Colors.black87],
                  ),
                ),
              ),
              Positioned(
                left: Space.md,
                top: Space.md,
                child: AnimatedScale(
                  scale: _hover ? 1.12 : 1,
                  duration: Motion.durationOf(context, Motion.medium2),
                  curve: Motion.emphasized,
                  child: _PlayMark(scheme: scheme, size: 40),
                ),
              ),
              Positioned(
                left: Space.md,
                right: Space.md,
                bottom: Space.md,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      lecture.shortTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    LinearProgressIndicator(
                      value: _played(lecture),
                      minHeight: 4,
                      color: scheme.primaryContainer,
                      backgroundColor: Colors.white24,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A lecture in a row: its frame, then its title, course and progress.
class _ContinueRow extends StatelessWidget {
  const _ContinueRow({required this.lecture, required this.course});
  final Lecture lecture;
  final Course? course;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final scheme = course == null ? cs : courseScheme(context, course!);
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(Corners.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _play(context, lecture),
        child: Padding(
          padding: const EdgeInsets.all(Space.sm),
          child: Row(
            children: [
              AspectRatio(
                aspectRatio: 16 / 10,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Corners.md),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _thumb(context, lecture, course),
                      Center(child: _PlayMark(scheme: scheme, size: 26)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      lecture.shortTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall,
                    ),
                    Text(
                      course?.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    LinearProgressIndicator(
                      value: _played(lecture),
                      minHeight: Space.xs,
                      color: scheme.primary,
                      backgroundColor: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Space.xs),
            ],
          ),
        ),
      ),
    );
  }
}

class _ContinueCard extends StatefulWidget {
  const _ContinueCard({
    required this.lecture,
    required this.course,
    this.large = false,
  });
  final Lecture lecture;
  final Course? course;

  /// The lead card on a hero tile: a larger play mark and title.
  final bool large;
  @override
  State<_ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<_ContinueCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final lecture = widget.lecture, course = widget.course;
    final dur = lecture.durationS * 1000;
    final scheme = course == null ? cs : courseScheme(context, course);
    final large = widget.large;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(large ? Corners.xl : Corners.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _play(context, lecture),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedScale(
                      scale: _hover ? 1.05 : 1,
                      duration: Motion.durationOf(context, Motion.medium4),
                      curve: Motion.emphasized,
                      child: _thumb(context, lecture, course),
                    ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.center,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black54, Colors.black87],
                          stops: [0, .48, 1],
                        ),
                      ),
                    ),
                    Positioned(
                      left: large ? Space.md : Space.sm,
                      bottom: large ? Space.md : Space.sm,
                      child: AnimatedScale(
                        scale: _hover ? 1.12 : 1,
                        duration: Motion.durationOf(context, Motion.medium2),
                        curve: Motion.emphasized,
                        child: Row(
                          children: [
                            _PlayMark(scheme: scheme, size: large ? 48 : 36),
                            if (large) ...[
                              const SizedBox(width: Space.sm),
                              Text(
                                l10n.homeResume,
                                style: tt.titleSmall?.copyWith(
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    Positioned(
                      right: Space.sm,
                      bottom: large ? Space.md : Space.sm,
                      child: Text(
                        '${fmtClock(lecture.positionMs)} / ${fmtClock(dur)}',
                        style: tt.labelSmall?.copyWith(
                          color: Colors.white,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              LinearProgressIndicator(
                value: _played(lecture),
                minHeight: Space.xs,
                color: scheme.primary,
                backgroundColor: scheme.primaryContainer,
                borderRadius: BorderRadius.zero,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.md,
                  Space.sm,
                  Space.md,
                  Space.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      lecture.shortTitle,
                      style: large ? tt.titleMedium : tt.titleSmall,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      course?.title ?? '',
                      style: tt.labelMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What is due next: the next item on a small square, a row of them on a
/// strip, a list on taller tiles.
