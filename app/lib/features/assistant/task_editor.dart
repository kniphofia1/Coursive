import '../../core/api.dart' show errorText;
import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

/// Calls the agent host's task API; a seam for widget tests.
typedef TaskApi = Future<dynamic> Function(String method, String path, [Object? body]);

/// Whether a weekly [s] runs Monday to Friday only.
bool isWorkdays(Map s) {
  final days = {for (final d in (s['days'] as List? ?? const [])) (d as num).toInt()};
  return s['type'] == 'weekly' && days.length == 5 && days.every((d) => d <= 5);
}

/// "每天 21:30", "工作日 08:00", "每周一、五 08:00", "10月15日 07:00".
String fmtSchedule(Map s) {
  switch (s['type']) {
    case 'daily':
      return l10n.scheduleDaily(s['time']);
    case 'weekly':
      final days = [for (final d in (s['days'] as List? ?? const [])) (d as num).toInt()];
      if (days.length == 7) return l10n.scheduleDaily(s['time']);
      if (isWorkdays(s)) return l10n.scheduleWorkdays(s['time']);
      return l10n.scheduleWeekly(days.map((d) => weekdayNames[d - 1]).join(l10n.listSeparator), s['time']);
    case 'once':
      final at = DateTime.tryParse('${s['at']}');
      return at == null ? l10n.scheduleOnce : l10n.scheduleOnceAt(at.month, at.day, taskTime(at));
  }
  return '';
}

