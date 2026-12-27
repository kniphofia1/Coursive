import '../../core/api.dart' show errorText;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../theme/tokens.dart';
import '../../widgets/selection.dart';
import '../../widgets/states.dart';
import 'assistant_controller.dart';
import 'assistant_presentation.dart';
import 'task_inbox.dart';
import '../../l10n/l10n.dart';
import 'task_editor.dart';

export 'task_editor.dart' show TaskApi, TaskTemplate, kTaskTemplates, fmtWhen, fmtSchedule, isWorkdays, showTaskEditor;

// Scheduled assistant tasks (docs/specs/0003-scheduled-agent-tasks.md).

TaskApi _api(BuildContext context) {
  final api = context.read<AppState>().api;
  return (method, path, [body]) {
    final u = Uri.parse(path);
    return switch (method) {
      'GET' => api.get(u.path, u.queryParameters),
      'POST' => api.post(path, body),
      'PUT' => api.put(path, body ?? const {}),
      _ => api.delete(path),
    };
  };
}

/// Status label and icon of a run; colors come from the theme.
(String, IconData, bool) runStatus(String s) => switch (s) {
      'ok' => (l10n.commonFinished, Icons.check_circle_outline_rounded, false),
      'error' => (l10n.commonFailed, Icons.error_outline_rounded, true),
      'budget' => (l10n.runCostLimit, Icons.money_off_rounded, true),
      'aborted' => (l10n.runAborted, Icons.stop_circle_outlined, false),
      'skipped' => (l10n.runMissed, Icons.skip_next_outlined, false),
      _ => (s, Icons.circle_outlined, false),
    };

/// Opens the conversation of a run over the current screen.
Future<void> openRunConversation(BuildContext context, String sessionId) async {
  final a = context.read<AssistantController>();
  if (a.busy) {
    showToast(context, l10n.tasksBusy, kind: ToastKind.warning);
    return;
  }
  await a.openSession(sessionId);
  if (context.mounted) await showAssistantSheet(context);
}

DateTime? _at(Object? ms) => ms is num ? DateTime.fromMillisecondsSinceEpoch(ms.toInt()) : null;

List<Map<String, dynamic>> _maps(Object? v) => [for (final x in (v as List? ?? const [])) (x as Map).cast<String, dynamic>()];

/// "今天", "昨天", "10月12日 周一" — day headers of the run history.
String _dayLabel(DateTime t, DateTime now) {
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  return switch (days) {
    0 => l10n.commonToday,
    1 => l10n.commonYesterday,
    _ => l10n.dateMonthDayWeek(t.month, t.day, weekdayNames[t.weekday - 1]),
  };
}

