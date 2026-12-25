import 'attachment_composer.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/plugins.dart';
import '../../core/shell_navigation.dart';
import '../../theme/tokens.dart';
import '../../widgets/plugin_glyph.dart';
import '../../widgets/states.dart';
import '../plugins/plugin_views.dart';
import '../plugins/plugins_page.dart';
import '../settings/model_meta.dart';
import '../settings/models_page.dart';
import 'thinking_control.dart';
import '../settings/provider_presets.dart';
import '../usage/usage_page.dart';
import 'assistant_controller.dart';
import '../../l10n/l10n.dart';

class ApprovalModeChip extends StatelessWidget {
  const ApprovalModeChip({
    super.key,
    required this.mode,
    required this.onChanged,
  });

  /// 'ask' or 'auto'.
  final String mode;
  final ValueChanged<String> onChanged;

  static const _icons = {
    'ask': Icons.front_hand_outlined,
    'auto': Icons.motion_photos_auto_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final fg = mode == 'auto' ? cs.primary : cs.onSurfaceVariant;
    final still = MediaQuery.disableAnimationsOf(context);
    final compact = context.isCompact;
    String name(String m) => m == 'ask' ? l10n.approvalAsk : l10n.approvalAuto;
    return MenuAnchor(
      alignmentOffset: const Offset(0, Space.xs),
      menuChildren: [
        for (final m in const ['ask', 'auto'])
          MenuItemButton(
            leadingIcon: Icon(
              _icons[m],
              size: 20,
              color: m == mode ? cs.primary : cs.onSurfaceVariant,
            ),
            trailingIcon: Icon(
              Icons.check_rounded,
              size: 18,
              color: m == mode ? cs.primary : Colors.transparent,
            ),
            onPressed: () => onChanged(m),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 168, maxWidth: 220),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(name(m), style: tt.labelLarge),
                    const SizedBox(height: Space.xxs),
                    Text(
                      m == 'ask'
                          ? l10n.approvalAskDetail
                          : l10n.approvalAutoDetail,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.xs,
            Space.lg,
            Space.sm,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 264),
            child: Text(
              compact
                  ? l10n.approvalDeleteNote
                  : '${l10n.approvalDeleteNote} · ${l10n.approvalSwitchHint}',
              style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: compact
            ? l10n.approvalTooltip
            : '${l10n.approvalTooltip} · ${l10n.approvalSwitchHint}',
        child: Semantics(
          button: true,
          label: '${l10n.approvalTooltip}：${name(mode)}',
          excludeSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(Corners.full),
            onTap: () => menu.isOpen ? menu.close() : menu.open(),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // The icon swaps in from a quarter size, so a switch by
                    // Shift+Tab is noticed without moving the composer.
                    AnimatedSwitcher(
                      duration: still ? Duration.zero : Motion.short4,
                      switchInCurve: Motion.emphasizedDecelerate,
                      switchOutCurve: Motion.emphasizedAccelerate,
                      transitionBuilder: (c, an) => FadeTransition(
                        opacity: an,
                        child: ScaleTransition(
                          scale: Tween(begin: 0.25, end: 1.0).animate(an),
                          child: c,
                        ),
                      ),
                      child: Icon(
                        _icons[mode],
                        key: ValueKey(mode),
                        size: 16,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: Space.xs),
                    AnimatedDefaultTextStyle(
                      duration: still ? Duration.zero : Motion.short4,
                      style: tt.labelMedium!.copyWith(color: fg),
                      child: Text(name(mode)),
                    ),
                    const SizedBox(width: Space.xxs),
                    Icon(
                      Icons.unfold_more_rounded,
                      size: 14,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void assistantSetApproval(
  BuildContext context,
  AssistantController a,
  String mode,
) {
  if (mode == a.approval) return;
  a.setApproval(mode).catchError((Object _) {
    if (context.mounted) {
      showToast(context, l10n.approvalFailed, kind: ToastKind.error);
    }
  });
}

/// The composer's "+" menu: plugin actions for the chat, and the way to
/// manage plugins.
class AssistantPlusMenu extends StatelessWidget {
  const AssistantPlusMenu({
    super.key,
    required this.context_,
    required this.onPrompt,
  });
  final Map<String, dynamic> context_;
  final ValueChanged<String> onPrompt;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final entries = store.entries('actions', surface: 'composer.plus');
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return MenuAnchor(
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        for (final e in entries)
          MenuItemButton(
            leadingIcon: Icon(pluginIcon(e.icon), size: 20),
            trailingIcon:
                (store.byId(e.pluginId)?['status'] as Map?)?['active'] == true
                ? Icon(Icons.check_rounded, size: 18, color: cs.primary)
                : null,
            onPressed: () =>
                runPluginEntry(context, e, context_, onPrompt: onPrompt),
            child: Text(e.title),
          ),
        if (entries.isNotEmpty) const Divider(height: Space.sm),
        MenuItemButton(
          leadingIcon: const Icon(Icons.explore_outlined, size: 20),
          onPressed: store.ready ? () => openPlugins(context) : null,
          child: Text(l10n.pluginsDiscover),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.extension_outlined, size: 20),
          onPressed: store.ready
              ? () => openPlugins(context, installed: true)
              : null,
          child: Text(l10n.pluginsManage, style: tt.bodyMedium),
        ),
      ],
      builder: (context, c, _) => IconButton(
        style: composerControl(),
        tooltip: l10n.chatMoreTools,
        onPressed: () => c.isOpen ? c.close() : c.open(),
        icon: const Icon(Icons.add_circle_outline_rounded),
      ),
    );
  }
}

/// Composer modes that plugins switched on (a toggle action whose status is
/// `{active: true}`), each removable in place.
class AssistantModeChips extends StatelessWidget {
  const AssistantModeChips({super.key, required this.context_});
  final Map<String, dynamic> context_;

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final on = [
      for (final e in store.entries('actions', surface: 'composer.plus'))
        if ((store.byId(e.pluginId)?['status'] as Map?)?['active'] == true) e,
    ];
    return AnimatedSize(
      duration: Motion.durationOf(context, Motion.medium2),
      curve: Motion.emphasized,
      alignment: Alignment.topLeft,
      child: on.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, 0, 0),
              child: Wrap(
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  for (final e in on)
                    InputChip(
                      avatar: Icon(pluginIcon(e.icon), size: 18),
                      label: Text(e.title),
                      selected: true,
                      showCheckmark: false,
                      visualDensity: VisualDensity.compact,
                      deleteButtonTooltipMessage: l10n.commonClose,
                      onDeleted: () => runPluginEntry(context, e, context_),
                    ),
                ],
              ),
            ),
    );
  }
}

class AssistantModelChip extends StatelessWidget {
  const AssistantModelChip({super.key, required this.a});
  final AssistantController a;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sel = a.selected;
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.swap_horiz_rounded, size: 18),
          onPressed: () => showModelPicker(context),
          child: Text(l10n.modelsSearchAll),
        ),
        if (sel?['reasoning'] == true) ...[
          const Divider(),
          if (context.isCompact)
            MenuItemButton(
              leadingIcon: const Icon(Icons.psychology_outlined, size: 18),
              trailingIcon: Text(
                thinkingLabel(a.thinking),
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              onPressed: () => showThinkingSheet(context, a),
              child: Text(l10n.thinkingTitle),
            )
          else
            SubmenuButton(
              leadingIcon: const Icon(Icons.psychology_outlined, size: 18),
              trailingIcon: Text(
                thinkingLabel(a.thinking),
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: cs.primary),
              ),
              menuChildren: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    Space.lg,
                    Space.md,
                    Space.lg,
                    Space.md,
                  ),
                  child: SizedBox(
                    width: 300,
                    child: ListenableBuilder(
                      listenable: a,
                      builder: (context, _) => ThinkingControl(
                        value: a.thinking,
                        onChanged: (k) => a.setPrefs({'thinking': k}),
                      ),
                    ),
                  ),
                ),
              ],
              child: Text(l10n.thinkingTitle),
            ),
        ],
        const Divider(),
        MenuItemButton(
          leadingIcon: const Icon(Icons.search_rounded, size: 18),
          onPressed: () => showModelPicker(context),
          child: Text(l10n.modelsSearchAll),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.tune_rounded, size: 18),
          onPressed: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const ModelsPage())),
          child: Text(l10n.modelsSettings),
        ),
      ],
      builder: (context, m, _) => ActionChip(
        avatar: sel == null
            ? Icon(Icons.bolt_rounded, size: 16, color: cs.primary)
            : ProviderLogo(providerId: '${sel['provider']}', size: 20),
        label: Text(a.modelLabel, overflow: TextOverflow.ellipsis),
        onPressed: () {
          if (a.models == null) a.loadModels();
          m.isOpen ? m.close() : m.open();
        },
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Corners.full),
        ),
        side: BorderSide.none,
        backgroundColor: cs.surfaceContainerHigh,
      ),
    );
  }
}

