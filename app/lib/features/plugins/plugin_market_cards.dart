import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/horizontal_scroller.dart';
import '../../widgets/selection.dart';
import '../../widgets/plugin_glyph.dart';
import '../sources/source_mirrors.dart';
import '../../l10n/l10n.dart';
import 'plugin_catalog_dialogs.dart';
import 'plugin_controls.dart';

class PluginSourcesMenu extends StatelessWidget {
  const PluginSourcesMenu({
    super.key,
    required this.compact,
    required this.onChanged,
    required this.examples,
  });
  final VoidCallback examples;
  final bool compact;
  final Future<void> Function() onChanged;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final third = store.allowThirdParty;
    return MenuAnchor(
      alignmentOffset: const Offset(0, Space.xs),
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.lightbulb_outline, size: 20),
          onPressed: examples,
          child: Text(l10n.galleryTitle),
        ),
        CheckboxMenuButton(
          value: third,
          onChanged: store.ready
              ? (v) => pluginSetThirdParty(
                  context,
                  v ?? false,
                ).then((_) => onChanged())
              : null,
          child: Text(l10n.pluginsAllowThirdParty),
        ),
        const Divider(height: Space.sm),
        MenuItemButton(
          leadingIcon: const Icon(Icons.library_add_outlined, size: 20),
          onPressed: third
              ? () => showDialog(
                  context: context,
                  builder: (_) => const PluginCatalogsDialog(),
                ).then((_) => onChanged())
              : null,
          child: Text(l10n.pluginsCatalogs),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.drive_folder_upload_outlined, size: 20),
          onPressed: third
              ? () => showDialog(
                  context: context,
                  builder: (_) => const PluginSourceDialog(),
                )
              : null,
          child: Text(l10n.pluginsInstallFrom),
        ),
        const Divider(height: Space.sm),
        MenuItemButton(
          leadingIcon: const Icon(Icons.route_outlined, size: 20),
          onPressed: context.select<AppState, bool>((a) => a.connected)
              ? () => openMirrors(context, changed: onChanged)
              : null,
          child: Text(l10n.sourcesMirrors),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.refresh_rounded, size: 20),
          onPressed: onChanged,
          child: Text(l10n.commonRefresh),
        ),
      ],
      builder: (context, c, _) {
        void toggle() => c.isOpen ? c.close() : c.open();
        return compact
            ? IconButton.filledTonal(
                tooltip: l10n.pluginsSources,
                onPressed: toggle,
                icon: const Icon(Icons.tune_rounded),
              )
            : FilledButton.tonalIcon(
                onPressed: toggle,
                icon: const Icon(Icons.tune_rounded),
                label: Text(l10n.pluginsSourcesTab),
              );
      },
    );
  }
}

/// "已启用" / "需要授权" / "出错" / "已停用" / "可更新" as a small pill.
class PluginPluginPill extends StatelessWidget {
  const PluginPluginPill({
    super.key,
    required this.plugin,
    this.update = false,
  });
  final Map<String, dynamic> plugin;
  final bool update;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (label, bg, fg) = switch ('${plugin['state']}') {
      'needs_consent' => (
        l10n.pluginsNeedsGrant,
        cs.tertiaryContainer,
        cs.onTertiaryContainer,
      ),
      'error' => (l10n.pluginsErrored, cs.errorContainer, cs.onErrorContainer),
      'disabled' => (
        l10n.commonDisabled,
        cs.surfaceContainerHighest,
        cs.onSurfaceVariant,
      ),
      _ when update => (l10n.pluginsUpdatable, cs.primary, cs.onPrimary),
      _ => (l10n.commonEnabled, cs.primaryContainer, cs.onPrimaryContainer),
    };
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.sm,
        vertical: Space.xxs,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: Corners.all(Corners.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
          ),
          const SizedBox(width: Space.xs),
          Text(label, style: tt.labelMedium?.copyWith(color: fg)),
        ],
      ),
    );
  }
}

