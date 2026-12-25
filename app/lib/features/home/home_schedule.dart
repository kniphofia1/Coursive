import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import '../schedule/schedule_kind.dart';
import '../schedule/schedule_store.dart';
import '../schedule/schedule_widgets.dart';
import 'home_layout.dart';
import 'home_tile_frame.dart';

class HomeUpNextTile extends StatelessWidget {
  const HomeUpNextTile({super.key, required this.form});
  final TileForm form;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ScheduleStore>();
    final app = context.read<AppState>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final items = store.upcoming();
    String detail(ScheduleItem it) => [
      fmtCountdown(it),
      if (it.courseTitle.isNotEmpty)
        it.courseTitle
      else
        app.course(it.courseId)?.title ?? '',
    ].where((s) => s.isNotEmpty).join(' · ');
    if (form == TileForm.small) {
      if (items.isEmpty) {
        return HomeGlance(
          icon: Icons.event_available_outlined,
          value: '0',
          label: l10n.homeUpNextEmpty,
          onTap: () => homeGo(Tabs.schedule),
        );
      }
      final it = items.first;
      final style = KindStyle.of(context, it.kind);
      return Material(
        color: Color.alphaBlend(
          style.container.withValues(alpha: 0.4),
          cs.surfaceContainerLow,
        ),
        borderRadius: BorderRadius.circular(Corners.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDay(context, it.day),
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DateLeaf(date: it.day, style: style, size: 44),
                    const Spacer(),
                    if (items.length > 1)
                      HomePill(
                        text: '+${items.length - 1}',
                        color: style.container,
                        onColor: style.onContainer,
                      ),
                  ],
                ),
                const Spacer(),
                Text(
                  it.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.titleSmall,
                ),
                Text(
                  fmtCountdown(it),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(
                    color: it.overdue ? cs.error : style.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return HomeTileFrame(
      module: HomeModule.upNext,
      dense: form.strip,
      action: HomeLink(
        label: l10n.commonSchedule,
        onTap: () => homeGo(Tabs.schedule),
      ),
      child: items.isEmpty
          ? HomeEmpty(
              icon: Icons.event_available_outlined,
              text: l10n.homeUpNextEmpty,
              dense: form.strip,
            )
          : form.strip
          ? LayoutBuilder(
              builder: (context, c) {
                const gap = Space.sm;
                final n = math.max(
                  1,
                  ((c.maxWidth + gap) / (176 + gap)).floor(),
                );
                return Row(
                  children: [
                    for (final (i, it) in items.take(n).indexed) ...[
                      if (i > 0) const SizedBox(width: gap),
                      Expanded(
                        child: Material(
                          color: cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(Corners.lg),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => _openDay(context, it.day),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: Space.sm,
                              ),
                              child: Row(
                                children: [
                                  DateLeaf(
                                    date: it.day,
                                    style: KindStyle.of(context, it.kind),
                                    size: 40,
                                  ),
                                  const SizedBox(width: Space.sm),
                                  Expanded(
                                    child: Column(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          it.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: tt.titleSmall,
                                        ),
                                        Text(
                                          detail(it),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: tt.bodySmall?.copyWith(
                                            color: it.overdue
                                                ? cs.error
                                                : cs.onSurfaceVariant,
                                          ),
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
                    ],
                    // Fewer items than places: keep each at its width.
                    for (var i = items.length; i < n; i++) ...[
                      const SizedBox(width: gap),
                      const Spacer(),
                    ],
                  ],
                );
              },
            )
          : LayoutBuilder(
              builder: (context, c) {
                const row = 56.0;
                final n = math.max(1, (c.maxHeight / row).floor());
                return Column(
                  children: [
                    for (final it in items.take(n))
                      SizedBox(
                        height: row,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(Corners.md),
                          onTap: () => _openDay(context, it.day),
                          child: Row(
                            children: [
                              DateLeaf(
                                date: it.day,
                                style: KindStyle.of(context, it.kind),
                                size: 40,
                              ),
                              const SizedBox(width: Space.md),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      it.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: tt.titleSmall,
                                    ),
                                    Text(
                                      [
                                        fmtCountdown(it),
                                        if (it.courseTitle.isNotEmpty)
                                          it.courseTitle
                                        else
                                          app.course(it.courseId)?.title ?? '',
                                      ].where((s) => s.isNotEmpty).join(' · '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: tt.bodySmall?.copyWith(
                                        color: it.overdue
                                            ? cs.error
                                            : cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

void _openDay(BuildContext context, DateTime? day) {
  context.read<ScheduleFocus>().value = day;
  homeGo(Tabs.schedule);
}

IconData _kindIcon(String k) => switch (k) {
  'video' => Icons.movie_outlined,
  'slides' => Icons.slideshow_outlined,
  'courseware' => Icons.attach_file_rounded,
  'transcript' => Icons.subject_rounded,
  'parse' => Icons.document_scanner_outlined,
  _ => Icons.download_outlined,
};

/// Downloads in progress: a count with a ring on the smallest tile, the
/// jobs themselves on larger ones.
class HomeDownloadsTile extends StatelessWidget {
  const HomeDownloadsTile({super.key, required this.form});
  final TileForm form;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final active = app.sortedJobs.where((j) => j.active).toList();
    final busy = active.isNotEmpty;
    final progress = busy
        ? active.fold(0.0, (s, j) => s + j.progress) / active.length
        : 0.0;
    final bg = busy ? cs.secondaryContainer : cs.surfaceContainerLow;
    final fg = busy ? cs.onSecondaryContainer : cs.onSurfaceVariant;
    if (form == TileForm.small) {
      return Material(
        color: bg,
        borderRadius: BorderRadius.circular(Corners.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => homeGo(Tabs.downloads),
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 52,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      TweenAnimationBuilder<double>(
                        tween: Tween(end: progress),
                        duration: Motion.long2,
                        curve: Motion.emphasized,
                        builder: (_, v, _) => CircularProgressIndicator(
                          value: busy ? v : 0,
                          strokeWidth: 5,
                          strokeCap: StrokeCap.round,
                          color: cs.primary,
                          backgroundColor: busy
                              ? cs.surface.withValues(alpha: 0.5)
                              : cs.surfaceContainerHighest,
                        ),
                      ),
                      Icon(
                        busy
                            ? Icons.downloading_rounded
                            : Icons.download_done_rounded,
                        color: fg,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${active.length}',
                        style: tt.headlineMedium?.copyWith(
                          color: fg,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      Text(
                        busy
                            ? l10n.homeDownloadsActive
                            : l10n.homeDownloadsIdle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelMedium?.copyWith(color: fg),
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
    return HomeTileFrame(
      module: HomeModule.downloads,
      dense: form.strip,
      color: bg,
      action: HomeLink(
        label: l10n.commonAll,
        onTap: () => homeGo(Tabs.downloads),
      ),
      child: !busy
          ? HomeEmpty(
              icon: Icons.download_done_rounded,
              text: l10n.homeDownloadsIdle,
              dense: form.strip,
            )
          : LayoutBuilder(
              builder: (context, c) {
                const row = 52.0;
                final n = math.max(1, (c.maxHeight / row).floor());
                return Column(
                  children: [
                    for (final j in active.take(n))
                      SizedBox(
                        height: row,
                        child: Row(
                          children: [
                            Icon(_kindIcon(j.kind), color: fg, size: 20),
                            const SizedBox(width: Space.md),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    j.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tt.titleSmall?.copyWith(color: fg),
                                  ),
                                  const SizedBox(height: Space.xs),
                                  JobProgressLine(job: j),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
              },
            ),
    );
  }
}

/// Shortcuts: a new canvas, files to start one from, the assistant and the
/// schedule — icons in a square on a small tile, labelled in a row on a
/// strip, side by side with their labels on a banner.
