import '../../core/api.dart' show errorText;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_controller.dart';
import 'provider_presets.dart';
import 'provider_setup_page.dart';
import '../../l10n/l10n.dart';

/// Step 1 of the guided flow: pick a provider from curated presets, the
/// models.dev directory, or start a blank compatible endpoint.
class AddProviderPage extends StatefulWidget {
  const AddProviderPage({super.key});
  @override
  State<AddProviderPage> createState() => _AddProviderPageState();
}

class _AddProviderPageState extends State<AddProviderPage> {
  final _q = TextEditingController();
  Region? _region;
  List<Map<String, dynamic>>? _catalog;
  String? _catalogError;

  @override
  void initState() {
    super.initState();
    context.read<AssistantController>().catalogProviders().then((v) {
      if (mounted) setState(() => _catalog = v);
    }, onError: (Object e) {
      if (mounted) setState(() => _catalogError = errorText(e));
    });
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  void _open(ProviderSetupPage page) => Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final a = context.watch<AssistantController>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final q = _q.text.trim();
    final configured = {for (final p in a.providers) if (p['configured'] == true || p['custom'] == true) '${p['id']}'};
    final presets = kProviderPresets.where((p) => (_region == null || p.region == _region) && (q.isEmpty || p.matches(q))).toList();
    final presetCatalogIds = {for (final p in kProviderPresets) ?p.catalog};
    final more = (_catalog ?? const [])
        .where((c) => !presetCatalogIds.contains(c['id']) && _region != Region.local)
        .where((c) => q.isEmpty ? false : '${c['id']} ${c['name']}'.toLowerCase().contains(q.toLowerCase()))
        .toList();
    final moreCount = (_catalog?.length ?? 0) - presetCatalogIds.length;

    return Scaffold(
      appBar: AppBar(title: Text(l10n.modelsAddProvider)),
      body: CustomScrollView(slivers: [
        SliverToBoxAdapter(
          child: ContentWidth(
            max: 960,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.md),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                SearchBar(
                  controller: _q,
                  autoFocus: true,
                  hintText: l10n.addProviderSearchHint,
                  leading: const Icon(Icons.search_rounded),
                  trailing: [if (q.isNotEmpty) IconButton(onPressed: () => setState(_q.clear), icon: const Icon(Icons.close_rounded))],
                  onChanged: (_) => setState(() {}),
                  elevation: const WidgetStatePropertyAll(0),
                  backgroundColor: WidgetStatePropertyAll(cs.surfaceContainerHigh),
                ),
                const SizedBox(height: Space.md),
                Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
                  ChoiceChip(label: Text(l10n.commonAll), selected: _region == null, onSelected: (_) => setState(() => _region = null)),
                  for (final r in Region.values) ChoiceChip(label: Text(r.label), selected: _region == r, onSelected: (_) => setState(() => _region = r)),
                ]),
                const SizedBox(height: Space.md),
                Text(l10n.addProviderIntro, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
              ]),
            ),
          ),
        ),
        if (q.isEmpty && _region == null)
          for (final r in Region.values) ...[
            _header(context, r.label, '${kProviderPresets.where((p) => p.region == r).length}'),
            _grid(kProviderPresets.where((p) => p.region == r).toList(), configured),
          ]
        else
          _grid(presets, configured),
        if (presets.isEmpty && more.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Text(_catalog == null ? l10n.addProviderLoadingCatalog : l10n.addProviderNoMatch(q),
                  textAlign: TextAlign.center, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
            ),
          ),
        if (more.isNotEmpty) ...[
          _header(context, l10n.addProviderCatalog, l10n.addProviderMatches(more.length)),
          SliverList.builder(
            itemCount: more.length,
            itemBuilder: (context, i) {
              final c = more[i];
              return ContentWidth(
                max: 960,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.lg),
                  child: ListTile(
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Corners.lg)),
                    leading: ProviderLogo(providerId: '${c['id']}', name: '${c['name']}', networkLogo: '${c['logo']}'),
                    title: Text('${c['name']}'),
                    subtitle: Text(l10n.addProviderCatalogEntry(c['models'], c['base_url']), maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: configured.contains(c['id']) ? Icon(Icons.check_circle_rounded, color: cs.primary) : const Icon(Icons.chevron_right_rounded),
                    onTap: () => _open(ProviderSetupPage.catalog(entry: c)),
                  ),
                ),
              );
            },
          ),
        ],
        _header(context, l10n.addProviderNotFound, null),
        SliverToBoxAdapter(
          child: ContentWidth(
            max: 960,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Material(
                  color: cs.tertiaryContainer.withValues(alpha: .55),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Corners.xl),
                    side: BorderSide(color: cs.tertiary.withValues(alpha: .35)),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _open(const ProviderSetupPage.blank()),
                    child: Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Row(children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: ShapeDecoration(
                            color: cs.tertiary,
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.md)),
                          ),
                          child: Icon(Icons.add_link_rounded, color: cs.onTertiary),
                        ),
                        const SizedBox(width: Space.lg),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(l10n.providerCustom, style: tt.titleSmall?.copyWith(color: cs.onTertiaryContainer)),
                            const SizedBox(height: Space.xxs),
                            Text(l10n.addProviderCompatibleHint, style: tt.bodySmall?.copyWith(color: cs.onTertiaryContainer.withValues(alpha: .85))),
                          ]),
                        ),
                        Icon(Icons.arrow_forward_rounded, color: cs.onTertiaryContainer),
                      ]),
                    ),
                  ),
                ),
                const SizedBox(height: Space.md),
                Text(
                  _catalogError != null
                      ? l10n.addProviderCatalogError(_catalogError!)
                      : _catalog == null
                          ? l10n.addProviderCatalogLoading
                          : l10n.addProviderSearchesMore(moreCount),
                  style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: Space.huge),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  Widget _grid(List<ProviderPreset> presets, Set<String> configured) => SliverPadding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        sliver: SliverToBoxAdapter(
          child: ContentWidth(
            max: 960,
            child: LayoutBuilder(builder: (context, c) {
              final cols = (c.maxWidth / 220).floor().clamp(2, 4);
              final w = (c.maxWidth - Space.sm * (cols - 1)) / cols;
              return Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
                for (final p in presets)
                  SizedBox(
                    width: w,
                    child: _PresetTile(
                      preset: p,
                      added: configured.contains(p.providerId),
                      onTap: () => _open(ProviderSetupPage.preset(preset: p)),
                    ),
                  ),
              ]);
            }),
          ),
        ),
      );

  Widget _header(BuildContext context, String title, String? trailing) => SliverToBoxAdapter(
        child: ContentWidth(
          max: 960,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg + Space.xs, Space.xl, Space.lg, Space.sm),
            child: Row(children: [
              Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Theme.of(context).colorScheme.primary)),
              if (trailing != null) ...[
                const SizedBox(width: Space.sm),
                Text(trailing, style: Theme.of(context).textTheme.labelMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
              ],
            ]),
          ),
        ),
      );
}