/// The 定时 tab: tasks beside the selected task's detail on wide windows,
/// a list with pushed detail pages otherwise, and runs of every task.
class TasksPage extends StatefulWidget {
  const TasksPage({super.key, this.api, this.now});
  final TaskApi? api;
  final DateTime Function()? now;
  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage> {
  List<Map<String, dynamic>>? _tasks;
  List<Map<String, dynamic>> _runs = [];
  Object? _error;
  int _view = 0; // 0 tasks, 1 run history
  String? _selected;
  String _filter = 'all';
  StreamSubscription? _sub;
  final _pick = SelectionController();

  TaskApi get _call => widget.api ?? _api(context);

  @override
  void initState() {
    super.initState();
    _pick.addListener(() => setState(() {}));
    _load();
    if (widget.api == null) {
      _sub = context.read<AppState>().events.listen((e) {
        if (e['type'] == 'agent_task') _load();
      });
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _pick.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await Future.wait([_call('GET', '/agent/tasks'), _call('GET', '/agent/tasks/runs?limit=200')]);
      if (!mounted) return;
      setState(() {
        _tasks = _maps(r[0]);
        _runs = _maps(r[1]);
        _error = null;
        if (!_tasks!.any((t) => t['id'] == _selected)) _selected = null;
      });
      _pick.retain(_tasks!.map((t) => '${t['id']}'));
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _edit([Map<String, dynamic>? template]) async {
    final saved = await showTaskEditor(context, template: template, api: _call);
    if (saved == null) return;
    setState(() {
      _view = 0;
      _selected = '${saved['id']}';
    });
    _load();
  }

  Future<void> _toggle(Map<String, dynamic> t, bool on) async {
    try {
      await _call('PUT', '/agent/tasks/${t['id']}', {'enabled': on});
      _load();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  /// Enables, pauses or deletes the picked tasks.
  Future<void> _bulk(String action) async {
    final picked = [for (final t in _tasks ?? const <Map<String, dynamic>>[]) if (_pick.contains('${t['id']}')) t];
    final targets = switch (action) {
      'enable' => picked.where((t) => t['enabled'] != true),
      'pause' => picked.where((t) => t['enabled'] == true),
      _ => picked,
    }.map((t) => '${t['id']}').toList();
    if (targets.isEmpty) return;
    if (action == 'delete' && !await confirmBulkDelete(context, targets.length, l10n.tasksBulkDeleteBody)) return;
    final r = await runForEach(targets, (id) async {
      if (action == 'delete') {
        await _call('DELETE', '/agent/tasks/$id');
      } else {
        await _call('PUT', '/agent/tasks/$id', {'enabled': action == 'enable'});
      }
    });
    if (!mounted) return;
    _pick.end();
    showBulkResult(context, switch (action) {
      'enable' => l10n.commonEnabled,
      'pause' => l10n.commonPaused,
      _ => l10n.commonDeleted,
    }, r);
    _load();
  }

  Widget _row(Map<String, dynamic> t, DateTime now, {required bool card, Map<String, dynamic>? sel}) {
    final id = '${t['id']}';
    final picking = _pick.active;
    return _TaskRow(
      task: t,
      now: now,
      card: card,
      picked: picking ? _pick.contains(id) : null,
      selected: picking ? _pick.contains(id) : t == sel,
      onTap: picking ? () => _pick.toggle(id) : card ? () => _open(t) : () => setState(() => _selected = id),
      onLongPress: picking ? null : () => _pick.start(id),
      onToggle: card && !picking ? (v) => _toggle(t, v) : null,
    );
  }

  Future<void> _open(Map<String, dynamic> t) async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailPage(taskId: '${t['id']}', api: widget.api, now: widget.now)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final now = (widget.now ?? DateTime.now)();
    final lastVisit = context.watch<TaskInbox?>()?.lastVisit ?? 0;
    return Scaffold(
      body: LayoutBuilder(builder: (context, box) {
        final compact = box.maxWidth < 600;
        final pad = compact ? Space.lg : Space.xl;
        final tasks = _tasks;
        final Widget body;
        if (tasks == null) {
          body = _error == null ? const CenteredLoader() : ErrorState(error: _error!, onRetry: _load);
        } else if (_view == 1) {
          body = _history(now, pad, lastVisit);
        } else if (tasks.isEmpty) {
          body = TaskTemplateGallery(pad: pad, onPick: (t) => _edit(t?.toJson()));
        } else if (box.maxWidth >= 880) {
          body = _split(tasks, now, pad, box.maxWidth);
        } else {
          body = RefreshIndicator(
            onRefresh: _load,
            child: ListView(padding: EdgeInsets.fromLTRB(pad, 0, pad, 120 + MediaQuery.paddingOf(context).bottom), children: [
              ContentWidth(
                max: 760,
                child: Column(children: [
                  for (final t in tasks)
                    Padding(
                      padding: const EdgeInsets.only(bottom: Space.sm),
                      child: _row(t, now, card: true),
                    ),
                ]),
              ),
            ]),
          );
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _header(context, tasks, now, pad, compact),
          Expanded(child: body),
        ]);
      }),
    );
  }

  Widget _header(BuildContext context, List<Map<String, dynamic>>? tasks, DateTime now, double pad, bool compact) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    String sub = l10n.tasksSubtitle;
    if (tasks != null && tasks.isNotEmpty) {
      final on = tasks.where((t) => t['enabled'] == true).toList();
      final upcoming = on.where((t) => t['next_run'] is num).toList()..sort((a, b) => (a['next_run'] as num).compareTo(b['next_run'] as num));
      sub = [
        l10n.tasksCount(tasks.length),
        on.length == tasks.length ? l10n.commonAllEnabled : l10n.tasksEnabledCount(on.length),
        if (upcoming.isNotEmpty) l10n.tasksNextUp(upcoming.first['name'], fmtWhen(_at(upcoming.first['next_run'])!, now)),
      ].join(' · ');
    }
    final add = compact
        ? IconButton.filled(tooltip: l10n.tasksNew, onPressed: () => _edit(), icon: const Icon(Icons.add_rounded))
        : FilledButton.icon(onPressed: () => _edit(), icon: const Icon(Icons.add_rounded), label: Text(l10n.tasksNew));
    return ContentWidth(
      max: kMaxContentWidth + 200,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad, compact ? Space.xl : Space.xxl, pad, Space.lg),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l10n.commonScheduledTasks, style: context.pageTitleStyle),
          const SizedBox(height: Space.xs),
          Text(sub, style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant)),
          const SizedBox(height: Space.lg),
          Row(children: [
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: 0, icon: const Icon(Icons.schedule_rounded), label: Text(tasks == null || tasks.isEmpty ? l10n.commonTasks : l10n.commonTasksCount(tasks.length))),
                ButtonSegment(value: 1, icon: Icon(Icons.history_rounded), label: Text(l10n.tasksRuns)),
              ],
              selected: {_view},
              onSelectionChanged: (v) => setState(() => _view = v.first),
            ),
            const Spacer(),
            if (_view == 0 && tasks != null && tasks.isNotEmpty && !_pick.active) ...[
              SelectionStartButton(onPressed: _pick.start),
              const SizedBox(width: Space.sm),
            ],
            add,
          ]),
          if (_view == 0 && _pick.active && tasks != null) ...[
            const SizedBox(height: Space.md),
            _selectionBar(tasks),
          ],
        ]),
      ),
    );
  }

  Widget _selectionBar(List<Map<String, dynamic>> tasks) {
    final picked = [for (final t in tasks) if (_pick.contains('${t['id']}')) t];
    final ids = tasks.map((t) => '${t['id']}');
    return SelectionBar(
      count: picked.length,
      allSelected: picked.length == tasks.length,
      onClose: _pick.end,
      onToggleAll: () => _pick.toggleAll(ids),
      actions: [
        SelectionAction(
          icon: Icons.play_arrow_rounded,
          label: l10n.commonEnable,
          onPressed: picked.any((t) => t['enabled'] != true) ? () => _bulk('enable') : null,
        ),
        SelectionAction(
          icon: Icons.pause_rounded,
          label: l10n.commonPause,
          onPressed: picked.any((t) => t['enabled'] == true) ? () => _bulk('pause') : null,
        ),
        SelectionAction(
          icon: Icons.delete_outline_rounded,
          label: l10n.commonDelete,
          destructive: true,
          onPressed: picked.isEmpty ? null : () => _bulk('delete'),
        ),
      ],
    );
  }

  Widget _split(List<Map<String, dynamic>> tasks, DateTime now, double pad, double width) {
    final cs = Theme.of(context).colorScheme;
    final sel = tasks.firstWhere((t) => t['id'] == _selected, orElse: () => tasks.first);
    return ContentWidth(
      max: kMaxContentWidth + 200,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad - Space.sm, 0, pad, pad),
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            width: width >= 1200 ? 380 : 320,
            child: ListView(padding: const EdgeInsets.only(bottom: Space.xl), children: [
              for (final t in tasks)
                Padding(
                  padding: const EdgeInsets.only(bottom: Space.xs),
                  child: _row(t, now, card: false, sel: sel),
                ),
            ]),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Material(
              color: cs.surfaceContainerLow,
              borderRadius: Corners.all(Corners.xl),
              clipBehavior: Clip.antiAlias,
              child: TaskDetailView(
                key: ValueKey(sel['id']),
                taskId: '${sel['id']}',
                api: widget.api,
                now: widget.now,
                embedded: true,
                onChanged: _load,
                onDeleted: () => setState(() => _selected = null),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _history(DateTime now, double pad, int lastVisit) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final runs = _runs.where((r) => switch (_filter) {
          'ok' => r['status'] == 'ok',
          'failed' => r['status'] == 'error' || r['status'] == 'budget',
          'skipped' => r['status'] == 'skipped',
          _ => true,
        });
    final days = <String, List<Map<String, dynamic>>>{};
    for (final r in runs) {
      days.putIfAbsent(_dayLabel(_at(r['started']) ?? now, now), () => []).add(r);
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: EdgeInsets.fromLTRB(pad, 0, pad, 120 + MediaQuery.paddingOf(context).bottom), children: [
        ContentWidth(
          max: 840,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
              for (final (k, label) in [('all', l10n.commonAll), ('ok', l10n.commonFinished), ('failed', l10n.commonFailed), ('skipped', l10n.runMissed)])
                ChoiceChip(label: Text(label), selected: _filter == k, onSelected: (_) => setState(() => _filter = k)),
            ]),
            if (days.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.xxl),
                child: Text(_runs.isEmpty ? l10n.tasksRunsEmpty : l10n.tasksRunsNoMatch, textAlign: TextAlign.center, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
              ),
            for (final MapEntry(key: day, value: list) in days.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.xs, Space.xl, 0, Space.sm),
                child: Text(day, style: tt.titleSmall?.copyWith(color: cs.onSurfaceVariant)),
              ),
              Material(
                color: cs.surfaceContainerLow,
                borderRadius: Corners.all(Corners.xl),
                clipBehavior: Clip.antiAlias,
                child: Column(children: [
                  for (final r in list) _RunTile(run: r, now: now, showTask: true, isNew: ((r['finished'] as num?) ?? 0) > lastVisit),
                ]),
              ),
            ],
          ]),
        ),
      ]),
    );
  }
}

