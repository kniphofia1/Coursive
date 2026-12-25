import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/pickers.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';
import 'plugin_consent.dart';
import 'plugin_controls.dart';

class PluginSourceDialog extends StatefulWidget {
  const PluginSourceDialog({super.key});
  @override
  State<PluginSourceDialog> createState() => _SourceDialogState();
}

class _SourceDialogState extends State<PluginSourceDialog> {
  final _text = TextEditingController();
  int _kind = 0;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _source => switch (_kind) {
    0 => 'path:${_text.text.trim()}',
    1 => 'npm:${_text.text.trim()}',
    _ => 'git:${_text.text.trim()}',
  };

  @override
  Widget build(BuildContext context) {
    final hints = [
      '/home/me/my-plugin',
      '@scope/coursive-plugin@1.0.0',
      'https://github.com/me/plugin#v1.0.0',
    ];
    return AlertDialog(
      title: Text(l10n.pluginsInstallOther),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<int>(
              segments: [
                ButtonSegment(
                  value: 0,
                  label: Text(l10n.commonFolder),
                  icon: Icon(Icons.folder_outlined),
                ),
                ButtonSegment(value: 1, label: Text('npm')),
                ButtonSegment(value: 2, label: Text('Git')),
              ],
              selected: {_kind},
              onSelectionChanged: (s) => setState(() => _kind = s.first),
            ),
            const SizedBox(height: Space.lg),
            TextField(
              controller: _text,
              autofocus: true,
              decoration: InputDecoration(
                hintText: hints[_kind],
                helperText: _kind == 0 ? null : l10n.pluginsPinnedVersion,
                suffixIcon: _kind == 0
                    ? IconButton(
                        tooltip: l10n.pickerChooseFolder,
                        icon: const Icon(Icons.folder_open_outlined),
                        onPressed: () async {
                          final dir = await pickDirectory(
                            context,
                            initial: _text.text.trim(),
                          );
                          if (dir != null) _text.text = dir;
                        },
                      )
                    : null,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
        ListenableBuilder(
          listenable: _text,
          builder: (context, _) => FilledButton(
            onPressed: _text.text.trim().isEmpty
                ? null
                : () {
                    final nav = Navigator.of(context);
                    final source = _source;
                    nav.pop();
                    installPlugin(nav.context, source);
                  },
            child: Text(l10n.commonNext),
          ),
        ),
      ],
    );
  }
}

class PluginCatalogsDialog extends StatefulWidget {
  const PluginCatalogsDialog({super.key});
  @override
  State<PluginCatalogsDialog> createState() => _CatalogsDialogState();
}

class _CatalogsDialogState extends State<PluginCatalogsDialog> {
  final _url = TextEditingController();
  List<Map<String, dynamic>> _catalogs = [];
  List _errors = [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final c = await context.read<PluginStore>().catalog();
      if (!mounted) return;
      setState(() {
        _catalogs = [
          for (final x in jsonList(c['catalogs']))
            (x as Map).cast<String, dynamic>(),
        ];
        _errors = jsonList(c['errors']);
      });
    } catch (e) {
      if (mounted) showToast(context, pluginErr(e), kind: ToastKind.error);
    }
  }

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
      await _load();
    } catch (e) {
      if (mounted) showToast(context, pluginErr(e), kind: ToastKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = context.read<PluginStore>();
    final cs = Theme.of(context).colorScheme;
    return AlertDialog(
      title: Text(l10n.pluginsCatalog),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.verified_rounded),
              title: Text(l10n.pluginsOfficial),
              subtitle: Text(l10n.pluginsBundled),
            ),
            for (final c in _catalogs)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.public_rounded),
                title: Text(
                  '${c['url']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: _errors.any((e) => e is Map && e['url'] == c['url'])
                    ? Text(
                        l10n.pluginsLoadFailed(
                          (_errors.firstWhere(
                            (e) => e is Map && e['url'] == c['url'],
                          ) as Map)['error'],
                        ),
                        style: TextStyle(color: cs.error),
                      )
                    : null,
                trailing: IconButton(
                  tooltip: l10n.commonRemove,
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: _busy
                      ? null
                      : () => _run(() => store.removeCatalog('${c['url']}')),
                ),
              ),
            const SizedBox(height: Space.sm),
            TextField(
              controller: _url,
              decoration: InputDecoration(
                hintText: l10n.pluginsCatalogHint,
                suffixIcon: IconButton(
                  tooltip: l10n.commonAdd,
                  icon: const Icon(Icons.add_rounded),
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          await store.addCatalog(_url.text.trim());
                          _url.clear();
                        }),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonFinished),
        ),
      ],
    );
  }
}

/// Fetches [source], asks for consent with the exact permissions, installs.
