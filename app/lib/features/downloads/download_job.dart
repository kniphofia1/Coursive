import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/open_path.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../../widgets/fold_chevron.dart';
import '../../widgets/selection.dart';
import '../player/player_page.dart';
import '../../l10n/l10n.dart';
import 'file_actions.dart';

class DownloadCourseHeading extends StatelessWidget {
  const DownloadCourseHeading({
    super.key,
    required this.courseId,
    required this.fallback,
    required this.bytes,
    this.lectures,
    this.open,
  });
  final String courseId, fallback;
  final int bytes;

  /// The lecture count, shown beside the size.
  final int? lectures;

  /// Whether the course's lectures show; null for a heading that never folds.
  final bool? open;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final course = context.select<AppState, Course?>((a) => a.course(courseId));
    return Row(
      children: [
        if (course != null) ...[
          CourseGlyph(course: course, size: 28),
          const SizedBox(width: Space.md),
        ],
        Expanded(
          child: Text(
            course?.title ?? fallback,
            style: tt.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Text(
          [if (lectures != null) l10n.courseLectureCount(lectures!), fmtBytes(bytes)].join(' · '),
          style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
        if (open != null) FoldChevron(open: open!),
      ],
    );
  }
}

/// Opens a lecture's folder in the system file manager.

class DownloadJobTile extends StatelessWidget {
  const DownloadJobTile({
    super.key,
    required this.job,
    this.selecting = false,
    this.picked = false,
    this.onPick,
  });
  final Job job;
  final bool selecting, picked;

  /// Toggles the job in the selection; null for jobs that can't be picked.
  final VoidCallback? onPick;

  IconData get _icon => switch (job.kind) {
    'video' => Icons.movie_outlined,
    'slides' => Icons.slideshow_outlined,
    'courseware' => Icons.attach_file_rounded,
    'parse' => Icons.document_scanner_outlined,
    'transcript' => Icons.subject_rounded,
    _ => Icons.download_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final app = context.read<AppState>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final course = context.select<AppState, Course?>(
      (a) => a.course(job.courseId),
    );
    final failed = job.state == 'failed';
    final done = job.state == 'done';
    final pickMode = selecting && onPick != null;
    final Widget lead = pickMode
        ? SelectionMark(key: const ValueKey('pick'), selected: picked)
        : Container(
            key: ValueKey(
              done
                  ? 'done'
                  : failed
                  ? 'failed'
                  : 'kind',
            ),
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: done
                  ? cs.tertiaryContainer
                  : failed
                  ? cs.errorContainer
                  : cs.secondaryContainer,
              borderRadius: BorderRadius.circular(Corners.md),
            ),
            child: Icon(
              done
                  ? Icons.download_done_rounded
                  : failed
                  ? Icons.error_outline_rounded
                  : _icon,
              color: done
                  ? cs.onTertiaryContainer
                  : failed
                  ? cs.onErrorContainer
                  : cs.onSecondaryContainer,
            ),
          );

    return Semantics(
      selected: pickMode ? picked : null,
      child: Card(
        color: picked
            ? cs.secondaryContainer
            : failed
            ? cs.errorContainer.withValues(alpha: 0.4)
            : cs.surfaceContainer,
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(Corners.md),
          // While picking, a tap only picks; finished jobs ignore it.
          onTap: selecting
              ? onPick
              : done && job.kind == 'video'
              ? () => Navigator.of(context, rootNavigator: true).push(
                  MaterialPageRoute(
                    builder: (_) => PlayerPage(lectureId: job.lectureId),
                  ),
                )
              : null,
          onLongPress: selecting ? null : onPick,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              Space.lg,
              Space.md,
              pickMode ? Space.lg : Space.sm,
              Space.md,
            ),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.short4),
                  child: lead,
                ),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        job.title,
                        style: tt.titleSmall,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        [
                          kindLabels[job.kind] ?? job.kind,
                          if (course != null) course.title,
                        ].join(' · '),
                        style: tt.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (job.active || job.state == 'paused') ...[
                        const SizedBox(height: Space.sm),
                        _JobProgress(job: job),
                      ] else if (failed) ...[
                        const SizedBox(height: Space.xs),
                        Text(
                          job.error,
                          style: tt.bodySmall?.copyWith(color: cs.error),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ] else if (done && job.error.isNotEmpty) ...[
                        // Follow-up work such as deleting the video can fail after the result is saved.
                        const SizedBox(height: Space.xs),
                        Text(
                          job.error,
                          style: tt.bodySmall?.copyWith(color: cs.tertiary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ] else if (done && job.totalBytes > 0)
                        Text(
                          fmtBytes(job.totalBytes),
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                if (!pickMode) ...[
                  const SizedBox(width: Space.sm),
                  if (job.state == 'running' || job.state == 'queued')
                    IconButton(
                      tooltip: l10n.commonPause,
                      onPressed: () => app.jobAction(job.id, 'pause'),
                      icon: const Icon(Icons.pause_rounded),
                    ),
                  if (job.state == 'paused')
                    IconButton(
                      tooltip: l10n.commonResume,
                      onPressed: () => app.jobAction(job.id, 'resume'),
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                  if (failed)
                    IconButton(
                      tooltip: l10n.commonRetry,
                      onPressed: () => app.jobAction(job.id, 'retry'),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  if (done && canOpenFolders)
                    IconButton(
                      tooltip: l10n.commonShowInFolder,
                      onPressed: () => revealLecture(context, job.lectureId),
                      icon: const Icon(Icons.folder_open_outlined),
                    ),
                  if (job.active || job.state == 'paused')
                    IconButton(
                      tooltip: l10n.commonCancel,
                      onPressed: () => app.jobAction(job.id, 'cancel'),
                      icon: const Icon(Icons.close_rounded),
                    )
                  else
                    MenuAnchor(
                      menuChildren: [
                        MenuItemButton(
                          leadingIcon: const Icon(
                            Icons.playlist_remove_rounded,
                          ),
                          onPressed: () => app.jobAction(job.id, 'remove'),
                          child: Text(l10n.downloadsRemoveRecordOnly),
                        ),
                        if (done)
                          MenuItemButton(
                            leadingIcon: Icon(
                              Icons.delete_forever_outlined,
                              color: cs.error,
                            ),
                            onPressed: () => confirmDeleteFiles(
                              context,
                              what: l10n.downloadsJobFiles(
                                job.title,
                                kindLabels[job.kind] ?? job.kind,
                                job.totalBytes > 0
                                    ? l10n.downloadsSizeSuffix(
                                        fmtBytes(job.totalBytes),
                                      )
                                    : '',
                              ),
                              run: () => app.removeJobFiles(job.id),
                            ),
                            child: Text(
                              l10n.downloadsDeleteRecordAndFiles,
                              style: TextStyle(color: cs.error),
                            ),
                          ),
                      ],
                      builder: (context, m, _) => IconButton(
                        tooltip: l10n.commonDelete,
                        onPressed: () => m.isOpen ? m.close() : m.open(),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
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

/// The bar and status line of an unfinished job. Only a running job is drawn
/// in the accent colour; waiting and paused jobs keep their progress on a
/// muted bar, and the bar only sweeps while daemon works without knowing the
/// size yet.
class _JobProgress extends StatelessWidget {
  const _JobProgress({required this.job});
  final Job job;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final running = job.state == 'running';
    final retryAt = job.state == 'queued' ? job.retryAt : null;
    final known = job.totalBytes > 0 || job.progress > 0;
    final percent = (job.progress * 100).floor();
    final (IconData icon, String label) = switch (job.state) {
      'running' => (
        Icons.arrow_downward_rounded,
        job.stage.isNotEmpty ? job.stage : l10n.downloadsStateRunning,
      ),
      'queued' when retryAt != null => (
        Icons.wifi_off_rounded,
        l10n.downloadsStateRetrying(fmtClockTime(retryAt)),
      ),
      'paused' => (Icons.pause_rounded, l10n.commonPaused),
      _ => (Icons.schedule_rounded, l10n.commonQueued),
    };
    final tone = running
        ? cs.primary
        : retryAt != null
        ? cs.error
        : cs.onSurfaceVariant;
    final details = [
      label,
      if (running && job.speed > 0) fmtSpeed(job.speed),
      if (job.totalBytes > 0)
        l10n.downloadsSizeProgress(
          fmtBytes(job.doneBytes),
          fmtBytes(job.totalBytes),
        ),
      if (running && job.conns > 1) l10n.downloadsConnections(job.conns),
    ];
    const figures = [FontFeature.tabularFigures()];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TweenAnimationBuilder<double>(
          tween: Tween(end: job.progress),
          duration: Motion.durationOf(context, Motion.medium2),
          builder: (_, v, _) => LinearProgressIndicator(
            value: running && !known ? null : v,
            color: running
                ? cs.primary
                : retryAt != null
                ? cs.error
                : cs.outline,
            backgroundColor: running ? null : cs.surfaceContainerHighest,
            stopIndicatorColor: running ? null : cs.outline,
            borderRadius: BorderRadius.circular(Corners.full),
            semanticsLabel: label,
            semanticsValue: known ? l10n.downloadsPercent(percent) : null,
          ),
        ),
        const SizedBox(height: Space.xs),
        Row(
          children: [
            Icon(icon, size: 14, color: tone),
            const SizedBox(width: Space.xs),
            Expanded(
              child: Text(
                details.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.labelSmall?.copyWith(
                  color: retryAt != null ? cs.error : cs.onSurfaceVariant,
                  fontFeatures: figures,
                ),
              ),
            ),
            if (known) ...[
              const SizedBox(width: Space.sm),
              Text(
                l10n.downloadsPercent(percent),
                style: tt.labelMedium?.copyWith(
                  color: tone,
                  fontFeatures: figures,
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
