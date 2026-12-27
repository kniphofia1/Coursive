import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_controller.dart';
import '../../core/shell_navigation.dart';
import '../assistant/bot_avatar.dart';
import '../assistant/bot_page.dart';
import '../assistant/runtime_setup.dart';
import '../usage/usage_page.dart';
import 'models_page.dart';
import 'provider_presets.dart';
import '../../l10n/l10n.dart';
import 'settings_tiles.dart';

class SettingsAssistantSettings extends StatelessWidget {
  const SettingsAssistantSettings({super.key});
  @override
  Widget build(BuildContext context) {
    final p = context.watch<UiPrefs>();
    final a = context.watch<AssistantController>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: a.selected == null
              ? const Icon(Icons.memory_rounded)
              : ProviderLogo(
                  providerId: '${a.selected!['provider']}',
                  size: 28,
                ),
          title: Text(l10n.settingsModels),
          subtitle: Text(
            a.selected == null
                ? l10n.commonNotConfigured
                : '${presetFor('${a.selected!['provider']}')?.name ?? a.providers.where((p) => p['id'] == a.selected!['provider']).firstOrNull?['name'] ?? a.selected!['provider']} · ${a.selectedModelInfo?['name'] ?? a.selected!['model']}',
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const ModelsPage())),
        ),
        _VisionModelTile(a: a),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: BotAvatar(
            size: 28,
            shape: a.botShape,
            color: a.botColor,
            animate: false,
          ),
          title: Text(a.botName),
          subtitle: Text(l10n.settingsBotHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const BotPage())),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.terminal_rounded),
          title: Text(l10n.settingsRuntime),
          subtitle: Text(
            a.ready ? l10n.settingsRuntimeReady : l10n.settingsRuntimeMissing,
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => showRuntimeSetup(context),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.insights_outlined),
          title: Text(l10n.settingsUsage),
          subtitle: Text(l10n.settingsUsageHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const UsagePage())),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.schedule_rounded),
          title: Text(l10n.spaceAutomation),
          subtitle: Text(l10n.settingsTasksHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => ShellScope.of(context).goTo(Tabs.tasks),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.assistantDocked,
          onChanged: (v) => p.update((x) => x.assistantDocked = v),
          title: Text(l10n.settingsDock),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.chatBubbles,
          onChanged: (v) => p.update((x) => x.chatBubbles = v),
          title: Text(l10n.settingsBubbles),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.showThinking,
          onChanged: (v) => p.update((x) => x.showThinking = v),
          title: Text(l10n.settingsShowThinking),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.settingsStreamAnimation),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final (v, l) in [
                  (GptMarkdownAnimation.none, l10n.commonNone),
                  (GptMarkdownAnimation.fade, l10n.streamFade),
                  (GptMarkdownAnimation.blurIn, l10n.streamBlur),
                  (GptMarkdownAnimation.typewriter, l10n.streamTypewriter),
                  (GptMarkdownAnimation.wave, l10n.streamWave),
                ])
                  ChoiceChip(
                    label: Text(l),
                    selected: p.streamAnimation == v,
                    onSelected: (_) => p.update((x) => x.streamAnimation = v),
                  ),
              ],
            ),
          ),
        ),
        SettingsSliderTile(
          title: l10n.settingsChatTextSize,
          value: p.chatTextScale,
          min: 0.85,
          max: 1.3,
          divisions: 9,
          label: '${(p.chatTextScale * 100).round()}%',
          onChanged: (v) => p.update((x) => x.chatTextScale = v),
        ),
      ],
    );
  }
}

/// Picks the model that transcribes slides and figures for text-only chat
/// models (the assistant's "eyes"; it never takes part in the reasoning).
class _VisionModelTile extends StatelessWidget {
  const _VisionModelTile({required this.a});
  final AssistantController a;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final vision = '${(a.models?['prefs'] as Map?)?['vision'] ?? ''}';
    final direct = a.selected?['vision'] == true;
    final ready = a.models?['vision_ready'] == true;
    final subtitle = direct
        ? l10n.visionNative(
            vision.isEmpty ? '' : l10n.visionNativeFallback(vision),
          )
        : vision.isEmpty
        ? l10n.visionNeeded
        : ready
        ? l10n.visionUsing(vision)
        : l10n.visionUnavailable(vision);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.image_search_rounded),
      title: Text(l10n.settingsVisionModel),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          color: !direct && (vision.isEmpty || !ready) ? cs.error : null,
        ),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () => _pick(context, vision),
    );
  }

  Future<void> _pick(BuildContext context, String current) async {
    final options = <(String, String, String)>[];
    for (final p in a.providers) {
      for (final m in jsonList(p['models']).whereType<Map>()) {
        if (m['available'] == true && m['vision'] == true) {
          options.add((
            '${p['id']}/${m['id']}',
            '${m['name'] ?? m['id']}',
            '${p['name'] ?? p['id']}',
          ));
        }
      }
    }
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (c) => SizedBox(
        height: MediaQuery.sizeOf(c).height * 0.7,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xl,
                0,
                Space.xl,
                Space.sm,
              ),
              child: Text(
                l10n.settingsVisionModel,
                style: Theme.of(c).textTheme.titleLarge,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xl,
                0,
                Space.xl,
                Space.md,
              ),
              child: Text(
                l10n.visionBody,
                style: Theme.of(c).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(c).colorScheme.onSurfaceVariant),
              ),
            ),
            Expanded(
              child: RadioGroup<String>(
                groupValue: current,
                onChanged: (v) => Navigator.pop(c, v),
                child: ListView(
                  children: [
                    RadioListTile(value: '', title: Text(l10n.visionNone)),
                    for (final (id, name, provider) in options)
                      RadioListTile(
                        value: id,
                        title: Text(name),
                        subtitle: Text(provider),
                      ),
                    if (options.isEmpty)
                      Padding(
                        padding: EdgeInsets.all(Space.xl),
                        child: Text(l10n.visionNoModels),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (picked == null || picked == current) return;
    try {
      await a.setPrefs({'vision': picked});
    } catch (e) {
      if (context.mounted) {
        showToast(context, l10n.commonSaveFailed(errorText(e)), kind: ToastKind.error);
      }
    }
  }
}

/// A category's pane beside the list. Its column is centered in the space
/// the list leaves, and where there is room an outline of its groups
/// follows on the trailing side: it marks the group being read and jumps to
/// a group. The outline's place stays reserved when a pane has fewer than
/// two groups, so the column does not shift between categories.
