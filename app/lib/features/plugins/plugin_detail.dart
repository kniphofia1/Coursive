import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api.dart';
import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/plugin_glyph.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_presentation.dart' show askInSheet;
import 'plugin_views.dart';
import '../../l10n/l10n.dart';
import 'plugin_controls.dart';
import 'plugin_market_cards.dart';
import 'plugin_consent.dart';
import 'plugin_settings_form.dart';

class PluginDetailPage extends StatelessWidget {
  const PluginDetailPage({super.key, required this.entry, this.onChanged});
  final Map<String, dynamic> entry;
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: PluginDetailView(
      entry: entry,
      onChanged: onChanged,
      // A plugin that is in no catalog has nothing left to show once removed.
      onUninstalled: entry['catalog'] == null
          ? () => Navigator.pop(context)
          : null,
    ),
  );
}

/// What a plugin does, what it may do, where it appears and its settings.
class PluginDetailView extends StatefulWidget {
  const PluginDetailView({
    super.key,
    required this.entry,
    this.embedded = false,
    this.onClose,
    this.onChanged,
    this.onUninstalled,
  });

  /// A catalog listing or an installed plugin.
  final Map<String, dynamic> entry;

  /// Shown in the pane beside a list rather than as its own page.
  final bool embedded;
  final VoidCallback? onClose, onChanged, onUninstalled;
  @override
  State<PluginDetailView> createState() => _PluginDetailViewState();
}

