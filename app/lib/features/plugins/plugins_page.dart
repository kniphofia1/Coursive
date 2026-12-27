import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/selection.dart';
import '../../widgets/states.dart';
import '../sources/source_market.dart';
import '../sources/sources_page.dart';
import 'plugin_gallery.dart';
import '../../l10n/l10n.dart';
import 'plugin_consent.dart';
import 'plugin_controls.dart';
import 'plugin_detail.dart';
import 'plugin_launcher.dart';
import 'plugin_market_cards.dart';
export 'plugin_launcher.dart' show PluginPageLauncher;
export 'plugin_controls.dart'
    show pluginsView, openPlugins, PluginSettingsSection;
export 'plugin_consent.dart' show installPlugin, ConsentDialog;
export 'plugin_detail.dart' show PluginDetailPage, PluginDetailView;
export 'plugin_settings_form.dart' show PluginSettingsForm;

/// The 插件 tab. 发现 browses the catalogs and opens a plugin in a side pane;
/// 已安装 lists installed plugins beside the selected one's detail. Narrow
/// windows push the detail instead.
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});
  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

// Offline examples cannot grant trust. An added catalog can describe a
// locally installed package, but only a verified source can enable install.
Map<String, dynamic>? galleryHostListing(
  Map<String, dynamic> row,
  Map<String, dynamic>? installed,
) {
  final source = row['source'];
  if (source is! String || source.isEmpty) return null;
  if (source.startsWith('bundled:') && row['official'] == true) return row;
  if (source.startsWith('index:') &&
      (row['official'] == true || row['community'] == true)) {
    return row;
  }
  if (installed == null ||
      installed['id'] != row['id'] ||
      installed['source'] != source) {
    return null;
  }
  // index: packages are staged by the daemon against signed metadata,
  // including ones discovered through a user-added catalog.
  if (source == 'index:${installed['id']}@${installed['version']}') return row;
  return {...row, 'installedOnly': true};
}

class _PluginsPageState extends State<PluginsPage> {
  Map<String, dynamic>? _catalog;
  Object? _catalogError;
  bool _fetching = false;
  int _marketRevision = 0;
  Map<String, Map<String, dynamic>> _sourceListings = {};
  void _sourcesChanged(List<Map<String, dynamic>> listings) {
    if (mounted) {
      setState(
        () => _sourceListings = {
          for (final p in listings) 'source/${p['id']}': p,
        },
      );
    }
  }

  final _compareExamples = ValueNotifier(true);