/// A tonal rounded tile whose icon hints at when the task runs.
class _TaskGlyph extends StatelessWidget {
  const _TaskGlyph({required this.task, this.size = 44});
  final Map<String, dynamic> task;
  final double size;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final s = task['schedule'] as Map? ?? const {};
    final hour = int.tryParse('${s['time'] ?? ''}'.split(':').first) ?? 12;
    final icon = switch (s['type']) {
      'once' => Icons.alarm_rounded,
      'weekly' when isWorkdays(s) => Icons.work_outline_rounded,
      'weekly' => Icons.date_range_rounded,
      _ when hour >= 18 || hour < 5 => Icons.nightlight_outlined,
      _ when hour < 11 => Icons.wb_sunny_outlined,
      _ => Icons.light_mode_outlined,
    };
    // A stable tone per task, so neighbours differ.
    final tone = '${task['id'] ?? task['name']}'.codeUnits.fold(0, (a, b) => a + b) % 3;
    final (bg, fg) = task['enabled'] == false
        ? (cs.surfaceContainerHighest, cs.onSurfaceVariant)
        : switch (tone) {
            0 => (cs.primaryContainer, cs.onPrimaryContainer),
            1 => (cs.secondaryContainer, cs.onSecondaryContainer),
            _ => (cs.tertiaryContainer, cs.onTertiaryContainer),
          };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(size * 0.32)),
      child: Icon(icon, size: size * 0.5, color: fg),
    );
  }
}

