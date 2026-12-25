import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../settings/settings_common.dart';

/// Opens 下载线路; [changed] runs after the choice or the speed test
/// changes, so a market can read the index again.
Future<void> openMirrors(BuildContext context, {VoidCallback? changed}) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => MirrorsPage(changed: changed)));

/// 插件 → 下载线路: the GitHub mirrors the plugin index and plugin packages
/// download through, the last speed test of each, and the choice between
/// 自动 and one mirror. The daemon checks what every route brings, so a
/// mirror can only make a download faster.
/// Contract: docs/specs/0025-plugin-marketplace.md
class MirrorsPage extends StatefulWidget {
  const MirrorsPage({super.key, this.changed, this.api});
  final VoidCallback? changed;

  /// For tests; default to the app's daemon connection.
  final ApiCall? api;

  @override
  State<MirrorsPage> createState() => _MirrorsPageState();
}

class _MirrorsPageState extends State<MirrorsPage> {
  static const _path = '/api/sources/market/mirrors';
  Map<String, dynamic>? _st;
  Object? _error;
  bool _busy = false, _testing = false;
  final _name = TextEditingController();
  final _template = TextEditingController();

  ApiCall get _call => widget.api ?? context.read<AppState>().api.call;

  @override
  void initState() {
    super.initState();
    _name.addListener(_rebuild);
    _template.addListener(_rebuild);
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _template.dispose();
    super.dispose();
  }

  void _rebuild() => setState(() {});