/// An installed plugin: a card with a switch on narrow windows ([card]), a
/// selectable row beside the detail pane otherwise.
class PluginInstalledRow extends StatelessWidget {
  const PluginInstalledRow({
    super.key,
    required this.plugin,
    required this.onTap,
    this.onLongPress,
    this.onToggle,
    this.card = false,
    this.update = false,
    this.selected = false,
    this.picked,
  });
  final Map<String, dynamic> plugin;
  final VoidCallback? onTap, onLongPress;
  final ValueChanged<bool>? onToggle;
  final bool card, update, selected;

  /// Whether the row is picked, while picking; null otherwise.
  final bool? picked;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final state = '${plugin['state']}';
    final error = state == 'error';
    return Semantics(
      selected: selected,
      child: Material(
        color: selected
            ? cs.secondaryContainer
            : card
            ? cs.surfaceContainerLow
            : Colors.transparent,
        borderRadius: Corners.all(card ? Corners.xl : Corners.lg),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              Space.md,
              Space.md,
              card ? Space.sm : Space.md,
              Space.md,
            ),
            child: Row(
              children: [
                AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.short4),
                  child: picked != null
                      ? SelectionMark(
                          key: const ValueKey('pick'),
                          selected: picked!,
                        )
                      : PluginGlyph(
                          icon: plugin['icon'],
                          id: plugin['id'],
                          size: 44,
                          muted: state == 'disabled',
                        ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              '${plugin['title']}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: tt.titleMedium?.copyWith(
                                color: state == 'disabled'
                                    ? cs.onSurfaceVariant
                                    : null,
                              ),
                            ),
                          ),
                          if (plugin['official'] == true) ...[
                            const SizedBox(width: Space.xs),
                            Icon(
                              Icons.verified_rounded,
                              size: 16,
                              color: cs.primary,
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: Space.xxs),
                      Text(
                        error ? '${plugin['error']}' : '${plugin['summary']}',
                        maxLines: card ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.bodyMedium?.copyWith(
                          color: error ? cs.error : cs.onSurfaceVariant,
                        ),
                      ),
                      if (pluginNeedsAttention(plugin) || update) ...[
                        const SizedBox(height: Space.xs),
                        PluginPluginPill(plugin: plugin, update: update),
                      ],
                    ],
                  ),
                ),
                if (onToggle != null)
                  Switch(value: plugin['enabled'] == true, onChanged: onToggle),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class PluginFeatured extends StatelessWidget {
  const PluginFeatured({
    super.key,
    required this.plugins,
    required this.onOpen,
  });
  final List<Map<String, dynamic>> plugins;
  final ValueChanged<Map<String, dynamic>> onOpen;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (plugins.length == 1) {
      return SizedBox(
        height: 220,
        child: _HeroCard(plugin: plugins.first, onOpen: onOpen),
      );
    }
    return SizedBox(
      height: 220,
      child: HorizontalScroller(
        carousel: true,
        builder: (c) => CarouselView.weighted(
          controller: c as CarouselController,
          flexWeights: const [3, 1],
          itemSnapping: true,
          backgroundColor: cs.surfaceContainer,
          shape: RoundedRectangleBorder(borderRadius: Corners.all(Corners.xl)),
          onTap: (i) => onOpen(plugins[i]),
          children: [
            for (final p in plugins)
              _HeroCard(plugin: p, onOpen: onOpen, inCarousel: true),
          ],
        ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({
    required this.plugin,
    required this.onOpen,
    this.inCarousel = false,
  });
  final Map<String, dynamic> plugin;
  final ValueChanged<Map<String, dynamic>> onOpen;
  final bool inCarousel;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final examples = jsonList(plugin['examples']);
    final body = Container(
      decoration: BoxDecoration(
        borderRadius: Corners.all(Corners.xl),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [cs.primaryContainer, cs.tertiaryContainer],
        ),
      ),
      padding: const EdgeInsets.all(Space.xl),
      child: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth > 420;
          return Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      l10n.pluginsFeatured,
                      style: tt.labelLarge?.copyWith(
                        color: cs.onPrimaryContainer.withValues(alpha: 0.8),
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    Text(
                      '${plugin['title']}',
                      style: tt.headlineSmall?.copyWith(
                        color: cs.onPrimaryContainer,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: Space.sm),
                    Flexible(
                      child: Text(
                        '${plugin['summary']}',
                        style: tt.bodyMedium?.copyWith(
                          color: cs.onPrimaryContainer,
                        ),
                        maxLines:
                            c.maxHeight >
                                MediaQuery.textScalerOf(context).scale(120)
                            ? 2
                            : 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (examples.isNotEmpty &&
                        c.maxHeight >
                            MediaQuery.textScalerOf(context).scale(150)) ...[
                      const SizedBox(height: Space.md),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: cs.surface.withValues(alpha: 0.6),
                          borderRadius: Corners.all(Corners.full),
                        ),
                        child: Text(
                          '“${examples.first}”',
                          style: tt.labelMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (wide) ...[
                const SizedBox(width: Space.xl),
                PluginGlyph(
                  icon: plugin['icon'],
                  size: 112,
                  color: cs.surface.withValues(alpha: 0.7),
                  onColor: cs.primary,
                ),
              ],
            ],
          );
        },
      ),
    );
    if (inCarousel) return body;
    return Material(
      color: Colors.transparent,
      borderRadius: Corners.all(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: () => onOpen(plugin), child: body),
    );
  }
}

class PluginMarketCard extends StatelessWidget {
  const PluginMarketCard({
    super.key,
    required this.plugin,
    required this.installed,
    required this.selected,
    required this.onTap,
    required this.onInstall,
  });
  final Map<String, dynamic> plugin;
  final bool installed, selected;
  final VoidCallback onTap, onInstall;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final update = plugin['update'] == true;
    final official = plugin['official'] == true;
    final cats = jsonList(plugin['categories'])
        .map((c) => pluginCategories['$c'])
        .whereType<String>()
        .take(2);
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? cs.surfaceContainer : cs.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: Corners.all(Corners.xl),
          side: selected
              ? BorderSide(color: cs.primary, width: 2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: SizedBox(
              height: 148,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      PluginGlyph(
                        icon: plugin['icon'],
                        id: plugin['id'],
                        size: 48,
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${plugin['title']}',
                              style: tt.titleMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: Space.xxs),
                            Row(
                              children: [
                                if (official) ...[
                                  Icon(
                                    Icons.verified_rounded,
                                    size: 14,
                                    color: cs.primary,
                                  ),
                                  const SizedBox(width: Space.xxs),
                                ],
                                Flexible(
                                  child: Text(
                                    official
                                        ? l10n.pluginsOfficial
                                        : '${plugin['author'] ?? plugin['catalog'] ?? ''}',
                                    style: tt.labelMedium?.copyWith(
                                      color: cs.onSurfaceVariant,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                  Expanded(
                    child: Text(
                      '${plugin['summary']}',
                      style: tt.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Row(
                    children: [
                      for (final c in cats)
                        Padding(
                          padding: const EdgeInsets.only(right: Space.xs),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.sm,
                              vertical: Space.xxs,
                            ),
                            decoration: BoxDecoration(
                              color: cs.surfaceContainerHighest,
                              borderRadius: Corners.all(Corners.full),
                            ),
                            child: Text(
                              c,
                              style: tt.labelSmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      const Spacer(),
                      if (installed && !update)
                        Row(
                          children: [
                            Icon(
                              Icons.check_circle_rounded,
                              size: 16,
                              color: cs.primary,
                            ),
                            const SizedBox(width: Space.xs),
                            Text(
                              l10n.commonInstalled,
                              style: tt.labelLarge?.copyWith(color: cs.primary),
                            ),
                          ],
                        )
                      else if (update)
                        FilledButton(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: onInstall,
                          child: Text(l10n.memoryUpdated),
                        )
                      else
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: onInstall,
                          child: Text(l10n.commonInstall),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