/// "运行中" / "排队中" / "已启用" / "已暂停" as a small pill.
class _StatePill extends StatelessWidget {
  const _StatePill({required this.task});
  final Map<String, dynamic> task;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (label, bg, fg) = switch ('${task['state'] ?? 'idle'}') {
      'running' => (l10n.commonRunning, cs.primary, cs.onPrimary),
      'queued' => (l10n.commonQueued, cs.secondaryContainer, cs.onSecondaryContainer),
      _ when task['enabled'] != true => (l10n.commonPaused, cs.surfaceContainerHighest, cs.onSurfaceVariant),
      _ => (l10n.commonEnabled, cs.primaryContainer, cs.onPrimaryContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
      decoration: BoxDecoration(color: bg, borderRadius: Corners.all(Corners.full)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: fg, shape: BoxShape.circle)),
        const SizedBox(width: Space.xs),
        Text(label, style: tt.labelMedium?.copyWith(color: fg)),
      ]),
    );
  }
}

/// A task in the list: a card with a switch on narrow windows, a selectable
/// row beside the detail pane otherwise.
class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task, required this.now, required this.onTap, this.onLongPress, this.onToggle, this.card = false, this.selected = false, this.picked});
  final Map<String, dynamic> task;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final ValueChanged<bool>? onToggle;

  /// A card on narrow windows; a row beside the detail pane otherwise.
  final bool card;
  final bool selected;

  /// Whether the row is picked, while picking; null otherwise.
  final bool? picked;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final enabled = task['enabled'] == true;
    final next = _at(task['next_run']);
    final last = task['last_run'] as Map?;
    final state = '${task['state'] ?? 'idle'}';
    final line = switch (state) {
      'running' => l10n.tasksRunningNow,
      'queued' => l10n.commonQueued,
      _ => !enabled ? l10n.commonPaused : next == null ? l10n.tasksNoNextRun : l10n.tasksNextRun(fmtWhen(next, now)),
    };
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? cs.secondaryContainer : card ? cs.surfaceContainerLow : Colors.transparent,
        borderRadius: Corners.all(card ? Corners.xl : Corners.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: EdgeInsets.fromLTRB(Space.md, Space.md, card ? Space.sm : Space.md, Space.md),
            child: Row(children: [
              AnimatedSwitcher(
                duration: Motion.durationOf(context, Motion.short4),
                child: picked != null ? SelectionMark(key: const ValueKey('pick'), selected: picked!) : _TaskGlyph(task: task),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${task['name']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.titleMedium?.copyWith(color: enabled ? null : cs.onSurfaceVariant)),
                  const SizedBox(height: Space.xxs),
                  Text('${fmtSchedule(task['schedule'] as Map? ?? const {})} · $line',
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                  if (last != null) ...[
                    const SizedBox(height: Space.xs),
                    _RunLine(run: last.cast<String, dynamic>(), now: now),
                  ],
                ]),
              ),
              if (state == 'running')
                const Padding(padding: EdgeInsets.all(Space.sm), child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
              if (onToggle != null) Switch(value: enabled, onChanged: onToggle),
            ]),
          ),
        ),
      ),
    );
  }
}