class _PresetTile extends StatefulWidget {
  const _PresetTile({required this.preset, required this.added, required this.onTap});
  final ProviderPreset preset;
  final bool added;
  final VoidCallback onTap;
  @override
  State<_PresetTile> createState() => _PresetTileState();
}

class _PresetTileState extends State<_PresetTile> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final p = widget.preset;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (kind, kindIcon) = p.region == Region.local
        ? (l10n.commonLocal, Icons.computer_rounded)
        : p.builtin
            ? (l10n.addProviderKeyOnly, Icons.key_rounded)
            : (l10n.addProviderCompatible, Icons.link_rounded);
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(_hover ? Corners.xl : Corners.lgIncreased),
      side: widget.added ? BorderSide(color: cs.primary.withValues(alpha: .5)) : BorderSide.none,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: Motion.durationOf(context, Motion.medium1),
        curve: Motion.emphasized,
        height: 136,
        decoration: ShapeDecoration(color: _hover ? cs.surfaceContainerHigh : cs.surfaceContainerLow, shape: shape),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: shape,
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  AnimatedScale(scale: _hover ? 1.08 : 1, duration: Motion.durationOf(context, Motion.medium2), curve: Motion.emphasized, child: ProviderLogo(providerId: p.providerId, size: 44)),
                  const Spacer(),
                  _Pill(
                    icon: widget.added ? Icons.check_rounded : kindIcon,
                    text: widget.added ? l10n.addProviderAdded : kind,
                    accent: widget.added,
                  ),
                ]),
                const Spacer(),
                Text(p.name, style: tt.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: Space.xxs),
                Text(p.blurb.isEmpty ? (p.builtin ? l10n.addProviderBuiltInKeyOnly : p.baseUrl) : p.blurb,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.icon, required this.text, this.accent = false});
  final IconData icon;
  final String text;
  final bool accent;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = accent ? cs.onPrimary : cs.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.fromLTRB(Space.xs + Space.xxs, Space.xxs, Space.sm, Space.xxs),
      decoration: BoxDecoration(
        color: accent ? cs.primary : cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Corners.full),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 12, color: fg),
        const SizedBox(width: Space.xs),
        Text(text, style: Theme.of(context).textTheme.labelSmall?.copyWith(color: fg)),
      ]),
    );
  }
}