  void _examples() {
    final store = context.read<PluginStore>();
    final sources = context.read<AppState>().plugins;
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.galleryTitle),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: PluginGallery(
              compare: _compareExamples,
              installed: {
                for (final p in store.installed) 'host/${p['id']}',
                for (final p in sources) 'source/${p.id}',
              },
              verified: {
                ..._sourceListings,
                for (final row in _listings)
                  'host/${row['id']}': ?galleryHostListing(
                    row,
                    store.byId(row['id']),
                  ),
              },
              install: (id, source) async {
                Navigator.pop(dialog);
                if (!mounted) return;
                if (source) {
                  if (_sourceListings['source/$id']?['available'] == true) {
                    await installListedSource(context, id);
                  }
                } else {
                  final row = _listing(id);
                  if (row != null &&
                      (row['official'] == true || row['community'] == true)) {
                    await _install(row);
                  }
                }
              },
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l10n.commonClose),
          ),
        ],
      ),
    );
  }

  String _query = '';
  String get _category => pluginMarketCategory.value;
  String? _picked; // 发现: the plugin in the side pane
  Map<String, dynamic>? _shown; // 发现: the pane's content, kept while it closes
  ({String id, bool source})? _selected; // 已安装: the plugin beside the list
  final _pick = SelectionController(); // 已安装: plugins picked for the bar

  @override
  void initState() {
    super.initState();
    pluginsView.addListener(_onView);
    pluginMarketCategory.addListener(_onView);
    _pick.addListener(_onView);
    final store = context.read<PluginStore>();
    if (store.ready) {
      store.load();
      _loadCatalog();
    }
  }

  @override
  void dispose() {
    pluginsView.removeListener(_onView);
    pluginMarketCategory.removeListener(_onView);
    _compareExamples.dispose();
    _pick.dispose();
    super.dispose();
  }

  void _onView() {
    if (pluginsView.value != 1 && _pick.active) _pick.end();
    setState(() {});
  }

  /// Enables, disables or uninstalls the picked plugins.
  Future<void> _bulk(PluginStore store, String action) async {
    final picked = store.installed.where((p) => _pick.contains('${p['id']}'));
    final targets = switch (action) {
      'enable' => picked.where((p) => p['state'] == 'disabled'),
      'disable' => picked.where((p) => p['enabled'] == true),
      _ => picked,
    }.map((p) => '${p['id']}').toList();
    if (targets.isEmpty) return;
    if (action == 'uninstall' &&
        !await confirmBulkDelete(
          context,
          targets.length,
          l10n.pluginsUninstallBody,
          action: l10n.commonUninstall,
        )) {
      return;
    }
    final r = await runForEach(
      targets,
      (id) => action == 'uninstall'
          ? store.uninstall(id)
          : store.update(id, {'enabled': action == 'enable'}),
    );
    if (!mounted) return;
    _pick.end();
    showBulkResult(context, switch (action) {
      'enable' => l10n.commonEnabled,
      'disable' => l10n.commonDisabled,
      _ => l10n.pluginsUninstalled,
    }, r);
  }

  Future<void> _loadCatalog() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _catalogError = null;
    });
    try {
      final c = await context.read<PluginStore>().catalog();
      if (!mounted) return;
      setState(() {
        _catalog = c;
        _catalogError = null;
        if (_shown != null) _shown = _listing('${_shown!['id']}') ?? _shown;
      });
    } catch (e) {
      if (mounted) setState(() => _catalogError = e);
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  Future<void> _refresh() {
    if (!mounted) return Future.value();
    setState(() {
      _marketRevision++;
      _sourceListings = {};
    });
    final store = context.read<PluginStore>();
    return Future.wait([
      context.read<AppState>().loadSources(),
      if (store.ready) ...[store.load(), _loadCatalog()],
    ]);
  }

  List<Map<String, dynamic>> get _listings => [
    for (final p in jsonList(_catalog?['plugins']))
      (p as Map).cast<String, dynamic>(),
  ];

  Map<String, dynamic>? _listing(String id) =>
      _listings.where((p) => p['id'] == id).firstOrNull;

  bool _matches(Map<String, dynamic> p) {
    if (_category.isNotEmpty &&
        !jsonList(p['categories']).contains(_category)) {
      return false;
    }
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [
      'title',
      'summary',
      'description',
      'id',
      'author',
    ].any((k) => '${p[k] ?? ''}'.toLowerCase().contains(q));
  }

  void _openDetail(Map<String, dynamic> entry) => Navigator.of(context)
      .push(
        MaterialPageRoute(
          builder: (_) =>
              PluginDetailPage(entry: entry, onChanged: _loadCatalog),
        ),
      )
      .then((_) => _loadCatalog());

  Future<void> _install(Map<String, dynamic> p) async {
    if (await installPlugin(context, '${p['source']}')) _loadCatalog();
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<PluginStore>();
    final sources = context.watch<AppState>().plugins;
    if (store.ready &&
        _catalog == null &&
        _catalogError == null &&
        !_fetching) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _catalog == null) _loadCatalog();
      });
    }
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth < 600;
          final wide = box.maxWidth >= 880;
          final pad = compact ? Space.lg : Space.xl;
          final view = pluginsView.value;
          final Widget body;
          if (view == 0) {
            body = _discover(store, pad, box.maxWidth, wide);
          } else if (!store.ready && sources.isEmpty) {
            body = EmptyState(
              icon: Icons.extension_outlined,
              title: l10n.pluginsAfterAssistant,
              body: l10n.pluginsNeedAssistant,
            );
          } else {
            body = _installed(store, sources, pad, box.maxWidth, wide);
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .45),
                child: SingleChildScrollView(
                  primary: false,
                  child: _header(store, sources, pad, compact),
                ),
              ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.medium2),
                  switchInCurve: Motion.emphasizedDecelerate,
                  switchOutCurve: Motion.emphasizedAccelerate,
                  layoutBuilder: pluginFill,
                  child: KeyedSubtree(key: ValueKey(view), child: body),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _header(
    PluginStore store,
    List<SourcePlugin> sources,
    double pad,
    bool compact,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final n = store.installed.length + sources.length;
    final on = store.active.length + sources.where((p) => p.enabled).length;
    final attention = store.attention;
    final updates = _listings.where((p) => p['update'] == true).length;
    final sub = n == 0
        ? l10n.pluginsSubtitle
        : [
            l10n.pluginsInstalledCount(n),
            on == n ? l10n.commonAllEnabled : l10n.pluginsEnabledCount(on),
            if (attention > 0) l10n.pluginsAttentionCount(attention),
            if (updates > 0) l10n.pluginsUpdatesCount(updates),
          ].join(' · ');
    return ContentWidth(
      max: kMaxContentWidth + 200,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          pad,
          compact ? Space.xl : Space.xxl,
          pad,
          Space.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.commonPlugins, style: context.pageTitleStyle),
            const SizedBox(height: Space.xs),
            Text(
              sub,
              style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: Space.lg),
            Row(
              children: [
                SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 0,
                      icon: Icon(Icons.explore_outlined),
                      label: Text(l10n.pluginsDiscoverTab),
                    ),
                    ButtonSegment(
                      value: 1,
                      icon: Badge(
                        isLabelVisible: attention > 0,
                        child: const Icon(Icons.extension_outlined),
                      ),
                      label: Text(
                        n == 0
                            ? l10n.commonInstalled
                            : l10n.pluginsInstalledTab(n),
                      ),
                    ),
                  ],
                  selected: {pluginsView.value},
                  onSelectionChanged: (v) => pluginsView.value = v.first,
                ),
                const Spacer(),
                PluginSourcesMenu(
                  compact: compact,
                  onChanged: _refresh,
                  examples: _examples,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The detail of [entry] in a tonal pane, cross-fading between plugins.
  Widget _pane(Map<String, dynamic> entry, {VoidCallback? onClose}) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: Corners.all(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: AnimatedSwitcher(
        duration: Motion.durationOf(context, Motion.medium2),
        switchInCurve: Motion.emphasizedDecelerate,
        switchOutCurve: Motion.emphasizedAccelerate,
        layoutBuilder: pluginFill,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0.02, 0),
              end: Offset.zero,
            ).animate(a),
            child: child,
          ),
        ),
        child: PluginDetailView(
          key: ValueKey(entry['id']),
          entry: entry,
          embedded: true,
          onClose: onClose,
          onChanged: _loadCatalog,
        ),
      ),
    );
  }

  Widget _discover(PluginStore store, double pad, double width, bool wide) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;

    final all = store.ready ? _listings : <Map<String, dynamic>>[];
    final filtering = _query.trim().isNotEmpty || _category.isNotEmpty;
    final shown = all.where(_matches).toList();
    final featured = filtering
        ? const <Map<String, dynamic>>[]
        : all.where((p) => p['featured'] == true).toList();
    final cats = {
      'source',
      for (final p in all) ...jsonList(p['categories']).map((c) => '$c'),
    }.where(pluginCategories.containsKey).toList();
    final errors = jsonList(_catalog?['errors']);
    final indexProblem = '${_catalog?['index']?['error'] ?? ''}'.trim();
    // Official plugins first, then one section per added catalog.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final p in shown) {
      final group = switch (p) {
        {'official': true} => '',
        {'community': true} => l10n.pluginsCommunity,
        _ => '${p['catalog'] ?? l10n.pluginsOtherSource}',
      };
      groups.putIfAbsent(group, () => []).add(p);
    }
    void open(Map<String, dynamic> p) {
      if (!wide) return _openDetail(p);
      setState(() {
        _picked = '${p['id']}';
        _shown = p;
      });
    }

    Widget grid(List<Map<String, dynamic>> plugins) => LayoutBuilder(
      builder: (context, c) {
        final cols = (c.maxWidth / 300).floor().clamp(1, 4);
        final w = (c.maxWidth - (cols - 1) * Space.md) / cols;
        return Wrap(
          spacing: Space.md,
          runSpacing: Space.md,
          children: [
            for (final p in plugins)
              SizedBox(
                width: w,
                child: PluginMarketCard(
                  plugin: p,
                  installed: store.byId('${p['id']}') != null,
                  selected: wide && _picked == p['id'],
                  onTap: () => open(p),
                  onInstall: () => _install(p),
                ),
              ),
          ],
        );
      },
    );

    final list = RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          pad,
          0,
          pad,
          Space.huge + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (_fetching ||
              (store.ready && _catalog == null && _catalogError == null))
            const Padding(padding: EdgeInsets.all(16), child: CenteredLoader())
          else if (_catalogError != null ||
              indexProblem.isNotEmpty ||
              errors.isNotEmpty)
            ErrorState(error: UserFacingError(l10n.pluginCatalogFailed), onRetry: _refresh),
          SearchBar(
            hintText: l10n.pluginsSearch,
            constraints: const BoxConstraints(minHeight: 52, maxWidth: 640),
            leading: const Padding(
              padding: EdgeInsets.only(left: Space.sm),
              child: Icon(Icons.search_rounded),
            ),
            elevation: const WidgetStatePropertyAll(0),
            backgroundColor: WidgetStatePropertyAll(cs.surfaceContainerHigh),
            onChanged: (v) => setState(() => _query = v),
          ),
          const SizedBox(height: Space.md),

          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              FilterChip(
                label: Text(l10n.commonAll),
                selected: _category.isEmpty,
                onSelected: (_) => pluginMarketCategory.value = '',
              ),
              for (final c in cats)
                FilterChip(
                  label: Text(pluginCategories[c]!),
                  selected: _category == c,
                  onSelected: (on) => pluginMarketCategory.value = on ? c : '',
                ),
            ],
          ),
          if (featured.isNotEmpty) ...[
            const SizedBox(height: Space.xl),
            PluginFeatured(plugins: featured, onOpen: open),
          ],
          SourceMarketSection(
            key: ValueKey(_marketRevision),
            query: _query,
            category: _category,
            onListings: _sourcesChanged,
          ),
          if (shown.isEmpty &&
              _catalog != null &&
              filtering &&
              _category != 'source' &&
              !_sourceListings.values.any(_matches))
            Padding(
              padding: EdgeInsets.only(top: Space.xxl),
              child: EmptyState(
                icon: Icons.search_off_rounded,
                title: l10n.pluginsNoMatch,
                body: l10n.pluginsNoMatchBody,
              ),
            ),
          for (final MapEntry(key: name, value: plugins) in groups.entries) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xs,
                Space.xl,
                0,
                Space.md,
              ),
              child: Row(
                children: [
                  Icon(
                    name.isEmpty
                        ? Icons.verified_rounded
                        : Icons.public_rounded,
                    size: 20,
                    color: name.isEmpty ? cs.primary : cs.onSurfaceVariant,
                  ),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    child: Text(
                      name.isEmpty ? l10n.pluginsOfficial : name,
                      style: tt.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Text(
                    '${plugins.length}',
                    style: tt.titleMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
            grid(plugins),
          ],
          if (!store.ready)
            EmptyState(
              icon: Icons.extension_outlined,
              title: l10n.pluginsAfterAssistant,
              body: l10n.pluginsNeedAssistant,
            ),
        ],
      ),
    );
    if (!wide) return ContentWidth(max: kMaxContentWidth + 200, child: list);
    final paneW = width >= 1280 ? 440.0 : 380.0;
    return ContentWidth(
      max: kMaxContentWidth + 200,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: list),
          AnimatedContainer(
            duration: Motion.durationOf(context, Motion.medium4),
            curve: Motion.emphasized,
            width: _picked == null ? 0 : paneW + pad,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.centerLeft,
                minWidth: paneW + pad,
                maxWidth: paneW + pad,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(0, 0, pad, pad),
                  child: _shown == null
                      ? null
                      : _pane(
                          _shown!,
                          onClose: () => setState(() => _picked = null),
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _installed(
    PluginStore store,
    List<SourcePlugin> sources,
    double pad,
    double width,
    bool wide,
  ) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (sources.isEmpty && store.installed.isEmpty) {
      if (!store.loaded) return const CenteredLoader();
      if (store.error != null) {
        return ErrorState(error: UserFacingError(l10n.pluginCatalogFailed), onRetry: store.load);
      }
      return EmptyState(
        icon: Icons.extension_outlined,
        title: l10n.pluginsNoneInstalled,
        body: l10n.pluginsEmptyBody,
        action: FilledButton.icon(
          onPressed: () => pluginsView.value = 0,
          icon: const Icon(Icons.explore_outlined),
          label: Text(l10n.pluginsGoDiscover),
        ),
      );
    }
    final groups = [
      (
        l10n.commonNeedsAttention,
        store.installed.where(pluginNeedsAttention).toList(),
      ),
      (
        l10n.commonEnabled,
        store.installed.where((p) => p['state'] == 'enabled').toList(),
      ),
      (
        l10n.commonDisabled,
        store.installed.where((p) => p['state'] == 'disabled').toList(),
      ),
    ];
    final flat = [for (final (_, items) in groups) ...items];
    final picking = _pick.active;
    final picked = flat.where((p) => _pick.contains('${p['id']}')).toList();
    final toolbar = picking
        ? SelectionBar(
            count: picked.length,
            allSelected: picked.length == flat.length,
            onClose: _pick.end,
            onToggleAll: () => _pick.toggleAll(flat.map((p) => '${p['id']}')),
            actions: [
              SelectionAction(
                icon: Icons.toggle_on_outlined,
                label: l10n.commonEnable,
                onPressed: picked.any((p) => p['state'] == 'disabled')
                    ? () => _bulk(store, 'enable')
                    : null,
              ),
              SelectionAction(
                icon: Icons.toggle_off_outlined,
                label: l10n.commonDisable,
                onPressed: picked.any((p) => p['enabled'] == true)
                    ? () => _bulk(store, 'disable')
                    : null,
              ),
              SelectionAction(
                icon: Icons.delete_outline_rounded,
                label: l10n.commonUninstall,
                destructive: true,
                onPressed: picked.isEmpty
                    ? null
                    : () => _bulk(store, 'uninstall'),
              ),
            ],
          )
        : flat.isEmpty
        ? null
        : Align(
            alignment: AlignmentDirectional.centerEnd,
            child: SelectionStartButton(onPressed: _pick.start),
          );
    final sourceSelection = _selected?.source == true
        ? sources.where((p) => p.id == _selected?.id).firstOrNull
        : null;
    final selectedAgent = _selected?.source == false
        ? flat.where((p) => p['id'] == _selected?.id).firstOrNull ??
              flat.firstOrNull
        : flat.firstOrNull;
    final selectedSource =
        sourceSelection ?? (selectedAgent == null ? sources.firstOrNull : null);
    Future<void> toggle(Map<String, dynamic> p, bool v) async {
      try {
        await store.update('${p['id']}', {'enabled': v});
      } catch (e) {
        if (mounted) showToast(context, pluginErr(e), kind: ToastKind.error);
      }
    }

    Widget heading(String title, int count) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.md, Space.md, 0, Space.sm),
      child: Text(
        '$title · $count',
        style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant),
      ),
    );

    List<Widget> rows({required bool cards}) => [
      PluginPageLauncher(store: store),
      if (toolbar != null && !wide)
        Padding(
          padding: const EdgeInsets.only(bottom: Space.sm),
          child: toolbar,
        ),
      if (sources.isNotEmpty) ...[
        heading(l10n.sourcesMarketTitle, sources.length),
        for (final p in sources)
          Padding(
            padding: EdgeInsets.only(bottom: cards ? Space.sm : Space.xs),
            child: cards
                ? SourcePluginCard(key: ValueKey(p.id), plugin: p)
                : PluginInstalledRow(
                    plugin: {
                      'id': p.id,
                      'icon': p.icon.isEmpty ? 'school' : p.icon,
                      'title': p.title,
                      'summary': p.enabled
                          ? l10n.sourcesVersion(p.version)
                          : l10n.sourcesDisabled,
                      'state': p.enabled ? 'enabled' : 'disabled',
                    },
                    selected: p == selectedSource,
                    onTap: picking
                        ? null
                        : () => setState(
                            () => _selected = (id: p.id, source: true),
                          ),
                  ),
          ),
      ],
      for (final (title, items) in groups)
        if (items.isNotEmpty) ...[
          heading(title, items.length),
          for (final p in items)
            Padding(
              padding: EdgeInsets.only(bottom: cards ? Space.sm : Space.xs),
              child: PluginInstalledRow(
                plugin: p,
                card: cards,
                update: _listing('${p['id']}')?['update'] == true,
                picked: picking ? _pick.contains('${p['id']}') : null,
                selected: picking
                    ? _pick.contains('${p['id']}')
                    : !cards && selectedSource == null && p == selectedAgent,
                onTap: picking
                    ? () => _pick.toggle('${p['id']}')
                    : cards
                    ? () => _openDetail(_listing('${p['id']}') ?? p)
                    : () => setState(
                        () => _selected = (id: '${p['id']}', source: false),
                      ),
                onLongPress: picking ? null : () => _pick.start('${p['id']}'),
                onToggle: cards && !picking && p['state'] != 'needs_consent'
                    ? (v) => toggle(p, v)
                    : null,
              ),
            ),
        ],
    ];

    if (!wide) {
      return RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            pad,
            0,
            pad,
            120 + MediaQuery.paddingOf(context).bottom,
          ),
          children: [
            ContentWidth(
              max: 760,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows(cards: true),
              ),
            ),
          ],
        ),
      );
    }
    return ContentWidth(
      max: kMaxContentWidth + 200,
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad - Space.sm, 0, pad, pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (toolbar != null)
              Padding(
                padding: const EdgeInsets.only(bottom: Space.sm),
                child: toolbar,
              ),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: width >= 1200 ? 380 : 320,
                    child: ListView(
                      padding: const EdgeInsets.only(bottom: Space.xl),
                      children: rows(cards: false),
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: selectedSource != null
                        ? ListView(
                            children: [
                              SourcePluginCard(
                                key: ValueKey(selectedSource.id),
                                plugin: selectedSource,
                              ),
                            ],
                          )
                        : _pane(
                            _listing('${selectedAgent!['id']}') ??
                                selectedAgent,
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where plugins come from: the third-party switch, catalogs and other
/// sources, as a menu beside the view switcher.