/// "完成 · 今天 21:31 · $0.012" with a status icon.
class _RunLine extends StatelessWidget {
  const _RunLine({required this.run, required this.now});
  final Map<String, dynamic> run;
  final DateTime now;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (label, icon, bad) = runStatus('${run['status']}');
    final color = bad ? cs.error : cs.onSurfaceVariant;
    final cost = (run['cost'] as num?) ?? 0;
    return Row(children: [
      Icon(icon, size: 16, color: bad ? cs.error : (run['status'] == 'ok' ? cs.primary : color)),
      const SizedBox(width: Space.xs),
      Flexible(
        child: Text(
          [label, fmtWhen(_at(run['started'])!, now), if (cost > 0) fmtUsd(cost)].join(' · '),
          style: tt.labelMedium?.copyWith(color: color, fontFeatures: const [FontFeature.tabularFigures()]),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    ]);
  }
}

/// One task on a narrow window, pushed over the list.
class TaskDetailPage extends StatelessWidget {
  const TaskDetailPage({super.key, required this.taskId, this.api, this.now});
  final String taskId;
  final TaskApi? api;
  final DateTime Function()? now;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: TaskDetailView(taskId: taskId, api: api, now: now, onDeleted: () => Navigator.pop(context)),
      );
}

/// What a task does, its controls, and its run history.
class TaskDetailView extends StatefulWidget {
  const TaskDetailView({super.key, required this.taskId, this.api, this.now, this.embedded = false, this.onChanged, this.onDeleted});
  final String taskId;
  final TaskApi? api;
  final DateTime Function()? now;

  /// Shown in the pane beside the list rather than as its own page.
  final bool embedded;
  final VoidCallback? onChanged;
  final VoidCallback? onDeleted;
  @override
  State<TaskDetailView> createState() => _TaskDetailViewState();
}

class _TaskDetailViewState extends State<TaskDetailView> {
  Map<String, dynamic>? _task;
  List<Map<String, dynamic>> _runs = [];
  Object? _error;
  StreamSubscription? _sub;

