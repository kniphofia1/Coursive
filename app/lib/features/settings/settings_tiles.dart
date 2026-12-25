import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../widgets/user_avatar.dart';
import '../../core/shell_navigation.dart';
import '../../shell_layout.dart';
import '../../l10n/l10n.dart';

class SettingsCategoryTile extends StatelessWidget {
  const SettingsCategoryTile({
    super.key,
    required this.category,
    required this.selected,
    required this.onTap,
  });
  final SettingsCategory category;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final account = category.id == 'account';
    final leading = account
        ? const UserAvatar(size: 40)
        : AnimatedContainer(
            duration: Motion.durationOf(context, Motion.medium1),
            curve: Motion.emphasized,
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: selected
                  ? cs.surface.withValues(alpha: 0.6)
                  : cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(Corners.md),
            ),
            child: Icon(
              category.icon,
              size: 22,
              color: selected ? cs.onSecondaryContainer : cs.onSurfaceVariant,
            ),
          );
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xxs),
      child: ListTile(
        shape: const StadiumBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.xxs,
        ),
        selected: selected,
        selectedTileColor: cs.secondaryContainer,
        selectedColor: cs.onSecondaryContainer,
        leading: leading,
        title: Text(
          account ? userDisplayName(context) : category.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          category.summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        onTap: onTap,
      ),
    );
  }
}

/// A page outside the navigation, styled like a category but leaving
/// Settings, which the chevron signals.
class SettingsDestinationTile extends StatelessWidget {
  const SettingsDestinationTile({super.key, required this.tab});
  final int tab;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final destination = shellDestinations[tab];
    final summary = switch (tab) {
      Tabs.downloads => l10n.navDownloadsHint,
      Tabs.tasks => l10n.navTasksHint,
      _ => l10n.navPluginsHint,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xxs),
      child: ListTile(
        key: ValueKey('settings-go-${Tabs.names[tab]}'),
        shape: const StadiumBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.xxs,
        ),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(Corners.md),
          ),
          child: Icon(destination.icon, size: 22, color: cs.onSurfaceVariant),
        ),
        title: Text(destination.label),
        subtitle: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => ShellScope.of(context).goTo(tab),
      ),
    );
  }
}

class SettingsSliderTile extends StatelessWidget {
  const SettingsSliderTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.label,
    required this.onChanged,
    this.onChangeEnd,
  });
  final String title;
  final String? subtitle;
  final double value, min, max;
  final int? divisions;
  final String label;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: tt.bodyLarge)),
              Text(label, style: tt.labelLarge?.copyWith(color: cs.primary)),
            ],
          ),
          if (subtitle != null)
            Text(
              subtitle!,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            label: label,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- account

/// The local profile, and the sources that bring courses in.

class SettingsCategory {
  const SettingsCategory(
    this.id,
    this.title,
    this.icon,
    this.summary,
    this.items,
  );
  final String id, title, summary;
  final IconData icon;

  /// What the pane holds, for search.
  final List<String> items;
}