String taskTime(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

/// "今天 21:30", "明天 08:00", "周五 08:00", "10月20日 08:00".
String fmtWhen(DateTime t, DateTime now) {
  final days = DateTime(t.year, t.month, t.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  final day = switch (days) {
    0 => l10n.commonToday,
    1 => l10n.commonTomorrow,
    -1 => l10n.commonYesterday,
    > 1 && < 7 => l10n.weekdayName(weekdayNames[t.weekday - 1]),
    _ => l10n.dateMonthDay(t.month, t.day),
  };
  return '$day ${taskTime(t)}';
}

/// The empty 定时 tab: what tasks do, and templates to start from.
class TaskTemplateGallery extends StatelessWidget {
  const TaskTemplateGallery({super.key, required this.pad, required this.onPick});
  final double pad;
  final ValueChanged<TaskTemplate?> onPick;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return ListView(
      padding: EdgeInsets.fromLTRB(pad, Space.sm, pad, Space.xxxl),
      children: [
        ContentWidth(
          max: 900,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.tasksIntroTitle, style: tt.titleLarge),
              const SizedBox(height: Space.xs),
              Text(l10n.tasksIntroBody, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
              const SizedBox(height: Space.xl),
              LayoutBuilder(
                builder: (context, box) {
                  final cols = box.maxWidth >= 720
                      ? 3
                      : box.maxWidth >= 460
                      ? 2
                      : 1;
                  final w = (box.maxWidth - Space.md * (cols - 1)) / cols;
                  return Wrap(
                    spacing: Space.md,
                    runSpacing: Space.md,
                    children: [
                      for (final t in kTaskTemplates)
                        SizedBox(
                          width: w,
                          child: _TemplateCard(template: t, onTap: () => onPick(t)),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: Space.lg),
              OutlinedButton.icon(
                onPressed: () => onPick(null),
                icon: const Icon(Icons.edit_note_rounded),
                label: Text(l10n.tasksFromBlank),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({required this.template, required this.onTap});
  final TaskTemplate template;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: Corners.all(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: cs.tertiaryContainer,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(template.icon, size: 20, color: cs.onTertiaryContainer),
              ),
              const SizedBox(height: Space.md),
              Text(template.name, style: tt.titleMedium),
              const SizedBox(height: Space.xxs),
              Text(fmtSchedule(template.schedule), style: tt.labelLarge?.copyWith(color: cs.primary)),
              const SizedBox(height: Space.sm),
              Text(
                template.prompt,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class TaskTemplate {
  const TaskTemplate(this.name, this.icon, this.prompt, this.schedule);
  final String name, prompt;
  final IconData icon;
  final Map<String, Object> schedule;
  Map<String, dynamic> toJson() => {'name': name, 'prompt': prompt, 'schedule': schedule};
}

final kTaskTemplates = [
  TaskTemplate(l10n.taskTemplateReviewName, Icons.nightlight_outlined, l10n.taskTemplateReviewPrompt, {
    'type': 'daily',
    'time': '21:30',
  }),
  TaskTemplate(l10n.taskTemplateQuizName, Icons.quiz_outlined, l10n.taskTemplateQuizPrompt, {
    'type': 'weekly',
    'days': [1],
    'time': '08:00',
  }),
  TaskTemplate(l10n.taskTemplateDeadlinesName, Icons.event_note_outlined, l10n.taskTemplateDeadlinesPrompt, {
    'type': 'daily',
    'time': '08:00',
  }),
];

/// Creates or edits a task; returns the saved task.
Future<Map<String, dynamic>?> showTaskEditor(
  BuildContext context, {
  Map<String, dynamic>? task,
  Map<String, dynamic>? template,
  required TaskApi api,
}) {
  final editor = _TaskEditor(task: task, template: template, api: api);
  if (context.isCompact) {
    return showDialog(
      context: context,
      useRootNavigator: true,
      builder: (_) => Dialog.fullscreen(child: editor),
    );
  }
  return showDialog(
    context: context,
    useRootNavigator: true,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 560, maxHeight: 760), child: editor),
    ),
  );
}

class _TaskEditor extends StatefulWidget {
  const _TaskEditor({this.task, this.template, required this.api});
  final Map<String, dynamic>? task, template;
  final TaskApi api;
  @override
  State<_TaskEditor> createState() => _TaskEditorState();
}

class _TaskEditorState extends State<_TaskEditor> {
  late final Map<String, dynamic> _src = widget.task ?? widget.template ?? const {};
  late final _name = TextEditingController(text: '${_src['name'] ?? ''}');
  late final _prompt = TextEditingController(text: '${_src['prompt'] ?? ''}');
  late final _budget = TextEditingController(text: '${_src['budget_usd'] ?? 0.2}');
  late String _type = _src['schedule'] is Map && isWorkdays(_src['schedule'] as Map)
      ? 'workdays'
      : '${(_src['schedule'] as Map?)?['type'] ?? 'daily'}';
  late TimeOfDay _time = _parseTime('${(_src['schedule'] as Map?)?['time'] ?? '21:30'}');
  late Set<int> _days = {
    for (final d in ((_src['schedule'] as Map?)?['days'] as List? ?? const [1])) (d as num).toInt(),
  };
  late DateTime _once =
      DateTime.tryParse('${(_src['schedule'] as Map?)?['at'] ?? ''}') ??
      DateTime.now().add(const Duration(hours: 1));
  late bool _catchUp = _src['catch_up'] != false;
  bool _saving = false;
  String? _error;

  static TimeOfDay _parseTime(String s) {
    final p = s.split(':');
    return TimeOfDay(hour: int.tryParse(p.first) ?? 21, minute: int.tryParse(p.length > 1 ? p[1] : '') ?? 30);
  }

  String get _hhmm => '${_time.hour.toString().padLeft(2, '0')}:${_time.minute.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _name.dispose();
    _prompt.dispose();
    _budget.dispose();
    super.dispose();
  }

  Map<String, Object> get _schedule => switch (_type) {
    'weekly' => {'type': 'weekly', 'days': (_days.toList()..sort()), 'time': _hhmm},
    'workdays' => {
      'type': 'weekly',
      'days': const [1, 2, 3, 4, 5],
      'time': _hhmm,
    },
    'once' => {'type': 'once', 'at': '${fmtIsoDay(_once)}T${taskTime(_once)}'},
    _ => {'type': 'daily', 'time': _hhmm},
  };

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final body = {
      'name': _name.text.trim(),
      'prompt': _prompt.text.trim(),
      'schedule': _schedule,
      'budget_usd': double.tryParse(_budget.text.trim()) ?? -1,
      'catch_up': _catchUp,
      'writes': <String>[],
    };
    try {
      final id = widget.task?['id'];
      final r = await (id == null
          ? widget.api('POST', '/agent/tasks', body)
          : widget.api('PUT', '/agent/tasks/$id', body));
      if (mounted) Navigator.pop(context, (r as Map).cast<String, dynamic>());
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = errorText(e);
      });
    }
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: _type == 'once' ? TimeOfDay.fromDateTime(_once) : _time,
    );
    if (!mounted || t == null) return;
    setState(() {
      if (_type == 'once') {
        _once = DateTime(_once.year, _once.month, _once.day, t.hour, t.minute);
      } else {
        _time = t;
      }
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _once.isBefore(now) ? now : _once,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (mounted && d != null) setState(() => _once = DateTime(d.year, d.month, d.day, _once.hour, _once.minute));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    Widget label(String t) => Padding(
      padding: const EdgeInsets.only(top: Space.lg, bottom: Space.sm),
      child: Text(t, style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
    );
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: l10n.commonCancel,
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.close_rounded),
        ),
        title: Text(widget.task == null ? l10n.tasksNewTitle : l10n.tasksEditTitle),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: Space.md),
            child: FilledButton(onPressed: _saving ? null : _save, child: Text(l10n.commonSave)),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Space.xl, Space.sm, Space.xl, Space.xxl),
        children: [
          if (widget.task == null && widget.template == null) ...[
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final t in kTaskTemplates)
                  ActionChip(
                    avatar: Icon(t.icon, size: 18),
                    label: Text(t.name),
                    onPressed: () => setState(() {
                      _name.text = t.name;
                      _prompt.text = t.prompt;
                      _type = '${t.schedule['type']}';
                      _time = _parseTime('${t.schedule['time']}');
                      if (t.schedule['days'] case final List d) _days = {for (final x in d) x as int};
                    }),
                  ),
              ],
            ),
            const SizedBox(height: Space.lg),
          ],
          TextField(
            controller: _name,
            maxLength: 40,
            decoration: InputDecoration(labelText: l10n.commonName, border: OutlineInputBorder()),
          ),
          const SizedBox(height: Space.sm),
          TextField(
            controller: _prompt,
            minLines: 4,
            maxLines: 10,
            maxLength: 4000,
            decoration: InputDecoration(
              labelText: l10n.tasksPromptLabel,
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          label(l10n.commonTime),
          SegmentedButton<String>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(value: 'daily', label: Text(l10n.commonDaily)),
              ButtonSegment(value: 'workdays', label: Text(l10n.tasksWorkdays)),
              ButtonSegment(value: 'weekly', label: Text(l10n.commonWeekly)),
              ButtonSegment(value: 'once', label: Text(l10n.scheduleOnce)),
            ],
            selected: {_type},
            onSelectionChanged: (v) => setState(() => _type = v.first),
          ),
          const SizedBox(height: Space.md),
          if (_type == 'weekly') ...[
            Wrap(
              spacing: Space.xs,
              runSpacing: Space.xs,
              children: [
                for (var d = 1; d <= 7; d++)
                  FilterChip(
                    label: Text(l10n.weekdayName(weekdayNames[d - 1])),
                    selected: _days.contains(d),
                    onSelected: (on) => setState(() => on ? _days.add(d) : _days.remove(d)),
                  ),
              ],
            ),
            const SizedBox(height: Space.md),
          ],
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              if (_type == 'once')
                OutlinedButton.icon(
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_today_outlined, size: 18),
                  label: Text(l10n.dateMonthDay(_once.month, _once.day)),
                ),
              OutlinedButton.icon(
                onPressed: _pickTime,
                icon: const Icon(Icons.schedule_rounded, size: 18),
                label: Text(_type == 'once' ? taskTime(_once) : _hhmm),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: Space.md),
            child: Text(l10n.tasksReadOnly),
          ),
          label(l10n.tasksLimits),
          TextField(
            controller: _budget,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: l10n.tasksCostLimitLabel,
              prefixText: r'$ ',
              helperText: l10n.tasksCostLimitHelper,
              border: OutlineInputBorder(),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _catchUp,
            onChanged: (v) => setState(() => _catchUp = v),
            title: Text(l10n.tasksCatchUp),
            subtitle: Text(l10n.tasksCatchUpHint),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm),
              child: Text(_error!, style: tt.bodyMedium?.copyWith(color: cs.error)),
            ),
        ],
      ),
    );
  }
}
