import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/plugins.dart';
import '../../core/shell_navigation.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';

final pluginSurfaceLabels = {
  'note.toolbar': l10n.pluginSlotNoteToolbar,
  'lecture.menu': l10n.pluginSlotLectureMenu,
  'course.menu': l10n.pluginSlotCourseMenu,
  'schedule.item': l10n.pluginSlotScheduleItem,
  'assignment.actions': l10n.pluginSlotAssignment,
  'composer.plus': l10n.pluginSlotComposer,
};

final pluginScopeLabels = {
  'note': l10n.commonNotes,
  'course': l10n.commonCourses,
  'library': l10n.commonLibrary,
  'schedule': l10n.commonSchedule,
};

String pluginErr(Object e) => errorText(e);

/// The view of the 插件 tab: 0 发现, 1 已安装. Links elsewhere set it before
/// switching to the tab.
final pluginsView = ValueNotifier<int>(0);
final pluginMarketCategory = ValueNotifier<String>('');

/// Shows the 插件 tab, closing the assistant first when it covers the window.
void openPlugins(
  BuildContext context, {
  bool installed = false,
  String category = '',
}) {
  Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
  pluginMarketCategory.value = category;
  pluginsView.value = installed ? 1 : 0;
  ShellNav.goTo(Tabs.plugins);
}

bool pluginNeedsAttention(Map p) =>
    p['state'] == 'needs_consent' || p['state'] == 'error';

/// Turns third-party plugins on (after a warning) or off.
Future<void> pluginSetThirdParty(BuildContext context, bool v) async {
  final store = context.read<PluginStore>();
  if (v) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.shield_outlined),
        title: Text(l10n.pluginsAllowThirdPartyTitle),
        content: Text(l10n.pluginsAllowThirdPartyBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.commonAllow),
          ),
        ],
      ),
    );
    if (ok != true) return;
  }
  try {
    await store.setThirdParty(v);
  } catch (e) {
    if (context.mounted) {
      showToast(context, pluginErr(e), kind: ToastKind.error);
    }
  }
}

/// The 插件 section in 设置: shortcuts into the 插件 tab.
class PluginSettingsSection extends StatelessWidget {
  const PluginSettingsSection({super.key});
  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final app = context.watch<AppState>();
    final sources = app.plugins;
    final on = store.active.length + sources.where((p) => p.enabled).length;
    final attention = store.attention;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.extension_outlined),
          title: Text(l10n.pluginsInstalled),
          subtitle: Text(
            !store.ready && sources.isEmpty
                ? l10n.pluginsAfterAssistant
                : store.installed.isEmpty && sources.isEmpty
                ? l10n.pluginsNoneInstalled
                : l10n.pluginsEnabledSummary(
                    on,
                    attention > 0 ? l10n.pluginsAttentionSuffix(attention) : '',
                  ),
          ),
          trailing: attention > 0
              ? Badge(label: Text('$attention'))
              : const Icon(Icons.chevron_right_rounded),
          enabled: app.connected || store.ready,
          onTap: () => openPlugins(context, installed: true),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.explore_outlined),
          title: Text(l10n.pluginsDiscover),
          subtitle: Text(l10n.pluginsTagline),
          trailing: const Icon(Icons.chevron_right_rounded),
          enabled: app.connected || store.ready,
          onTap: () => openPlugins(context),
        ),
      ],
    );
  }
}

/// Keeps every child of an [AnimatedSwitcher] filling the area.
Widget pluginFill(Widget? current, List<Widget> previous) =>
    Stack(fit: StackFit.expand, children: [...previous, ?current]);
