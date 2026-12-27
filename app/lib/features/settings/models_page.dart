import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../theme/tokens.dart';
import '../../widgets/page_fab.dart';
import '../../widgets/organic_shapes.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_controller.dart';
import '../assistant/thinking_control.dart';
import 'add_provider_page.dart';
import 'model_meta.dart';
import 'provider_presets.dart';
import 'provider_setup_page.dart';
import '../../l10n/l10n.dart';
import 'model_picker.dart';

export 'model_picker.dart' show AssistantModelButton, showModelPicker;

/// Overview of the Pi SDK model pipeline: the model the assistant uses, the
/// providers the user has connected or left unfinished, and the entry to the
/// guided "add provider" flow.
class ModelsPage extends StatefulWidget {
  const ModelsPage({super.key});
  @override
  State<ModelsPage> createState() => _ModelsPageState();
}

class _ModelsPageState extends State<ModelsPage> {
  @override
  void initState() {
    super.initState();
    context.read<AssistantController>().loadModels();
  }

  void _add() =>
      Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const AddProviderPage()));

  @override
  Widget build(BuildContext context) {
    final a = context.watch<AssistantController>();
    final cs = Theme.of(context).colorScheme;
    final m = a.models;
    final mine = a.providers
        .where(
          (p) =>
              p['id'] == 'openai' ||
              p['configured'] == true ||
              p['custom'] == true,
        )
        .toList();
    final connected = mine.where((p) => p['configured'] == true).toList();
    final pending = mine.where((p) => p['configured'] != true).toList();

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settingsModels),
        actions: [
          MenuAnchor(
            menuChildren: [
              if (m?['pi_cli_available'] == true)
                MenuItemButton(
                  leadingIcon: const Icon(Icons.download_for_offline_outlined),
                  onPressed: () async {
                    try {
                      final s = await a.importPi();
                      if (context.mounted) showToast(context, s);
                    } catch (e) {
                      if (context.mounted) {
                        showToast(context, errorText(e), kind: ToastKind.error);
                      }
                    }
                  },
                  child: Text(l10n.modelsImportPi),
                ),
              MenuItemButton(
                leadingIcon: const Icon(Icons.cloud_sync_outlined),
                onPressed: () async {
                  try {
                    await a.catalogProviders(refresh: true);
                    if (context.mounted) {
                      showToast(
                        context,
                        l10n.modelsCatalogUpdated,
                        kind: ToastKind.success,
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      showToast(context, errorText(e), kind: ToastKind.error);
                    }
                  }
                },
                child: Text(l10n.modelsUpdateCatalog),
              ),
            ],
            builder: (context, c, _) => IconButton(
              onPressed: () => c.isOpen ? c.close() : c.open(),
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ),
        ],
      ),
      floatingActionButton: m == null
          ? null
          : PageFab(
              child: FloatingActionButton.extended(
                onPressed: _add,
                icon: const Icon(Icons.add_rounded),
                label: Text(l10n.modelsAddProvider),
              ),
            ),
      body: !a.ready
          ? EmptyState(
              icon: Icons.smart_toy_outlined,
              title: l10n.modelsAssistantNotStarted,
              body: l10n.modelsAssistantNotStartedBody,
            )
          : m == null
          ? (a.modelsError != null
                ? ErrorState(error: a.modelsError!, onRetry: a.loadModels)
                : const CenteredLoader())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.sm,
                Space.lg,
                120,
              ),
              children: [
                ContentWidth(
                  max: 820,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (a.selected != null)
                        _CurrentCard(a: a)
                      else
                        _Onboarding(onBrowse: _add),
                      if (m['error'] != null) ...[
                        const SizedBox(height: Space.md),
                        Material(
                          color: cs.errorContainer,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.circular(Corners.xl),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(Space.lg),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.report_gmailerrorred_rounded,
                                  color: cs.onErrorContainer,
                                ),
                                const SizedBox(width: Space.md),
                                Expanded(
                                  child: Text(
                                    l10n.modelsConfigError(m['error']),
                                    style: TextStyle(
                                      color: cs.onErrorContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: Space.xl),
                      _SectionHeader(
                        title: l10n.modelsProviders,
                        detail: connected.isEmpty
                            ? null
                            : l10n.modelsConnectedCount(connected.length),
                        action: TextButton.icon(
                          onPressed: _add,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: Text(l10n.commonAdd),
                        ),
                      ),
                      if (mine.isEmpty)
                        _EmptyProviders(onAdd: _add)
                      else ...[
                        if (connected.isNotEmpty)
                          _ProviderGroup(
                            providers: connected,
                            selected: a.selected?['provider'],
                          ),
                        if (pending.isNotEmpty) ...[
                          Padding(
                            padding: EdgeInsets.fromLTRB(
                              Space.xs,
                              connected.isEmpty ? 0 : Space.lg,
                              Space.xs,
                              Space.sm,
                            ),
                            child: Text(
                              l10n.modelsPendingHint,
                              style: Theme.of(context).textTheme.labelMedium
                                  ?.copyWith(color: cs.onSurfaceVariant),
                            ),
                          ),
                          _ProviderGroup(
                            providers: pending,
                            selected: a.selected?['provider'],
                          ),
                        ],
                      ],
                      if (a.selected != null) ...[
                        const SizedBox(height: Space.xl),
                        _SectionHeader(title: l10n.modelsPreferences),
                        _Preferences(a: a),
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.detail, this.action});
  final String title;
  final String? detail;
  final Widget? action;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.xs, 0, 0, Space.sm),
      child: SizedBox(
        height: 40,
        child: Row(
          children: [
            Text(title, style: tt.titleMedium),
            if (detail != null) ...[
              const SizedBox(width: Space.sm),
              Text(
                detail!,
                style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
            const Spacer(),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// A corner of soft brand shapes behind a hero card; decoration only.
class _HeroShapes extends CustomPainter {
  _HeroShapes(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final big = size.height * .95;
    canvas.drawPath(
      shapePath(
        shapeRadii(OrganicShape.cookie9),
        Rect.fromLTWH(size.width - big * .72, -big * .38, big, big),
        rotation: .3,
      ),
      Paint()..color = color,
    );
    final small = size.height * .34;
    canvas.drawPath(
      shapePath(
        shapeRadii(OrganicShape.clover4),
        Rect.fromLTWH(
          size.width - big * .86,
          size.height - small * .9,
          small,
          small,
        ),
      ),
      Paint()..color = color.withValues(alpha: color.a * .7),
    );
  }

  @override
  bool shouldRepaint(_HeroShapes o) => o.color != color;
}

/// The first-run card: what connecting a model takes, and the providers most
/// people start with, each one tap away from its setup page.
class _Onboarding extends StatelessWidget {
  const _Onboarding({required this.onBrowse});
  final VoidCallback onBrowse;

  static const _quick = [
    'deepseek',
    'siliconflow',
    'bailian',
    'moonshotai-cn',
    'openai',
    'google',
    'openrouter',
    'ollama',
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final steps = [
      (
        Icons.storefront_outlined,
        l10n.modelsStepProvider,
        l10n.modelsStepProviderHint,
      ),
      (Icons.key_outlined, l10n.modelsStepKey, l10n.modelsStepKeyHint),
      (
        Icons.checklist_rounded,
        l10n.modelsStepModels,
        l10n.modelsStepModelsHint,
      ),
    ];
    final quick = [for (final id in _quick) ?presetFor(id)];
    return Material(
      color: cs.primaryContainer,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Corners.xlIncreased),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _HeroShapes(cs.onPrimaryContainer.withValues(alpha: .06)),
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.modelsOnboardingTitle,
                style: tt.headlineSmall?.copyWith(color: cs.onPrimaryContainer),
              ),
              const SizedBox(height: Space.lg),
              for (var i = 0; i < steps.length; i++)
                _OnboardingStep(
                  n: i + 1,
                  icon: steps[i].$1,
                  title: steps[i].$2,
                  hint: steps[i].$3,
                  last: i == steps.length - 1,
                ),
              const SizedBox(height: Space.md),
              Text(
                l10n.modelsQuickStart,
                style: tt.labelLarge?.copyWith(color: cs.onPrimaryContainer),
              ),
              const SizedBox(height: Space.sm),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  for (final p in quick)
                    ActionChip(
                      avatar: ProviderLogo(providerId: p.providerId, size: 22),
                      label: Text(p.name),
                      backgroundColor: cs.surface.withValues(alpha: .72),
                      side: BorderSide.none,
                      shape: const StadiumBorder(),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ProviderSetupPage.preset(preset: p),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: Space.lg),
              FilledButton.icon(
                onPressed: onBrowse,
                icon: const Icon(Icons.arrow_forward_rounded),
                label: Text(l10n.modelsBrowseAll),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OnboardingStep extends StatelessWidget {
  const _OnboardingStep({
    required this.n,
    required this.icon,
    required this.title,
    required this.hint,
    required this.last,
  });
  final int n;
  final IconData icon;
  final String title, hint;
  final bool last;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 32,
            child: Column(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: cs.primary,
                  child: Text(
                    '$n',
                    style: tt.labelLarge?.copyWith(color: cs.onPrimary),
                  ),
                ),
                // The thread between steps reads them as one path.
                if (!last)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: Space.xs),
                      color: cs.primary.withValues(alpha: .25),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                top: 6,
                bottom: last ? Space.sm : Space.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(icon, size: 18, color: cs.onPrimaryContainer),
                      const SizedBox(width: Space.sm),
                      Flexible(
                        child: Text(
                          title,
                          style: tt.titleSmall?.copyWith(
                            color: cs.onPrimaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.xxs),
                  Text(
                    hint,
                    style: tt.bodySmall?.copyWith(
                      color: cs.onPrimaryContainer.withValues(alpha: .8),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyProviders extends StatelessWidget {
  const _EmptyProviders({required this.onAdd});
  final VoidCallback onAdd;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Corners.xl),
      ),
      child: InkWell(
        customBorder: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Corners.xl),
        ),
        onTap: onAdd,
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Row(
            children: [
              Icon(Icons.add_link_rounded, color: cs.primary),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  l10n.modelsNoProviders,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The current model as the page's hero: who answers, through which
/// provider, what it can do, and how hard it thinks.
class _CurrentCard extends StatelessWidget {
  const _CurrentCard({required this.a});
  final AssistantController a;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final sel = a.selected!;
    final info = a.selectedModelInfo ?? const {};
    final providerId = '${sel['provider']}';
    final providerName =
        presetFor(providerId)?.name ??
        a.providers.firstWhere(
          (p) => p['id'] == providerId,
          orElse: () => {'name': providerId},
        )['name'];
    final unavailable = sel['available'] == false;
    return Material(
      color: cs.primaryContainer,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Corners.xlIncreased),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _HeroShapes(cs.onPrimaryContainer.withValues(alpha: .06)),
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  ProviderLogo(
                    providerId: providerId,
                    name: '$providerName',
                    size: 56,
                  ),
                  const SizedBox(width: Space.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.modelsCurrent,
                          style: tt.labelMedium?.copyWith(
                            color: cs.onPrimaryContainer.withValues(alpha: 0.8),
                          ),
                        ),
                        const SizedBox(height: Space.xxs),
                        Text(
                          '${info['name'] ?? sel['model']}',
                          style: tt.titleLarge?.copyWith(
                            color: cs.onPrimaryContainer,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          '$providerName · ${sel['model']}',
                          style: tt.bodySmall?.copyWith(
                            color: cs.onPrimaryContainer.withValues(
                              alpha: 0.75,
                            ),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  FilledButton.tonalIcon(
                    onPressed: () => showModelPicker(context),
                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                    label: Text(l10n.commonChange),
                  ),
                ],
              ),
              if (unavailable) ...[
                const SizedBox(height: Space.md),
                Row(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      size: 18,
                      color: cs.error,
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        l10n.modelsSelectedUnavailable,
                        style: tt.bodySmall?.copyWith(
                          color: cs.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (info.isNotEmpty) ...[
                const SizedBox(height: Space.md),
                ModelBadges(m: info),
              ],
              if (sel['reasoning'] == true) ...[
                const SizedBox(height: Space.lg),
                ThinkingControl(
                  value: a.thinking,
                  onContainer: true,
                  onChanged: (k) => a.setPrefs({'thinking': k}),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// How the assistant speaks and reviews, apart from which model answers.
class _Preferences extends StatefulWidget {
  const _Preferences({required this.a});
  final AssistantController a;
  @override
  State<_Preferences> createState() => _PreferencesState();
}

class _PreferencesState extends State<_Preferences> {
  late final _persona = TextEditingController(
    text: '${(widget.a.models?['prefs'] as Map?)?['persona'] ?? ''}',
  );

  @override
  void dispose() {
    _persona.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = widget.a;
    final cs = Theme.of(context).colorScheme;
    final prefs = (a.models?['prefs'] as Map?) ?? const {};
    final tutor = Map<String, dynamic>.from(prefs['socratic'] as Map? ?? {});
    Future<void> updateTutor(String key, Object value) async {
      try {
        await a.setPrefs({'socratic': {...tutor, key: value}});
      } catch (_) {
        if (context.mounted) {
          showToast(context, l10n.modelPrefsSaveFailed, kind: ToastKind.error);
        }
      }
    }
    return Material(
      color: cs.surfaceContainerLow,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Corners.xl),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Space.lg,
          Space.lg,
          Space.lg,
          Space.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: _persona,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: l10n.modelsPersona,
                hintText: l10n.modelsPersonaHint,
                prefixIcon: const Icon(Icons.face_retouching_natural_rounded),
                suffixIcon: IconButton(
                  tooltip: l10n.commonSave,
                  icon: const Icon(Icons.check_rounded),
                  onPressed: () async {
                    await a.setPrefs({'persona': _persona.text.trim()});
                    if (context.mounted) {
                      showToast(
                        context,
                        l10n.modelsPersonaSaved,
                        kind: ToastKind.success,
                      );
                    }
                  },
                ),
              ),
            ),
            SwitchListTile(
              title: Text(l10n.skillSocratic),
              secondary: const Icon(Icons.psychology_outlined),
              value: tutor['active'] == true,
              onChanged: (on) => updateTutor('active', on),
            ),
            if (tutor['active'] == true) ...[
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: '温和', label: Text(l10n.skillGentle)),
                  ButtonSegment(value: '严格', label: Text(l10n.skillStrict)),
                ],
                selected: {tutor['style'] == '严格' ? '严格' : '温和'},
                onSelectionChanged: (style) => updateTutor('style', style.single),
              ),
              if (tutor['style'] != '严格')
                ListTile(
                  title: Text(l10n.skillTries),
                  trailing: DropdownButton<int>(
                    value: tutor['reveal_after'] as int? ?? 2,
                    items: [
                      for (var count = 1; count <= 6; count++)
                        DropdownMenuItem(value: count, child: Text('$count')),
                    ],
                    onChanged: (count) => updateTutor('reveal_after', count ?? 2),
                  ),
                ),
            ],
            SwitchListTile(
              contentPadding: const EdgeInsets.only(left: Space.xs),
              secondary: const Icon(Icons.notes_rounded),
              value: prefs['plainReplies'] == true,
              onChanged: (v) async {
                try {
                  await a.setPrefs({'plainReplies': v});
                } catch (_) {
                  if (context.mounted) showToast(context, l10n.modelPrefsSaveFailed, kind: ToastKind.error);
                }
              },
              title: Text(l10n.fabricPlain),
            ),
            SwitchListTile(
              contentPadding: const EdgeInsets.only(left: Space.xs),
              secondary: const Icon(Icons.title_rounded),
              value: prefs['autoTitle'] != false,
              onChanged: (v) => a.setPrefs({'autoTitle': v}),
              title: Text(l10n.modelsAutoTitle),
            ),
          ],
        ),
      ),
    );
  }
}

/// Providers as one tonal group; rows are separated by space, not lines.
class _ProviderGroup extends StatelessWidget {
  const _ProviderGroup({required this.providers, required this.selected});
  final List<Map<String, dynamic>> providers;
  final Object? selected;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.circular(Corners.xl),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(Space.xs),
        child: Column(
          children: [
            for (final p in providers)
              _ProviderTile(p: p, selected: selected == p['id']),
          ],
        ),
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  const _ProviderTile({required this.p, required this.selected});
  final Map<String, dynamic> p;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final models = jsonList(p['models']);
    final available = models
        .where((m) => (m as Map)['available'] == true)
        .length;
    final preset = presetFor('${p['id']}');
    final isLocalCli = p['id'] == 'antigravity-cli';
    final configured = p['configured'] == true;
    final status = !configured
        ? cs.error
        : isLocalCli
        ? cs.tertiary
        : cs.primary;
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(Corners.lgIncreased),
    );
    return Padding(
      padding: const EdgeInsets.all(Space.xxs),
      child: Material(
        color: selected ? cs.secondaryContainer : Colors.transparent,
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: () => isLocalCli
              ? showModelPicker(context)
              : Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) =>
                        !configured && preset != null && p['custom'] != true
                        ? ProviderSetupPage.preset(preset: preset)
                        : ProviderSetupPage.existing(provider: p),
                  ),
                ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.md,
              Space.sm,
              Space.md,
            ),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    ProviderLogo(
                      providerId: '${p['id']}',
                      name: '${p['name']}',
                      networkLogo: '${p['catalog_id'] ?? ''}'.isEmpty
                          ? null
                          : 'https://models.dev/logos/${p['catalog_id']}.svg',
                    ),
                    // Connection state at a glance; the text below repeats it.
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(
                          color: status,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: selected
                                ? cs.secondaryContainer
                                : cs.surfaceContainerLow,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: Space.lg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              preset?.name ?? '${p['name']}',
                              style: tt.titleSmall,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (selected) ...[
                            const SizedBox(width: Space.sm),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: Space.sm,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: cs.primary,
                                borderRadius: BorderRadius.circular(
                                  Corners.full,
                                ),
                              ),
                              child: Text(
                                l10n.commonInUse,
                                style: tt.labelSmall?.copyWith(
                                  color: cs.onPrimary,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: Space.xxs),
                      Text(
                        [
                          configured
                              ? l10n.modelsAvailableCount(available)
                              : l10n.modelsNoKey,
                          if ((p['key_hint'] as String? ?? '').isNotEmpty)
                            '${p['key_hint']}',
                          if (isLocalCli)
                            l10n.modelsCliCloud
                          else if (p['access_method'] == 'oauth')
                            l10n.accessAccount
                          else if (p['custom'] == true)
                            l10n.commonCustom
                          else
                            l10n.commonBuiltIn,
                        ].join(' · '),
                        style: tt.bodySmall?.copyWith(
                          color: configured ? cs.onSurfaceVariant : cs.error,
                        ),
                      ),
                      if (isLocalCli)
                        Text(
                          l10n.modelsCliCloudDetails,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