class _PluginDetailViewState extends State<PluginDetailView> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() f) async {
    setState(() => _busy = true);
    try {
      await f();
    } catch (e) {
      if (mounted) showToast(context, pluginErr(e), kind: ToastKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    widget.onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final id = '${widget.entry['id']}';
    final installed = store.byId(id);
    final p = installed ?? widget.entry;
    final state = '${installed?['state'] ?? ''}';
    final update = installed != null && widget.entry['update'] == true;
    final source = widget.entry['source'];
    final perms = [
      for (final x in jsonList(p['permissions']))
        if (x is Map) x.cast<String, dynamic>(),
    ];
    final contributes =
        (p['contributes'] as Map?)?.cast<String, dynamic>() ?? const {};
    final places = [
      for (final a in jsonList(contributes['actions']))
        if (a is Map)
          (
            '${a['title']}',
            pluginSurfaceLabels['${a['surface']}'] ?? '${a['surface']}',
            a['icon'],
          ),
      for (final a in jsonList(contributes['noteViews']))
        if (a is Map)
          ('${a['title']}', l10n.pluginsContribAlternative, a['icon']),
      for (final a in jsonList(contributes['exporters']))
        if (a is Map)
          (
            '${a['title']}',
            l10n.pluginsContribExport(pluginScopeLabels['${a['scope']}'] ?? ''),
            a['icon'],
          ),
      for (final a in jsonList(contributes['pages']))
        if (a is Map) ('${a['title']}', l10n.pluginsContribPage, a['icon']),
    ];
    final pages = [
      for (final pg in jsonList(contributes['pages']))
        if (pg is Map) pg,
    ];
    final examples = jsonList(p['examples']);
    final schema = (p['settings'] as Map?)?.cast<String, dynamic>();
    final hasSettings =
        installed != null &&
        ((schema?['properties'] as Map?)?.isNotEmpty ?? false);
    final abilities = installed == null
        ? const []
        : [...jsonList(installed['tools']), ...jsonList(installed['skills'])];
    final official = p['official'] == true;
    final homepage = '${p['homepage'] ?? ''}';
    final tile = widget.embedded ? cs.surfaceContainer : cs.surfaceContainerLow;
    final pad = context.isCompact ? Space.lg : Space.xl;
    final meta = [
      official ? l10n.pluginsOfficial : '${p['author'] ?? ''}',
      if ('${p['version'] ?? ''}'.isNotEmpty) 'v${p['version']}',
      if (update) l10n.pluginsVersionAvailable(widget.entry['version']),
    ].where((s) => s.isNotEmpty).join(' · ');

    Widget section(
      String title,
      IconData icon,
      List<Widget> children,
    ) => Padding(
      padding: const EdgeInsets.only(top: Space.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: Space.xs, bottom: Space.sm),
            child: Row(
              children: [
                Icon(icon, size: 18, color: cs.primary),
                const SizedBox(width: Space.sm),
                Text(title, style: tt.titleSmall?.copyWith(color: cs.primary)),
              ],
            ),
          ),
          Material(
            color: tile,
            borderRadius: Corners.all(Corners.xl),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.lg,
                vertical: Space.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ],
      ),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(
        pad,
        widget.embedded ? Space.xl : Space.sm,
        pad,
        Space.xxxl,
      ),
      children: [
        ContentWidth(
          max: 760,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  PluginGlyph(
                    icon: p['icon'],
                    id: id,
                    size: widget.embedded ? 64 : 80,
                    muted: state == 'disabled',
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${p['title']}', style: tt.headlineSmall),
                        const SizedBox(height: Space.xs),
                        Wrap(
                          spacing: Space.sm,
                          runSpacing: Space.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (installed != null)
                              PluginPluginPill(
                                plugin: installed,
                                update: update,
                              ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (official) ...[
                                  Icon(
                                    Icons.verified_rounded,
                                    size: 16,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: Space.xs),
                                ],
                                Text(
                                  meta,
                                  style: tt.bodyMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (installed != null && state != 'needs_consent')
                    Tooltip(
                      message: installed['enabled'] == true
                          ? l10n.commonDisable
                          : l10n.commonEnable,
                      child: Switch(
                        value: installed['enabled'] == true,
                        onChanged: _busy
                            ? null
                            : (v) =>
                                  _run(() => store.update(id, {'enabled': v})),
                      ),
                    ),
                  if (widget.onClose != null)
                    IconButton(
                      tooltip: l10n.commonClose,
                      onPressed: widget.onClose,
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
              ),
              const SizedBox(height: Space.lg),
              Text('${p['summary']}', style: tt.bodyLarge),
              const SizedBox(height: Space.lg),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  if (installed == null)
                    FilledButton.icon(
                      onPressed: _busy || source == null
                          ? null
                          : () => _run(() => installPlugin(context, '$source')),
                      icon: const Icon(Icons.download_rounded),
                      label: Text(l10n.commonInstall),
                    ),
                  if (state == 'needs_consent')
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _consentUpdate(context, installed!),
                      icon: const Icon(Icons.verified_user_outlined),
                      label: Text(l10n.pluginsReviewGrant),
                    ),
                  if (update)
                    FilledButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _run(() => installPlugin(context, '$source')),
                      icon: const Icon(Icons.upgrade_rounded),
                      label: Text(l10n.memoryUpdated),
                    ),
                  if (state == 'enabled')
                    for (final pg in pages)
                      FilledButton.tonalIcon(
                        onPressed: () => runPluginEntry(
                          context,
                          PluginEntry(installed!, 'pages', pg),
                          const {},
                        ),
                        icon: Icon(pluginIcon(pg['icon'])),
                        label: Text('${pg['title']}'),
                      ),
                  if (installed != null)
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _uninstall(context, installed),
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text(l10n.commonUninstall),
                    ),
                  if (homepage.startsWith('https://'))
                    TextButton.icon(
                      onPressed: () => launchUrl(Uri.parse(homepage)),
                      icon: const Icon(Icons.open_in_new_rounded),
                      label: Text(l10n.pluginsHomepage),
                    ),
                ],
              ),
              if (state == 'error')
                Padding(
                  padding: const EdgeInsets.only(top: Space.lg),
                  child: Container(
                    padding: const EdgeInsets.all(Space.md),
                    decoration: BoxDecoration(
                      color: cs.errorContainer,
                      borderRadius: Corners.all(Corners.lg),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.error_outline_rounded,
                          color: cs.onErrorContainer,
                        ),
                        const SizedBox(width: Space.sm),
                        Expanded(
                          child: SelectableText(
                            '${installed?['error']}',
                            style: tt.bodySmall?.copyWith(
                              color: cs.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if ('${p['description'] ?? ''}'.isNotEmpty) ...[
                const SizedBox(height: Space.xl),
                Text(
                  '${p['description']}',
                  style: tt.bodyLarge?.copyWith(
                    height: 1.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
              if (examples.isNotEmpty) ...[
                const SizedBox(height: Space.xl),
                Text(
                  state == 'enabled'
                      ? l10n.pluginsTryAsking
                      : l10n.pluginsTryAfterEnable,
                  style: tt.titleSmall,
                ),
                const SizedBox(height: Space.sm),
                Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    for (final e in examples)
                      if (state == 'enabled')
                        ActionChip(
                          avatar: const Icon(
                            Icons.auto_awesome_outlined,
                            size: 18,
                          ),
                          label: Text('$e'),
                          onPressed: () => askInSheet(context, '$e'),
                        )
                      else
                        Chip(
                          avatar: const Icon(
                            Icons.format_quote_rounded,
                            size: 18,
                          ),
                          label: Text('$e'),
                        ),
                  ],
                ),
              ],
              if (abilities.isNotEmpty)
                section(l10n.pluginsCapabilities, Icons.auto_awesome_outlined, [
                  for (final t in jsonList(installed!['tools']))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.build_outlined),
                      title: Text('${(t as Map)['label']}'),
                      subtitle: Text('${t['name']}'),
                    ),
                  for (final k in jsonList(installed['skills']))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.menu_book_outlined),
                      title: Text('${(k as Map)['name']}'),
                      subtitle: '${k['description'] ?? ''}'.isEmpty
                          ? null
                          : Text('${k['description']}'),
                    ),
                ]),
              if (places.isNotEmpty)
                section(l10n.pluginsAppearsIn, Icons.widgets_outlined, [
                  for (final (title, where, icon) in places)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(pluginIcon(icon)),
                      title: Text(title),
                      subtitle: Text(where),
                    ),
                ]),
              section(l10n.pluginsPermissions, Icons.shield_outlined, [
                if (perms.isEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.lock_outline_rounded),
                    title: Text(l10n.pluginsNoPermissions),
                    subtitle: Text(l10n.pluginsGuidanceOnly),
                  )
                else
                  for (final x in perms)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        permissionIcons[x['id']] ?? Icons.key_outlined,
                        color: sensitivePermissions.contains(x['id'])
                            ? cs.tertiary
                            : null,
                      ),
                      title: Text('${x['label']}'),
                      subtitle: x['detail'] == null
                          ? null
                          : Text('${x['detail']}'),
                    ),
              ]),
              if (hasSettings)
                section(l10n.commonSettings, Icons.tune_rounded, [
                  PluginSettingsForm(
                    key: ValueKey('$id-${installed['version']}'),
                    schema: schema!,
                    values:
                        (installed['settings_values'] as Map?)
                            ?.cast<String, dynamic>() ??
                        const {},
                    onSave: (v) => _run(() async {
                      await store.update(id, {'settings': v});
                      if (context.mounted) {
                        showToast(
                          context,
                          l10n.pluginsSettingsSaved,
                          kind: ToastKind.success,
                        );
                      }
                    }),
                  ),
                ]),
              const SizedBox(height: Space.xl),
              Wrap(
                spacing: Space.lg,
                runSpacing: Space.xs,
                children: [
                  if ('${p['license'] ?? ''}'.isNotEmpty)
                    Text(
                      l10n.commonLicense(p['license']),
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  if ('${p['source'] ?? ''}'.isNotEmpty)
                    Text(
                      l10n.pluginsSource(p['source']),
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _consentUpdate(
    BuildContext context,
    Map<String, dynamic> p,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => ConsentDialog(
        preview: {
          'official': p['official'],
          'source': p['source'],
          'manifest': p,
          'update': {
            'from': p['version'],
            'added_permissions': [
              for (final x in jsonList(p['needs_permissions']))
                (x as Map)['id'],
            ],
          },
        },
      ),
    );
    if (ok == true && context.mounted) {
      await _run(
        () => context.read<PluginStore>().update('${p['id']}', {'grant': true}),
      );
    }
  }

  Future<void> _uninstall(BuildContext context, Map<String, dynamic> p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.pluginsUninstallTitle(p['title'])),
        content: Text(l10n.pluginsUninstallBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.commonUninstall),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final store = context.read<PluginStore>();
    await _run(() async {
      await store.uninstall('${p['id']}');
      widget.onUninstalled?.call();
    });
  }
}

/// A form for a manifest's settings schema (the JSON Schema subset).
