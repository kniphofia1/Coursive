import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';

class CourseHeader extends StatefulWidget {
  const CourseHeader({
    super.key,
    required this.course,
    required this.scheme,
    required this.lectures,
    required this.local,
    this.resume,
    this.resumeStarted = false,
    this.onResume,
  });
  final Course course;
  final ColorScheme scheme;
  final int lectures, local;
  final Lecture? resume;
  final bool resumeStarted;
  final VoidCallback? onResume;

  @override
  State<CourseHeader> createState() => _CourseHeaderState();
}

class _CourseHeaderState extends State<CourseHeader> with SingleTickerProviderStateMixin {
  // One full turn every 90 s: barely perceptible, gives the art a breathing quality.
  late final _spin = AnimationController(vsync: this, duration: const Duration(seconds: 90));
  bool _hover = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _spin.stop();
    } else if (!_spin.isAnimating) {
      _spin.repeat();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final course = widget.course;
    final scheme = widget.scheme;
    final tt = Theme.of(context).textTheme;
    final teachers = course.teachers.isNotEmpty ? course.teachers.join(l10n.listSeparator) : course.teacher;
    final compact = context.isCompact;
    final art = MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Hero(
        tag: 'art-${course.id}',
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Corners.xl),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _hover ? 1 : 0),
            duration: Motion.durationOf(context, Motion.long4),
            curve: Motion.emphasized,
            builder: (_, t, _) => AnimatedBuilder(
              animation: _spin,
              builder: (_, _) => CourseArt(course: course, t: t, spin: _spin.value),
            ),
          ),
        ),
      ),
    );
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          course.title,
          style: (compact ? tt.headlineSmall : tt.headlineMedium)?.copyWith(color: scheme.onSurface),
        ),
        if (course.alias.isNotEmpty)
          Text(course.rawTitle, style: tt.bodySmall?.copyWith(color: scheme.onSurfaceVariant)),
        const SizedBox(height: Space.sm),
        Text(
          [
            if (teachers.isNotEmpty) teachers,
            if (course.college.isNotEmpty) course.college,
            course.termLabel,
          ].join(' · '),
          style: tt.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: Space.lg),
        Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            _Pill(
              icon: Icons.play_lesson_outlined,
              text: l10n.courseStatLectures(widget.lectures),
              scheme: scheme,
            ),
            _Pill(
              icon: Icons.download_done_rounded,
              text: l10n.courseStatLocal(widget.local),
              scheme: scheme,
            ),
            _Pill(
              icon: Icons.trending_up_rounded,
              text: l10n.courseProgress((course.progress * 100).round()),
              scheme: scheme,
            ),
          ],
        ),
        if (widget.resume != null) ...[
          const SizedBox(height: Space.lg),
          FilledButton.icon(
            onPressed: widget.onResume,
            style: FilledButton.styleFrom(backgroundColor: scheme.primary, foregroundColor: scheme.onPrimary),
            icon: Icon(widget.resumeStarted ? Icons.play_circle_rounded : Icons.play_arrow_rounded),
            label: Text(
              '${widget.resumeStarted ? l10n.courseContinue : l10n.courseStart} · ${widget.resume!.date.isNotEmpty ? widget.resume!.date : widget.resume!.shortTitle}'
              '${widget.resumeStarted ? ' ${fmtClock(widget.resume!.positionMs)}' : ''}',
            ),
          ),
        ],
      ],
    );
    return Container(
      padding: const EdgeInsets.all(Space.sm),
      decoration: BoxDecoration(
        color: Color.alphaBlend(scheme.primary.withValues(alpha: 0.04), scheme.surfaceContainerLow),
        borderRadius: BorderRadius.circular(Corners.xlIncreased + Space.xs),
      ),
      child: compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: 150, child: art),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.md, Space.lg, Space.md, Space.md),
                  child: info,
                ),
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Align(alignment: Alignment.centerLeft, child: info),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 180),
                    child: SizedBox(width: 300, child: art),
                  ),
                ],
              ),
            ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text, required this.scheme});
  final IconData icon;
  final String text;
  final ColorScheme scheme;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: scheme.secondaryContainer,
      borderRadius: BorderRadius.circular(Corners.full),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: scheme.onSecondaryContainer),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.onSecondaryContainer),
          ),
        ),
      ],
    ),
  );
}
