import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../../widgets/user_avatar.dart';
import '../profile/profile_dialog.dart';
import '../../core/shell_navigation.dart';
import '../../shell_layout.dart';
import '../home/home_page.dart';
import '../lms/lms_page.dart';
import '../sources/sources_page.dart';
import '../../l10n/l10n.dart';

class SettingsAccountSection extends StatelessWidget {
  const SettingsAccountSection({super.key});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(Space.xl),
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(Corners.xlIncreased),
      ),
      child: Row(
        children: [
          Tooltip(
            message: l10n.profileEdit,
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => showProfileDialog(context),
              child: const UserAvatar(size: 56),
            ),
          ),
          const SizedBox(width: Space.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  userDisplayName(context),
                  style: tt.titleLarge?.copyWith(
                    color: cs.onSecondaryContainer,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  l10n.settingsProfileLocal,
                  style: tt.bodyMedium?.copyWith(
                    color: cs.onSecondaryContainer.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: () => showProfileDialog(context),
            icon: const Icon(Icons.edit_outlined),
            label: Text(l10n.profileEdit),
          ),
        ],
      ),
    );
  }
}

/// The settings rows for sources and their learning platforms.
/// Entries for the home dashboard, the rail and the dock layouts.
class SettingsLayoutSettings extends StatelessWidget {
  const SettingsLayoutSettings({super.key});

  @override
  Widget build(BuildContext context) {
    Widget tile(
      IconData icon,
      String title,
      String body,
      VoidCallback onTap, {
      bool chevron = true,
    }) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(body),
      trailing: chevron ? const Icon(Icons.chevron_right_rounded) : null,
      onTap: onTap,
    );
    return Column(
      children: [
        tile(
          Icons.dashboard_outlined,
          l10n.homeLayoutEditHome,
          l10n.homeLayoutEditHomeBody,
          () {
            ShellNav.goTo(Tabs.home);
            HomePage.editing.value = true;
          },
        ),
        tile(
          Icons.view_sidebar_outlined,
          l10n.navEditRail,
          l10n.navEditRailBody,
          () => showNavEditor(context, NavTarget.rail),
        ),
        tile(
          Icons.call_to_action_outlined,
          l10n.navEditDock,
          l10n.navEditDockBody,
          () => showNavEditor(context, NavTarget.dock),
        ),
        tile(
          Icons.restart_alt_rounded,
          l10n.homeLayoutResetAll,
          l10n.homeLayoutResetAllBody,
          () {
            final prefs = context.read<UiPrefs>();
            NavLayout.reset(prefs);
            prefs.update((p) => p.homeTiles = null);
            showToast(context, l10n.homeLayoutReset, kind: ToastKind.success);
          },
          chevron: false,
        ),
      ],
    );
  }
}

class SettingsSourcesEntry extends StatelessWidget {
  const SettingsSourcesEntry({super.key});
  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final ss = app.sources;
    final signed = ss.where((s) => s.signedIn).length;
    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.extension_outlined),
          title: Text(l10n.sourcesTitle),
          subtitle: Text(
            ss.isEmpty
                ? l10n.sourcesNone
                : l10n.sourcesSummary(ss.length, signed),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () =>
              Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const SourcesPage())),
        ),
        if (ss.any((s) => s.signedIn && s.hasLms))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.assignment_outlined),
            title: Text(l10n.lmsTitle),
            subtitle: Text(l10n.lmsEntryHint),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => const LmsPage())),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- appearance
