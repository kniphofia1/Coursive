import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/space.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import 'schedule_store.dart';

class ScheduleImportMenu extends StatefulWidget {
  const ScheduleImportMenu({super.key, required this.store});
  final ScheduleStore store;
  @override
  State<ScheduleImportMenu> createState() => _ScheduleImportMenuState();
}

class _ScheduleImportMenuState extends State<ScheduleImportMenu> {
  bool busy = false;
  Future<void> review(String kind) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final api = widget.store.app.api;
      final request = {'kind': kind};
      if (kind == 'ics') {
        final file = await openFile(
          acceptedTypeGroups: [
            const XTypeGroup(
              label: 'iCalendar',
              extensions: ['ics'],
              mimeTypes: ['text/calendar'],
              uniformTypeIdentifiers: ['com.apple.ical.ics'],
            ),
          ],
        );
        if (file == null) return;
        final size = await file.length();
        if (!mounted) return;
        if (size > 2 << 20) {
          showToast(context, l10n.scheduleFileLimit, kind: ToastKind.warning);
          return;
        }
        request['data'] = utf8.decode(await file.readAsBytes());
        final spaces = await api.spaces();
        if (!mounted) return;
        final chosen = await showDialog<String>(
          context: context,
          builder: (c) => SimpleDialog(
            title: Text(l10n.scheduleTarget),
            children: [
              for (final s in spaces.where((s) => s.state == 'active'))
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(c, s.id),
                  child: Text(
                    s.personal ? l10n.spacePersonal : s.title,
                  ),
                ),
            ],
          ),
        );
        if (chosen == null) return;
        request['spaceId'] = chosen;
      }
      Future<Map> run() async => await api.post(
        '/api/schedule/import',
        request,
        const Duration(minutes: 2),
      ) as Map;
      final preview = await run();
      if (!mounted) return;
      final yes = await showDialog<bool>(
        context: context,
        builder: (_) => ScheduleReview(
          changes: List<Map>.from(preview['changes']),
          calendar: kind == 'ics',
        ),
      );
      if (yes != true || !mounted) return;
      request['token'] = preview['token'];
      await run();
      if (mounted) await widget.store.load();
      if (mounted) {
        showToast(context, l10n.commonSaved, kind: ToastKind.success);
      }
    } catch (e) {
      if (mounted) {
        showToast(
          context,
          errorText(e, fallback: l10n.scheduleImportFailed),
          kind: ToastKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => busy
      ? const Padding(
          padding: EdgeInsets.all(14),
          child: SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(),
          ),
        )
      : PopupMenuButton<String>(
          tooltip: l10n.scheduleImport,
          iconSize: 22,
          padding: const EdgeInsets.all(12),
          icon: const Icon(Icons.calendar_month_outlined),
          onSelected: review,
          itemBuilder: (_) => [
            PopupMenuItem(value: 'ics', child: Text(l10n.scheduleICS)),
            PopupMenuItem(value: 'lms', child: Text(l10n.scheduleLMS)),
          ],
        );
}

class ScheduleReview extends StatelessWidget {
  const ScheduleReview({
    super.key,
    required this.changes,
    required this.calendar,
  });
  final List<Map> changes;
  final bool calendar;
  String date(Map v) =>
      [v['due_date'], v['due_time']].whereType<String>().join(' ').trim();
  @override
  Widget build(BuildContext context) {
    final labels = {
      'add': l10n.scheduleAdded,
      'update': l10n.scheduleUpdates,
      'skip': l10n.scheduleSkipped,
      if (calendar) 'stale': l10n.scheduleStale,
      'cancel': l10n.scheduleCancelled,
      'conflict': l10n.scheduleConflict,
    };
    final changed = changes.any(
      (v) => ['add', 'update', 'cancel'].contains(v['action']),
    );
    return AlertDialog(
      title: Text(l10n.scheduleReview),
      content: SizedBox(
        width: 560,
        height: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                for (final e in labels.entries)
                  Text(
                    '${e.value} ${changes.where((c) => c["action"] == e.key).length}',
                  ),
              ],
            ),
            if (calendar)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l10n.scheduleWindow,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            if (changes.isEmpty) Text(l10n.scheduleEmptyChanges),
            Expanded(
              child: ListView.builder(
                itemCount: changes.length,
                itemBuilder: (_, i) {
                  final change = changes[i];
                  final item = change['item'] ?? change;
                  final from = calendar
                      ? date(change['before'] ?? {})
                      : change['previous'] ?? '';
                  final to = calendar ? date(item) : change['due'] ?? '';
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(item['title']),
                    subtitle: Text(
                      [
                        if (from != '' && from != to) from,
                        if (to != '') to,
                        if (change['note'] != null) change['note'],
                      ].join(' → '),
                    ),
                    trailing: Text(labels[change['action']] ?? ''),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          onPressed: changed ? () => Navigator.pop(context, true) : null,
          child: Text(l10n.scheduleApply),
        ),
      ],
    );
  }
}
