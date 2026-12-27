import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

class DeskTrustPage extends StatefulWidget {
  const DeskTrustPage({super.key, required this.api});
  final Api api;

  @override
  State<DeskTrustPage> createState() => _DeskTrustPageState();
}

class _DeskTrustPageState extends State<DeskTrustPage> {
  Map? status;
  List<Map> receipts = [];
  int unreadableReceipts = 0;
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({String? mode, String? course}) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      const path = '/api/desk-bridge/trust';
      final result = mode == null
          ? await widget.api.get(path)
          : await widget.api.put(path, {'mode': mode, 'course': ?course});
      if (mounted) setState(() => status = result as Map);
      final history = await widget.api.get('/api/desk-bridge/receipts', {'diagnostics': '1'});
      final rows = history is Map ? history['receipts'] : history;
      if (mounted && rows is List) {
        setState(() {
          receipts = rows.whereType<Map>().toList();
          unreadableReceipts = history is Map ? history['unreadable_count'] as int? ?? 0 : 0;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = errorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final policy = status?['policy'] as Map?;
    final mode = policy?['mode'];
    final entries =
        (status?['recent'] as List?)?.whereType<Map>() ?? const <Map>[];
    final app = context.read<AppState?>();
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.deskTrustTitle),
        actions: [
          IconButton(
            tooltip: l10n.commonRefresh,
            icon: const Icon(Icons.refresh),
            onPressed: busy ? null : () => _load(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(Space.lg),
        children: [
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (policy == null && busy) const LinearProgressIndicator(),
          if (policy != null) ...[
            RadioGroup<String>(
              groupValue: mode as String?,
              onChanged: (v) {
                if (!busy && v != null && v != mode) _load(mode: v);
              },
              child: Column(
                children: [
                  for (final (id, title, body) in [
                    ('ask', l10n.deskTrustAsk, l10n.deskTrustAskHelp),
                    (
                      'canvas',
                      l10n.deskTrustCanvasMode,
                      l10n.deskTrustCanvasHelp,
                    ),
                    ('full', l10n.deskTrustFull, l10n.deskTrustFullHelp),
                  ])
                    RadioListTile<String>(
                      value: id,
                      enabled: !busy,
                      title: Text(title),
                      subtitle: Text(body),
                    ),
                ],
              ),
            ),
            if (mode == 'canvas') ...[
              if (policy['canvas'] case final String id)
                ListTile(title: Text(l10n.deskTrustTarget), subtitle: Text(id)),
              for (final id in {
                ...?(status?['courses'] as List?)?.whereType<String>(),
                if (policy['course'] case final String saved) saved,
              })
                CheckboxListTile(
                  value: policy['course'] == id,
                  title: Text(
                    l10n.deskTrustCourse(app?.course(id)?.title ?? id),
                  ),
                  onChanged: busy
                      ? null
                      : (on) => _load(
                          mode: 'canvas',
                          course: on == true ? id : null,
                        ),
                ),
            ],
            Text(l10n.deskTrustConsentHelp),
            const SizedBox(height: Space.md),
            FilledButton.tonalIcon(
              onPressed: busy ? null : () => _load(mode: 'ask'),
              icon: const Icon(Icons.lock_reset),
              label: Text(l10n.deskTrustRevoke),
            ),
            const Divider(),
            Text(
              l10n.deskTrustRecent,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (unreadableReceipts > 0) Text(l10n.deskUnreadableReceipts(unreadableReceipts)),
            for (final receipt in receipts)
              ListTile(
                title: Text('${receipt['action']}'),
                subtitle: Text('${receipt['canvas_id'] ?? ''}'),
                trailing: receipt['undone'] == true ? const Icon(Icons.check) : TextButton(
                  onPressed: busy ? null : () async {
                    try {
                      final out = await widget.api.post('/api/desk-actions/${receipt['receipt_id']}/undo');
                      if (!mounted||!context.mounted) return;
                      if (out is Map && out['retained'] is List && (out['retained'] as List).isNotEmpty) {
                        showToast(context, '${l10n.deskRetained} · ${(out['retained'] as List).join(', ')}', kind: ToastKind.warning);
                      }
                      await _load();
                    } catch (e) { if (mounted) setState(() => error = errorText(e)); }
                  },
                  child: Text(l10n.commonUndo),
                ),
              ),
            if (entries.isEmpty && receipts.isEmpty) Text(l10n.deskTrustEmpty),
            for (final e in entries)
              ListTile(
                title: Text('${e['action']} · ${e['result']}'),
                subtitle: Text(
                  [
                    if (e['target'] != '') e['target'],
                    if (e['summary'] case final String summary) summary,
                    _localTime(e['time']),
                  ].join('  '),
                ),
              ),
          ],
        ],
      ),
    );
  }

  String _localTime(dynamic value) {
    final t = DateTime.tryParse('$value')?.toLocal();
    if (t == null) return '';
    final l = MaterialLocalizations.of(context);
    return '${l.formatShortDate(t)} ${l.formatTimeOfDay(TimeOfDay.fromDateTime(t))}';
  }
}