  TaskApi get _call => widget.api ?? _api(context);

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.api == null) {
      _sub = context.read<AppState>().events.listen((e) {
        if (e['type'] == 'agent_task' && (e['data'] as Map?)?['task_id'] == widget.taskId) _load();
      });
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final all = await _call('GET', '/agent/tasks') as List;
      final t = all.cast<Map>().firstWhere((x) => x['id'] == widget.taskId, orElse: () => const {});
      final runs = t.isEmpty ? const [] : await _call('GET', '/agent/tasks/${widget.taskId}/runs');
      if (!mounted) return;
      setState(() {
        _task = t.isEmpty ? null : t.cast<String, dynamic>();
        _runs = _maps(runs);
        _error = t.isEmpty ? l10n.tasksNotFound : null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Runs [action], then refreshes this view and the list.
  Future<void> _act(Future<void> Function() action, [String? done]) async {
    try {
      await action();
      if (mounted && done != null) showToast(context, done);
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
    await _load();
    widget.onChanged?.call();
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l10n.tasksDeleteTitle),
        content: Text(l10n.tasksDeleteBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(l10n.commonDelete)),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _call('DELETE', '/agent/tasks/${widget.taskId}');
      widget.onDeleted?.call();
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final t = _task;
    if (t == null) return _error == null ? const CenteredLoader() : ErrorState(error: _error!, onRetry: _load);
    final now = (widget.now ?? DateTime.now)();
    final enabled = t['enabled'] == true;
    final state = '${t['state'] ?? 'idle'}';
    final next = _at(t['next_run']);
    final last = _runs.isEmpty ? null : _runs.first;
    final tile = widget.embedded ? cs.surfaceContainer : cs.surfaceContainerLow;
    final pad = context.isCompact ? Space.lg : Space.xl;
    return ListView(padding: EdgeInsets.fromLTRB(pad, widget.embedded ? Space.xl : Space.sm, pad, Space.xxxl), children: [
      ContentWidth(
        max: 760,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _TaskGlyph(task: t, size: 56),
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${t['name']}', style: tt.headlineSmall),
                const SizedBox(height: Space.xs),
                Wrap(spacing: Space.sm, runSpacing: Space.xs, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  _StatePill(task: t),
                  Text(fmtSchedule(t['schedule'] as Map? ?? const {}), style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                ]),
              ]),
            ),
            Tooltip(
              message: enabled ? l10n.commonPause : l10n.commonEnable,
              child: Switch(value: enabled, onChanged: (v) => _act(() => _call('PUT', '/agent/tasks/${widget.taskId}', {'enabled': v}))),
            ),
          ]),
          const SizedBox(height: Space.lg),
          Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
            FilledButton.tonalIcon(
              onPressed: state == 'idle' ? () => _act(() => _call('POST', '/agent/tasks/${widget.taskId}/run'), l10n.tasksStarted) : null,
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(state == 'running' ? l10n.tasksRunningNow : state == 'queued' ? l10n.commonQueued : l10n.tasksRunNow),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                if (await showTaskEditor(context, task: t, api: _call) != null) _act(() async {});
              },
              icon: const Icon(Icons.edit_outlined),
              label: Text(l10n.commonEdit),
            ),
            TextButton.icon(
              onPressed: _delete,
              style: TextButton.styleFrom(foregroundColor: cs.error),
              icon: const Icon(Icons.delete_outline_rounded),
              label: Text(l10n.commonDelete),
            ),
          ]),
          const SizedBox(height: Space.xl),
          Row(children: [
            Expanded(child: _Fact(color: tile, icon: Icons.update_rounded, label: l10n.tasksNextRunLabel, value: !enabled ? l10n.commonPaused : next == null ? l10n.commonNone : fmtWhen(next, now))),
            const SizedBox(width: Space.sm),
            Expanded(
              child: _Fact(
                color: tile,
                icon: Icons.history_rounded,
                label: l10n.tasksLastResult,
                value: last == null ? l10n.tasksNeverRun : runStatus('${last['status']}').$1,
                bad: last != null && runStatus('${last['status']}').$3,
              ),
            ),
            const SizedBox(width: Space.sm),
            Expanded(
              child: _Fact(
                color: tile,
                icon: Icons.savings_outlined,
                label: t['catch_up'] == true ? l10n.tasksCostLimitCatchUp : l10n.tasksCostLimit,
                value: fmtUsd((t['budget_usd'] as num?) ?? 0.2),
              ),
            ),
          ]),
          const SizedBox(height: Space.md),
          Row(children: [
            Icon(Icons.lock_outline_rounded, size: 18, color: cs.onSurfaceVariant),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Text(l10n.tasksReadOnly, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
            ),
          ]),
          const SizedBox(height: Space.xl),
          Text(l10n.tasksPrompt, style: tt.titleSmall),
          const SizedBox(height: Space.sm),
          Container(
            padding: const EdgeInsets.all(Space.lg),
            decoration: BoxDecoration(color: tile, borderRadius: Corners.all(Corners.lg)),
            child: SelectableText('${t['prompt']}', style: tt.bodyMedium?.copyWith(height: 1.6)),
          ),
          const SizedBox(height: Space.xl),
          Row(children: [
            Text(l10n.tasksRuns, style: tt.titleSmall),
            const Spacer(),
            if (_runs.isNotEmpty) Text(l10n.tasksRecentRuns(_runs.length), style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
          ]),
          const SizedBox(height: Space.xs),
          if (_runs.isEmpty) Text(l10n.tasksNoRunsYet, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
          for (final r in _runs) _RunTile(run: r, now: now),
        ]),
      ),
    ]);
  }
}

