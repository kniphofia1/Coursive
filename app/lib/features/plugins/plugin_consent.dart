import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/plugin_glyph.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';
import 'plugin_controls.dart';

Future<bool> installPlugin(BuildContext context, String source) async {
  final store = context.read<PluginStore>();
  final nav = Navigator.of(context, rootNavigator: true);
  Map<String, dynamic> preview;
  showDialog(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => _Busy(label: l10n.pluginsFetching),
  );
  try {
    preview = await store.preview(source);
  } catch (e) {
    nav.pop();
    if (context.mounted) {
      showToast(
        context,
        l10n.pluginsFetchFailed(pluginErr(e)),
        kind: ToastKind.error,
      );
    }
    return false;
  }
  nav.pop();
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (_) => ConsentDialog(preview: preview),
  );
  if (ok != true || !context.mounted) return false;
  final added = jsonList((preview['update'] as Map?)?['added_permissions'])
      .cast<String>();
  if (added.isNotEmpty) {
    final permissions = jsonList((preview['manifest'] as Map)['permissions'])
        .whereType<Map>();
    final grant = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialog) => AlertDialog(
        title: Text(
          l10n.pluginsUpdateTitle('${(preview['manifest'] as Map)['title']}'),
        ),
        content: SingleChildScrollView(
          child: Text(
            [
              l10n.pluginsReviewAdditionalPermissions,
              for (final p in permissions)
                if (added.contains(p['id']))
                  "${p['label']} ${p['detail'] ?? ''}".trim(),
            ].join('\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.pluginsReviewGrant),
          ),
        ],
      ),
    );
    if (grant != true || !context.mounted) return false;
  }
  showDialog(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => _Busy(label: l10n.pluginsInstalling),
  );
  try {
    final p = await store.confirm('${preview['token']}', added: added);
    nav.pop();
    if (context.mounted) {
      showToast(
        context,
        p['state'] == 'error'
            ? l10n.pluginsInstalledLoadFailed(p['error'])
            : l10n.pluginsInstalledToast(p['title']),
        kind: p['state'] == 'error' ? ToastKind.error : ToastKind.success,
      );
    }
    return true;
  } catch (e) {
    nav.pop();
    if (context.mounted) {
      showToast(
        context,
        l10n.pluginsInstallFailed(pluginErr(e)),
        kind: ToastKind.error,
      );
    }
    return false;
  }
}

class _Busy extends StatelessWidget {
  const _Busy({required this.label});
  final String label;
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: AlertDialog(
      content: Row(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(width: Space.xl),
          Expanded(child: Text(label)),
        ],
      ),
    ),
  );
}

/// Lists exactly what an install or update grants before anything happens.
class ConsentDialog extends StatelessWidget {
  const ConsentDialog({super.key, required this.preview});
  final Map<String, dynamic> preview;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final m = (preview['manifest'] as Map).cast<String, dynamic>();
    final update = preview['update'] as Map?;
    final added = {
      for (final p in jsonList(update?['added_permissions'])) '$p',
    };
    final perms = [
      for (final p in jsonList(m['permissions']))
        (p as Map).cast<String, dynamic>(),
    ];
    final official = preview['official'] == true;
    final community = preview['community'] == true;
    return AlertDialog(
      icon: PluginGlyph(icon: m['icon'], size: 56),
      title: Text(
        update == null
            ? l10n.pluginsInstallTitle(m['title'])
            : l10n.pluginsUpdateTitle(m['title']),
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                [
                  if (official)
                    l10n.pluginsOfficial
                  else if ('${m['author'] ?? ''}'.isNotEmpty)
                    '${m['author']}',
                  'v${m['version']}',
                  if (update != null)
                    l10n.pluginsCurrentVersion(update['from']),
                ].join(' · '),
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              if (!official) ...[
                const SizedBox(height: Space.lg),
                Container(
                  padding: const EdgeInsets.all(Space.md),
                  decoration: BoxDecoration(
                    color: cs.tertiaryContainer,
                    borderRadius: BorderRadius.circular(Corners.md),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.shield_outlined,
                        size: 18,
                        color: cs.onTertiaryContainer,
                      ),
                      const SizedBox(width: Space.sm),
                      Expanded(
                        child: Text(
                          community
                              ? l10n.pluginsCommunityWarning
                              : l10n.pluginsThirdPartyWarning(
                                  preview['source'],
                                ),
                          style: tt.bodySmall?.copyWith(
                            color: cs.onTertiaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: Space.lg),
              Text(
                perms.isEmpty
                    ? l10n.pluginsNoPermissions
                    : l10n.pluginsWillBeAble,
                style: tt.titleSmall,
              ),
              for (final p in perms)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(
                    permissionIcons[p['id']] ?? Icons.key_outlined,
                    color: sensitivePermissions.contains(p['id'])
                        ? cs.tertiary
                        : cs.onSurfaceVariant,
                  ),
                  title: Text(
                    '${p['label']}',
                    style: sensitivePermissions.contains(p['id'])
                        ? tt.bodyMedium?.copyWith(fontWeight: FontWeight.w600)
                        : null,
                  ),
                  subtitle: p['detail'] == null ? null : Text('${p['detail']}'),
                  trailing: added.contains(p['id'])
                      ? Text(
                          l10n.pluginsNewPermissions,
                          style: tt.labelSmall?.copyWith(color: cs.tertiary),
                        )
                      : null,
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(update == null ? l10n.commonInstall : l10n.memoryUpdated),
        ),
      ],
    );
  }
}

/// One plugin on its own page, pushed over the list on narrow windows.