/// Ring showing how full the model's context window is, from Pi session stats.
class AssistantContextMeter extends StatelessWidget {
  const AssistantContextMeter({super.key, required this.a});
  final AssistantController a;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final c = (a.stats!['context'] as Map);
    final window = (c['window'] as num?) ?? 0;
    final used = (c['tokens'] as num?) ?? 0;
    var pct =
        (c['percent'] as num?)?.toDouble() ??
        (window > 0 ? used / window * 100 : 0);
    if (pct <= 1 && used > 0 && window > 0 && used / window > 0.01) pct *= 100;
    final frac = (pct / 100).clamp(0.0, 1.0);
    final color = frac > 0.85
        ? cs.error
        : frac > 0.6
        ? cs.tertiary
        : cs.primary;
    final tokens = (a.stats!['tokens'] as Map?) ?? const {};
    final cost = (a.stats!['cost'] as num?) ?? 0;
    return MenuAnchor(
      menuChildren: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.lg,
            Space.md,
            Space.lg,
            Space.sm,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.contextUsage(
                  fmtTokens(used),
                  fmtTokens(window),
                  pct.round(),
                ),
                style: tt.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                l10n.contextTokens(
                  fmtTokens((tokens['input'] as num?) ?? 0),
                  fmtTokens((tokens['output'] as num?) ?? 0),
                  ((tokens['cacheRead'] as num?) ?? 0) > 0
                      ? l10n.contextCacheHit(
                          fmtTokens(tokens['cacheRead'] as num),
                        )
                      : '',
                ),
                style: tt.bodySmall,
              ),
              if (cost > 0)
                Text(
                  l10n.contextCost(cost.toStringAsFixed(4)),
                  style: tt.bodySmall,
                ),
              const SizedBox(height: 4),
              Text(
                l10n.contextCompactHint,
                style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.compress_rounded, size: 18),
          onPressed: a.busy || a.compacting ? null : a.compact,
          child: Text(l10n.contextCompactNow),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.insights_outlined, size: 18),
          onPressed: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const UsagePage())),
          child: Text(l10n.usageView),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.schedule_rounded, size: 18),
          onPressed: () {
            // Close the assistant when it covers the window, then show the tab.
            Navigator.of(
              context,
              rootNavigator: true,
            ).popUntil((r) => r.isFirst);
            ShellNav.goTo(Tabs.tasks);
          },
          child: Text(l10n.commonScheduledTasks),
        ),
      ],
      builder: (context, m, _) => IconButton(
        tooltip: l10n.contextUsageTooltip(pct.round()),
        onPressed: () => m.isOpen ? m.close() : m.open(),
        icon: a.compacting
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : SizedBox(
                width: 22,
                height: 22,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: frac),
                  duration: Motion.durationOf(context, Motion.long2),
                  curve: Motion.emphasized,
                  builder: (_, v, _) => CircularProgressIndicator(
                    value: v,
                    strokeWidth: 3,
                    color: color,
                    backgroundColor: cs.surfaceContainerHighest,
                  ),
                ),
              ),
      ),
    );
  }
}
