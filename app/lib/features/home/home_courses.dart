import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../../widgets/horizontal_scroller.dart';
import '../courses/course_page.dart';
import 'home_layout.dart';
import 'home_tile_frame.dart';

class HomeCoursesTile extends StatelessWidget {
  const HomeCoursesTile({super.key, required this.form});
  final TileForm form;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final latest = app.courses.isEmpty
        ? ''
        : app.courses
              .map((c) => c.term)
              .reduce((a, b) => a.compareTo(b) > 0 ? a : b);
    final courses =
        app.courses.where((c) => c.term == latest && !c.hidden).toList()
          ..sort((a, b) => b.lastLearnAt.compareTo(a.lastLearnAt));
    final title = latest.isEmpty ? l10n.commonCourses : l10n.homeModuleCourses;
    if (form == TileForm.small) {
      return Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(Corners.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => homeGo(Tabs.courses),
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 40,
                  child: courses.isEmpty
                      ? const HomeMark(icon: Icons.school_outlined, size: 40)
                      : Stack(
                          children: [
                            // The latest courses' glyphs, fanned out.
                            for (final (i, c)
                                in courses.take(3).toList().reversed.indexed)
                              Positioned(
                                left:
                                    (math.min(courses.length, 3) - 1 - i) *
                                    24.0,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: cs.surfaceContainerLow,
                                      width: 2,
                                    ),
                                  ),
                                  child: CourseGlyph(course: c, size: 36),
                                ),
                              ),
                          ],
                        ),
                ),
                const Spacer(),
                Text(
                  '${courses.length}',
                  style: tt.headlineMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final scrolls = form.strip || form == TileForm.hero;
    return HomeTileFrame(
      module: HomeModule.courses,
      title: title,
      dense: form.strip,
      padding: !scrolls
          ? null
          : form.strip
          ? const EdgeInsets.fromLTRB(Space.md, Space.sm, 0, Space.md)
          : const EdgeInsets.fromLTRB(Space.lg, Space.md, 0, Space.lg),
      action: HomeLink(
        label: l10n.commonAll,
        onTap: () => homeGo(Tabs.courses),
      ),
      child: courses.isEmpty
          ? HomeEmpty(
              icon: Icons.school_outlined,
              text: l10n.homeCoursesEmpty,
              dense: form.strip,
            )
          : scrolls
          ? LayoutBuilder(
              builder: (context, c) => HorizontalScroller(
                builder: (controller) => ListView.separated(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.only(right: Space.lg),
                  itemCount: courses.length,
                  separatorBuilder: (_, _) =>
                      SizedBox(width: form.strip ? Space.sm : Space.md),
                  itemBuilder: (context, i) => form.strip
                      ? SizedBox(
                          width: 212,
                          child: _CourseRow(course: courses[i]),
                        )
                      : SizedBox(
                          width: i == 0
                              ? math.min(520.0, c.maxWidth * 0.46)
                              : 236,
                          child: _CourseBanner(
                            course: courses[i],
                            lead: i == 0,
                          ),
                        ),
                ),
              ),
            )
          : LayoutBuilder(
              builder: (context, c) {
                final cols = math.max(1, (c.maxWidth / 220).floor());
                const row = 56.0, gap = Space.sm;
                final rows = math.max(
                  1,
                  ((c.maxHeight + gap) / (row + gap)).floor(),
                );
                final w = (c.maxWidth - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: gap,
                  children: [
                    for (final course in courses.take(cols * rows))
                      SizedBox(
                        width: w,
                        height: row,
                        child: _CourseRow(course: course),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

void _openCourse(BuildContext context, Course course) => Navigator.of(context)
    .push(MaterialPageRoute(builder: (_) => CoursePage(courseId: course.id)));

/// A course in a row: its glyph, title and teacher.
class _CourseRow extends StatelessWidget {
  const _CourseRow({required this.course});
  final Course course;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(Corners.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openCourse(context, course),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              CourseGlyph(course: course, size: 32),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      course.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall,
                    ),
                    Text(
                      course.teacher.isNotEmpty
                          ? course.teacher
                          : course.termLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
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

/// A course as a banner of its generative art, which stirs under the
/// pointer. The [lead] one is wide, its art beside a larger title.
class _CourseBanner extends StatefulWidget {
  const _CourseBanner({required this.course, this.lead = false});
  final Course course;
  final bool lead;
  @override
  State<_CourseBanner> createState() => _CourseBannerState();
}

class _CourseBannerState extends State<_CourseBanner> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final c = widget.course;
    final s = courseScheme(context, c);
    final lead = widget.lead;
    final art = ClipRRect(
      borderRadius: BorderRadius.circular(Corners.lg),
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: _hover ? 1 : 0),
        duration: Motion.long4,
        curve: Motion.emphasized,
        builder: (_, t, _) => CourseArt(course: c, t: t),
      ),
    );
    final info = Column(
      mainAxisAlignment: lead ? MainAxisAlignment.end : MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (lead) ...[
          CourseGlyph(course: c, size: 40, hover: _hover),
          const Spacer(),
        ],
        Text(
          c.title,
          maxLines: lead ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: (lead ? tt.headlineSmall : tt.titleSmall)?.copyWith(
            fontWeight: lead ? null : FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          [if (c.teacher.isNotEmpty) c.teacher, c.termLabel].join(' · '),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
        SizedBox(height: lead ? Space.md : Space.sm),
        Row(
          children: [
            Expanded(
              child: LinearProgressIndicator(
                value: c.progress.clamp(0.0, 1.0),
                color: s.primary,
                backgroundColor: s.primaryContainer.withValues(alpha: 0.5),
                minHeight: 4,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            const SizedBox(width: Space.sm),
            Text(
              l10n.courseLectureCount(c.lectureTotal),
              style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ],
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.medium2,
        curve: Motion.emphasized,
        decoration: BoxDecoration(
          color: _hover
              ? Color.alphaBlend(
                  s.primary.withValues(alpha: 0.08),
                  cs.surfaceContainerHigh,
                )
              : cs.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(
            _hover ? Corners.xl : Corners.lgIncreased,
          ),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(Corners.lgIncreased),
            onTap: () => _openCourse(context, c),
            child: Padding(
              padding: const EdgeInsets.all(Space.xs + 2),
              child: lead
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: art),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(
                              Space.lg,
                              Space.sm,
                              Space.md,
                              Space.sm,
                            ),
                            child: info,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: art),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            Space.sm,
                            Space.sm,
                            Space.sm,
                            Space.xs,
                          ),
                          child: info,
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