/// A labelled value on a tonal tile (下次运行, 上次结果, 上限).
class _Fact extends StatelessWidget {
  const _Fact({required this.color, required this.icon, required this.label, required this.value, this.bad = false});
  final Color color;
  final IconData icon;
  final String label, value;
  final bool bad;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: color, borderRadius: Corners.all(Corners.lg)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: Space.xs),
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant))),
        ]),
        const SizedBox(height: Space.xs),
        Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.titleMedium?.copyWith(color: bad ? cs.error : null)),
      ]),
    );
  }
}

/// One run; with [showTask] it names the task (cross-task history).
class _RunTile extends StatelessWidget {
  const _RunTile({required this.run, required this.now, this.showTask = false, this.isNew = false});
  final Map<String, dynamic> run;
  final DateTime now;
  final bool showTask, isNew;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final status = '${run['status']}';
    final (label, icon, bad) = runStatus(status);
    final started = _at(run['started'])!;
    final secs = (((run['finished'] as num? ?? 0) - (run['started'] as num)) / 1000).round();
    final dur = secs < 60 ? l10n.durationSeconds(secs) : l10n.durationMinutesSeconds(secs ~/ 60, secs % 60);
    final cost = (run['cost'] as num?) ?? 0;
    final session = '${run['session_id'] ?? ''}';
    final summary = '${run['summary'] ?? ''}';
    final manual = run['manual'] == true ? l10n.tasksManualSuffix : '';
    final (bg, fg) = bad
        ? (cs.errorContainer, cs.onErrorContainer)
        : status == 'ok'
            ? (cs.primaryContainer, cs.onPrimaryContainer)
            : (cs.surfaceContainerHighest, cs.onSurfaceVariant);
    final String title, sub;
    if (showTask) {
      title = '${run['name'] ?? l10n.tasksDeletedTask}${run['deleted'] == true && run['name'] != null ? l10n.tasksDeletedSuffix : ''}';
      sub = '$label · ${taskTime(started)}$manual${summary.isEmpty ? '' : '\n$summary'}';
    } else {
      title = '$label · ${fmtWhen(started, now)}$manual';
      sub = summary;
    }
    return ListTile(
      contentPadding: showTask ? const EdgeInsets.symmetric(horizontal: Space.lg) : EdgeInsets.zero,
      leading: CircleAvatar(radius: 18, backgroundColor: bg, child: Icon(icon, size: 20, color: fg)),
      title: Row(children: [
        Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (isNew) ...[
          const SizedBox(width: Space.sm),
          Semantics(label: l10n.commonNewBadge, child: Container(width: 8, height: 8, decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle))),
        ],
      ]),
      subtitle: sub.isEmpty ? null : Text(sub, maxLines: showTask ? 3 : 2, overflow: TextOverflow.ellipsis),
      trailing: status == 'skipped'
          ? null
          : Text('$dur${cost > 0 ? '\n${fmtUsd(cost)}' : ''}',
              textAlign: TextAlign.end, style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()])),
      onTap: session.isEmpty ? null : () => openRunConversation(context, session),
    );
  }
}

/// Shows a toast when a scheduled run finishes, anywhere in the app.
class TaskRunListener extends StatefulWidget {
  const TaskRunListener({super.key, required this.navigator, required this.child});
  final GlobalKey<NavigatorState> navigator;
  final Widget child;
  @override
  State<TaskRunListener> createState() => _TaskRunListenerState();
}

class _TaskRunListenerState extends State<TaskRunListener> {
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _sub = context.read<AppState>().events.listen((e) {
      if (!mounted || e['type'] != 'agent_task') return;
      final d = (e['data'] as Map?) ?? const {};
      if (d['phase'] != 'finished' || d['status'] == 'skipped') return;
      final (label, _, bad) = runStatus('${d['status']}');
      final session = '${d['session_id'] ?? ''}';
      final why = bad && '${d['summary'] ?? ''}'.isNotEmpty ? l10n.tasksRunReason(d['summary']) : '';
      Toast.show(
        context,
        l10n.tasksRunNotice(d['name'], label, why),
        kind: bad ? ToastKind.error : ToastKind.success,
        action: session.isEmpty ? null : l10n.commonView,
        onAction: () {
          final c = widget.navigator.currentContext;
          if (c != null) openRunConversation(c, session);
        },
      );
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
