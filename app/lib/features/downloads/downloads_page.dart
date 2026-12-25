import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../theme/tokens.dart';
import '../../widgets/report_screen.dart';
import '../../widgets/selection.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';
import 'download_job.dart';
import 'local_downloads.dart';
export 'file_actions.dart' show confirmDeleteFiles, revealLecture;

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key});
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  int _view = 0; // 0 tasks, 1 local files

  /// Selection mode: long-press a job or use 选择任务; the toolbar then acts
  /// on the picked jobs only.
  bool _selecting = false;
  final _picked = <String>{};

  static bool _pickable(Job j) =>
      j.active || j.state == 'paused' || j.state == 'failed';

  void _toggle(Job j) => setState(() {
    _selecting = true;
    if (!_picked.remove(j.id)) _picked.add(j.id);
  });

  void _endSelection() => setState(() {
    _selecting = false;
    _picked.clear();
  });

  Future<void> _clearFinished() async {
    final app = context.read<AppState>();
    var files = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          icon: const Icon(Icons.cleaning_services_outlined),
          title: Text(l10n.downloadsClearTitle),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.downloadsClearBody),
              const SizedBox(height: Space.md),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: files,
                onChanged: (v) => set(() => files = v ?? false),
                title: Text(l10n.downloadsClearAlsoFiles),
                subtitle: Text(l10n.downloadsClearAlsoFilesHint),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              style: files
                  ? FilledButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError,
                    )
                  : null,
              onPressed: () => Navigator.pop(context, true),
              child: Text(
                files
                    ? l10n.downloadsClearAndDelete
                    : l10n.downloadsClearRecords,
              ),
            ),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      final freed = await app.clearFinished(files: files);
      if (mounted) {
        showToast(
          context,
          files
              ? l10n.downloadsClearedFreed(fmtBytes(freed))
              : l10n.downloadsCleared,
        );
      }
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final compact = context.isCompact;
    final pad = compact ? Space.lg : Space.xl;
    final jobs = app.sortedJobs;
    final active = jobs.where((j) => j.active || j.state == 'paused').toList();
    final failed = jobs.where((j) => j.state == 'failed').toList();
    final done = jobs
        .where((j) => j.state == 'done' || j.state == 'canceled')
        .toList();
    final speed = jobs
        .where((j) => j.state == 'running')
        .fold<int>(0, (s, j) => s + j.speed);
    final running = jobs.where((j) => j.state == 'running').length;
    final pausable = jobs.where((j) => j.active).length;
    final paused = jobs.where((j) => j.state == 'paused').length;
    final pickable = jobs.where(_pickable).toList();
    _picked.retainAll({for (final j in pickable) j.id});
    final selecting = _selecting && _view == 0 && pickable.isNotEmpty;
    final picked = [
      for (final j in pickable)
        if (_picked.contains(j.id)) j,
    ];

    final header = SliverToBoxAdapter(
      child: ContentWidth(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            pad,
            compact ? Space.xl : Space.xxl,
            pad,
            Space.md,
          ),
          // Full width, so the header shares the list's leading edge.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.spaceJobs, style: context.pageTitleStyle),
              const SizedBox(height: Space.xs),
              AnimatedSwitcher(
                duration: Motion.durationOf(context, Motion.short4),
                layoutBuilder: (current, previous) => Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [...previous, ?current],
                ),
                child: Text(
                  key: ValueKey(running > 0),
                  running > 0
                      ? l10n.downloadsRunningSummary(running, fmtSpeed(speed))
                      : pausable > 0
                      ? l10n.downloadsWaiting(pausable)
                      : paused > 0
                      ? l10n.downloadsPausedSummary(paused)
                      : l10n.downloadsNoneRunning,
                  style: tt.bodyLarge?.copyWith(
                    color: running > 0 ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: Space.lg),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: 0,
                        icon: const Icon(Icons.downloading_rounded),
                        // Counts what still needs the learner: running,
                        // waiting, paused or failed jobs.
                        label: Text(
                          active.length + failed.length == 0
                              ? l10n.commonTasks
                              : l10n.commonTasksCount(
                                  active.length + failed.length,
                                ),
                        ),
                      ),
                      ButtonSegment(
                        value: 1,
                        icon: Icon(Icons.inventory_2_outlined),
                        label: Text(l10n.commonDownloaded),
                      ),
                    ],
                    selected: {_view},
                    onSelectionChanged: (v) => setState(() => _view = v.first),
                  ),
                  if (_view == 0 && pickable.isNotEmpty && !selecting)
                    SelectionStartButton(
                      onPressed: () => setState(() => _selecting = true),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    return ReportScreen(
      value: {
        'screen': l10n.screenDownloads,
        'view': _view == 0 ? l10n.commonTasks : l10n.commonDownloaded,
      },
      child: _view == 1
          ? DownloadLocalView(header: header, pad: pad)
          : CustomScrollView(
              slivers: [
                header,
                if (selecting)
                  PinnedHeaderSliver(
                    child: ContentWidth(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          pad - Space.xs,
                          Space.xs,
                          pad - Space.xs,
                          Space.sm,
                        ),
                        child: SelectionBar(
                          count: picked.length,
                          allSelected: picked.length == pickable.length,
                          onClose: _endSelection,
                          onToggleAll: () => setState(
                            () => picked.length == pickable.length
                                ? _picked.clear()
                                : _picked.addAll(pickable.map((j) => j.id)),
                          ),
                          actions: [
                            SelectionAction(
                              icon: Icons.pause_rounded,
                              label: l10n.commonPause,
                              onPressed: picked.any((j) => j.active)
                                  ? () => _bulkPicked('pause', picked)
                                  : null,
                            ),
                            SelectionAction(
                              icon: Icons.play_arrow_rounded,
                              label: l10n.commonResume,
                              onPressed: picked.any((j) => j.state == 'paused')
                                  ? () => _bulkPicked('resume', picked)
                                  : null,
                            ),
                            if (failed.isNotEmpty)
                              SelectionAction(
                                icon: Icons.refresh_rounded,
                                label: l10n.commonRetry,
                                onPressed:
                                    picked.any((j) => j.state == 'failed')
                                    ? () => _bulkPicked('retry', picked)
                                    : null,
                              ),
                            SelectionAction(
                              icon: Icons.stop_circle_outlined,
                              label: l10n.downloadsCancelConfirm,
                              destructive: true,
                              onPressed:
                                  picked.any(
                                    (j) => j.active || j.state == 'paused',
                                  )
                                  ? () => _bulkPicked('cancel', picked)
                                  : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (jobs.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyState(
                      icon: Icons.download_rounded,
                      title: l10n.downloadsEmpty,
                      body: l10n.downloadsEmptyBody,
                    ),
                  ),
                ..._section(
                  context,
                  l10n.downloadsSectionActive,
                  active,
                  pad,
                  selecting: selecting,
                  actions: [
                    TextButton.icon(
                      onPressed: pausable > 0 ? () => _bulk('pause') : null,
                      icon: const Icon(Icons.pause_rounded, size: 18),
                      label: Text(l10n.downloadsPauseAll),
                    ),
                    TextButton.icon(
                      onPressed: paused > 0 ? () => _bulk('resume') : null,
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: Text(l10n.downloadsResumeAll),
                    ),
                  ],
                ),
                ..._section(
                  context,
                  l10n.commonFailed,
                  failed,
                  pad,
                  selecting: selecting,
                  actions: [
                    TextButton.icon(
                      onPressed: () => _bulk('retry'),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(l10n.downloadsRetryAll),
                    ),
                  ],
                ),
                ..._section(
                  context,
                  l10n.commonDone,
                  done,
                  pad,
                  selecting: selecting,
                  actions: [
                    TextButton.icon(
                      onPressed: _clearFinished,
                      icon: const Icon(
                        Icons.cleaning_services_outlined,
                        size: 18,
                      ),
                      label: Text(l10n.downloadsClearDone),
                    ),
                  ],
                ),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: Space.huge + MediaQuery.paddingOf(context).bottom,
                  ),
                ),
              ],
            ),
    );
  }

  Future<void> _bulk(String action, {List<String>? ids}) async {
    final app = context.read<AppState>();
    try {
      final n = await app.bulkJobs(action, ids: ids);
      final verb = {
        'pause': l10n.commonPaused,
        'resume': l10n.downloadsResumed,
        'retry': l10n.downloadsRetried,
        'cancel': l10n.commonCancelled,
      }[action]!;
      if (mounted && n > 0) {
        showToast(
          context,
          l10n.downloadsBulkDone(verb, n),
          kind: ToastKind.success,
        );
      }
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  /// Runs a toolbar action on the picked jobs it applies to.
  Future<void> _bulkPicked(String action, List<Job> picked) async {
    final ids = [
      for (final j in picked)
        if (switch (action) {
          'pause' => j.active,
          'resume' => j.state == 'paused',
          'retry' => j.state == 'failed',
          _ => j.active || j.state == 'paused',
        })
          j.id,
    ];
    if (ids.isEmpty) return;
    if (action == 'cancel') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          icon: const Icon(Icons.stop_circle_outlined),
          title: Text(l10n.downloadsCancelTitle(ids.length)),
          content: Text(l10n.downloadsCancelBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.downloadsKeep),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.downloadsCancelConfirm),
            ),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _bulk(action, ids: ids);
    if (mounted) _endSelection();
  }

  List<Widget> _section(
    BuildContext context,
    String title,
    List<Job> list,
    double pad, {
    required bool selecting,
    List<Widget> actions = const [],
  }) {
    if (list.isEmpty) return const [];
    final cs = Theme.of(context).colorScheme;
    return [
      SliverToBoxAdapter(
        child: ContentWidth(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              pad,
              Space.lg,
              pad - Space.sm,
              Space.xs,
            ),
            child: SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Space.sm),
                    child: Text(
                      '$title · ${list.length}',
                      style: Theme.of(context).textTheme.titleSmall
                          ?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
                  // The toolbar takes over while picking jobs.
                  if (!selecting) Wrap(children: actions),
                ],
              ),
            ),
          ),
        ),
      ),
      SliverList.builder(
        itemCount: list.length,
        itemBuilder: (context, i) {
          final j = list[i];
          return ContentWidth(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: pad, vertical: 2),
              child: DownloadJobTile(
                key: ValueKey(j.id),
                job: j,
                selecting: selecting,
                picked: _picked.contains(j.id),
                onPick: _pickable(j) ? () => _toggle(j) : null,
              ),
            ),
          );
        },
      ),
    ];
  }
}

/// Confirms and deletes local files; shows the freed space.
