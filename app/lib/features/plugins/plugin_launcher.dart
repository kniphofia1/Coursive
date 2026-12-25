import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/plugins.dart';
import '../../core/plugin_navigation.dart';
import '../../theme/tokens.dart';
import '../../widgets/plugin_glyph.dart';
import 'plugin_views.dart';
import '../../l10n/l10n.dart';

// The 插件 tab: discover, install and manage plugins
// (docs/specs/0004-plugin-platform.md).

/// Lists the pages contributed by active plugins and opens them through the
/// host outlet. This is the mobile extension center and the desktop launcher
/// until the rail learns to pin plugin pages.
class PluginPageLauncher extends StatelessWidget {
  const PluginPageLauncher({super.key, required this.store});

  final PluginStore store;

  @override
  Widget build(BuildContext context) {
    final registry = context.watch<PluginNavigationRegistry?>();
    final pages = <(PluginEntry, PluginPageContribution)>[];
    for (final entry in store.entries('pages')) {
      final page = PluginPageContribution.fromEntry(entry);
      // Legacy action pages are invoked directly. Document pages must match
      // the contribution accepted by the running host.
      final active = registry != null && page.hostRendered
          ? registry.currentPage(page)
          : page;
      if (active != null) pages.add((entry, active));
    }
    if (pages.isEmpty) return const SizedBox.shrink();
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.md, 0, Space.sm),
          child: Text(
            l10n.pluginPages,
            style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
        for (final (entry, page) in pages)
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: Space.md),
            leading: Icon(pluginIcon(page.icon), color: cs.primary),
            title: Text(page.title),
            subtitle: Text(
              page.pluginId,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => page.hostRendered
                ? Navigator.of(context, rootNavigator: true).push(
                    MaterialPageRoute(
                      builder: (_) => PluginPageOutlet(page: page),
                    ),
                  )
                : runPluginEntry(context, entry, const {}),
          ),
      ],
    );
  }
}