  Future<void> _load() async {
    try {
      final r = await _call('GET', _path);
      if (!mounted) return;
      setState(() {
        _st = (r as Map).cast<String, dynamic>();
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Sends a request whose reply is the new state.
  Future<bool> _apply(String method, String path, [Object? body]) async {
    setState(() => _busy = true);
    try {
      final r = await _call(method, path, body);
      if (!mounted) return false;
      setState(() => _st = (r as Map).cast<String, dynamic>());
      widget.changed?.call();
      return true;
    } catch (e) {
      if (mounted) showToast(context, e is ApiError ? e.message : '$e', kind: ToastKind.error);
      return false;
    } finally {
      if (mounted) setState(() => _busy = _testing = false);
    }
  }

  void _test() {
    setState(() => _testing = true);
    _apply('POST', '$_path/test');
  }

  List<Map<String, dynamic>> get _mirrors => [for (final m in jsonList(_st?['mirrors'])) (m as Map).cast<String, dynamic>()];

  List<Map<String, dynamic>> get _custom => [
        for (final m in _mirrors)
          if (m['custom'] == true) {'id': m['id'], 'name': m['name'], 'template': m['template'], 'kinds': m['kinds']},
      ];

  Future<bool> _put(String mode, List<Map<String, dynamic>> custom) => _apply('PUT', _path, {'mode': mode, 'custom': custom});

  void _pick(String? id) {
    if (id != null && id != _st?['mode']) _put(id, _custom);
  }

  Future<void> _add() async {
    final ids = {for (final m in _mirrors) '${m['id']}'};
    var n = 1;
    while (ids.contains('custom-$n')) {
      n++;
    }
    final template = _template.text.trim();
    // A template by owner and repo serves raw files only.
    final kinds = template.contains('{owner}') ? ['raw'] : ['raw', 'release', 'archive'];
    final ok = await _put('${_st?['mode'] ?? 'auto'}', [
      ..._custom,
      {'id': 'custom-$n', 'name': _name.text.trim(), 'template': template, 'kinds': kinds},
    ]);
    if (ok) {
      _name.clear();
      _template.clear();
    }
  }

  void _remove(String id) {
    final mode = '${_st?['mode']}';
    _put(mode == id ? 'auto' : mode, [for (final m in _custom) if (m['id'] != id) m]);
  }

  @override
  Widget build(BuildContext context) {
    final st = _st;
    if (st == null) {
      return Scaffold(
        appBar: AppBar(title: Text(l10n.sourcesMirrorsTitle)),
        body: _error == null ? const CenteredLoader() : ErrorState(error: _error!, onRetry: _load),
      );
    }
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final test = (st['test'] as Map?)?.cast<String, dynamic>();
    final results = {
      for (final r in jsonList(test?['results'])) '${(r as Map)['id']}': r.cast<String, dynamic>(),
    };
    final at = DateTime.tryParse('${test?['at'] ?? ''}');
    final names = {for (final m in _mirrors) '${m['id']}': '${m['name']}'};
    final mode = '${st['mode'] ?? 'auto'}';
    final using = names['${st['using'] ?? ''}'];
    final ready = _name.text.trim().isNotEmpty && _template.text.trim().startsWith('https://');

    Widget status(String id, bool custom) {
      final r = results[id];
      var (text, color) = (l10n.sourcesMirrorsUntested, cs.onSurfaceVariant);
      if (r != null && r['ok'] == true) {
        text = l10n.sourcesMirrorsResult((r['latency_ms'] as num?)?.toInt() ?? 0, fmtSpeed((r['speed'] as num?) ?? 0));
      } else if (r != null) {
        (text, color) = (l10n.sourcesMirrorsFailed('${r['error'] ?? ''}'), cs.error);
      }
      return Text(custom ? '${l10n.sourcesMirrorsCustom} · $text' : text, style: tt.bodyMedium?.copyWith(color: color));
    }

    return SettingsSubpage(
      title: l10n.sourcesMirrorsTitle,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xs),
          child: Text(l10n.sourcesMirrorsBody, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, height: 1.6)),
        ),
        SettingsGroup(
          title: l10n.sourcesMirrorsChoice,
          icon: Icons.route_outlined,
          padding: const EdgeInsets.fromLTRB(0, Space.md, 0, Space.sm),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.xl, 0, Space.lg, Space.sm),
              child: Row(children: [
                Expanded(
                  child: Text(at == null ? l10n.sourcesMirrorsUntested : l10n.sourcesMirrorsTestedAt(fmtRelative(at.toLocal())),
                      style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : _test,
                  icon: _testing
                      ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.speed_rounded),
                  label: Text(_testing ? l10n.sourcesMirrorsTesting : l10n.sourcesMirrorsTest),
                ),
              ]),
            ),
            RadioGroup<String>(
              groupValue: mode,
              onChanged: _busy ? (_) {} : _pick,
              child: Column(children: [
                RadioListTile<String>(
                  value: 'auto',
                  enabled: !_busy,
                  title: Text(l10n.sourcesMirrorsAuto),
                  subtitle: Text(mode == 'auto' && using != null ? l10n.sourcesMirrorsUsing(using) : l10n.sourcesMirrorsAutoBody),
                ),
                for (final m in _mirrors)
                  RadioListTile<String>(
                    value: '${m['id']}',
                    enabled: !_busy,
                    title: Text('${m['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: status('${m['id']}', m['custom'] == true),
                    secondary: m['custom'] == true
                        ? IconButton(
                            tooltip: l10n.commonRemove,
                            onPressed: _busy ? null : () => _remove('${m['id']}'),
                            icon: const Icon(Icons.delete_outline_rounded),
                          )
                        : null,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
              ]),
            ),
          ],
        ),
        SettingsGroup(
          title: l10n.sourcesMirrorsAdd,
          icon: Icons.add_rounded,
          children: [
            TextField(
              controller: _name,
              decoration: InputDecoration(border: const OutlineInputBorder(), labelText: l10n.sourcesMirrorsName),
            ),
            const SizedBox(height: Space.md),
            TextField(
              controller: _template,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                border: const OutlineInputBorder(),
                labelText: l10n.sourcesMirrorsTemplate,
                hintText: 'https://example.com/{url}',
                helperText: l10n.sourcesMirrorsTemplateHelper('{url}'),
              ),
            ),
            const SizedBox(height: Space.md),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _busy || !ready ? null : _add,
                icon: const Icon(Icons.add_rounded),
                label: Text(l10n.commonAdd),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
