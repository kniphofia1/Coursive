import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/report_screen.dart';
import '../../widgets/states.dart';
import '../plugins/plugins_page.dart';
import '../../core/shell_navigation.dart';
import '../../shell_layout.dart';
import 'about_page.dart';
import 'asr_settings.dart';
import 'data_settings.dart';
import 'desk_trust_page.dart';
import 'diagnostics.dart';
import 'knowledge_settings.dart';
import 'mineru_settings.dart';
import 'settings_common.dart';
import 'settings_focus.dart';
import 'watch_settings.dart';
import '../../l10n/l10n.dart';
import 'appearance_settings.dart';
import '../study_canvas/handwriting_fonts.dart';
import 'assistant_settings.dart';
import 'playback_settings.dart';
import 'settings_account.dart';
import 'settings_navigation.dart';
import 'settings_tiles.dart';

/// One row in the list pane and the pane it opens.
final _categories = [
  SettingsCategory(
    'account',
    l10n.settingsAccount,
    Icons.account_circle_outlined,
    l10n.settingsAccountHint,
    [
      l10n.onboardReopen,
      l10n.settingsProfileKeyword,
      l10n.sourcesTitle,
      l10n.loginSignIn,
      l10n.sourceSignOut,
      l10n.lmsTitle,
    ],
  ),
  SettingsCategory(
    'appearance',
    l10n.settingsAppearance,
    Icons.palette_outlined,
    l10n.settingsAppearanceHint,
    [
      l10n.settingsDarkMode,
      l10n.settingsThemeColor,
      l10n.settingsSystemAccent,
      l10n.settingsSchemeStyle,
      l10n.settingsContrast,
      l10n.settingsFont,
      l10n.settingsTextSize,
      l10n.settingsCompact,
      l10n.settingsReduceMotion, //
      l10n.settingsLectureView,
      l10n.settingsDefaultSpeed,
      l10n.settingsBoostSpeed,
      l10n.settingsSeekStepKeyword,
      l10n.settingsSubtitleSize,
      l10n.settingsResume,
      l10n.settingsShowSubtitles,
      l10n.settingsSlidesFollow,
      l10n.settingsShortcuts,
    ],
  ),
  SettingsCategory(
    'assistant',
    l10n.settingsAssistant,
    Icons.auto_awesome_outlined,
    l10n.settingsAssistantHint,
    [
      l10n.deskTrustTitle,
      l10n.settingsModels,
      l10n.settingsVisionModel,
      l10n.settingsBotKeyword,
      l10n.settingsRuntimeKeyword,
      l10n.settingsUsage,
      l10n.commonScheduledTasks, //
      l10n.settingsDockKeyword,
      l10n.settingsBubblesKeyword,
      l10n.settingsShowThinking,
      l10n.settingsStreamAnimation,
      l10n.settingsChatTextSize,
      l10n.commonPlugins,
    ],
  ),
  SettingsCategory(
    'transfer',
    l10n.settingsTransfer,
    Icons.download_outlined,
    l10n.settingsTransferHint,
    [
      l10n.settingsConnectionsKeyword,
      l10n.settingsVideoParallel,
      l10n.settingsRateLimit,
      l10n.settingsStream, //
      l10n.assetAsr,
      l10n.settingsAsrChannels,
      l10n.settingsLocalModels,
      l10n.asrDeleteVideo,
      l10n.settingsMineru,
    ],
  ),
  SettingsCategory(
    'knowledge',
    l10n.settingsKnowledge,
    Icons.local_library_outlined,
    l10n.settingsKnowledgeHint,
    [
      'Obsidian',
      'Notion',
      l10n.knowledgeScopeTitle,
      l10n.knowledgeScopeTranscripts,
      l10n.settingsLibraryLocation,
      l10n.knowledgeFolderTemplates,
      l10n.settingsSkillExport,
    ],
  ),
  SettingsCategory(
    'data',
    l10n.settingsData,
    Icons.cloud_sync_outlined,
    l10n.settingsDataHint,
    [
      'WebDAV',
      l10n.webdavJianguoyun,
      'Nextcloud',
      l10n.dataSyncTitle,
      l10n.commonAutoSync,
      l10n.settingsSyncMedia,
      l10n.backupExport,
      l10n.backupRestore,
      l10n.storageTitle,
      l10n.settingsCleanCache,
      l10n.storageCompact,
    ],
  ),
  SettingsCategory(
    'notifications',
    l10n.commonNotifications,
    Icons.notifications_outlined,
    l10n.settingsNotificationsHint,
    [
      l10n.settingsWatchKeyword,
      l10n.watchCheckNow,
      l10n.settingsRemindersKeyword,
    ],
  ),
  SettingsCategory(
    'diagnostics',
    l10n.settingsDiagnostics,
    Icons.monitor_heart_outlined,
    l10n.settingsDiagnosticsHint,
    [
      l10n.settingsDaemonKeyword,
      'ffmpeg',
      'Pi Agent',
      l10n.diagDaemonLog,
      l10n.diagAgentLog,
      l10n.settingsRestartKeyword,
    ],
  ),
  SettingsCategory(
    'about',
    l10n.settingsAbout,
    Icons.info_outline_rounded,
    l10n.settingsAboutHint,
    [
      l10n.aboutCheckUpdates,
      l10n.aboutRepo,
      l10n.aboutFeedback,
      'GitHub',
      'OTA',
    ],
  ),
];

/// The bot's section names (agent/src/operate.mjs) → categories.
const _sectionAliases = {
  'player': 'appearance',
  'models': 'assistant',
  'plugins': 'assistant',
  'downloads': 'transfer',
  'transcript': 'transfer',
  'courseware': 'transfer',
  'obsidian': 'knowledge',
  'notion': 'knowledge',
  'sync': 'data',
  'backup': 'data',
  'storage': 'data',
};

/// Width from which the list and the open category sit side by side.
const double _twoPaneWidth = 840;

/// The most a pane's column takes, a comfortable measure for its text.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final SettingsFocus _focus;
  late final _settings = ServerSettings(context.read<AppState>().api);
  final _query = TextEditingController();
  String _selected = _categories.first.id;
  bool _twoPane = true;

  @override
  void initState() {
    super.initState();
    _settings.load().catchError((_) {});
    _focus = context.read<SettingsFocus>()..addListener(_deepLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _deepLink());
  }

  @override
  void dispose() {
    _focus.removeListener(_deepLink);
    _settings.dispose();
    _query.dispose();
    super.dispose();
  }

  void _deepLink() {
    final s = _focus.value;
    if (s == null || !mounted) return;
    _focus.value = null;
    final id = _sectionAliases[s] ?? s;
    if (!_categories.any((category) => category.id == id)) return;
    Navigator.of(context).popUntil((r) => r.isFirst);
    _query.clear();
    _open(id);
  }

  /// Saves a setting; failures show as a snackbar.
  Future<void> _put(String key, Object? value) async {
    try {
      await _settings.put(key, value);
    } catch (e) {
      if (mounted) {
        showToast(context, l10n.commonSaveFailed(e), kind: ToastKind.error);
      }
    }
  }

  void _open(String id) {
    setState(() => _selected = id);
    if (_twoPane) return;
    final c = _categories.firstWhere((c) => c.id == id);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(c.title)),
          body: _pane(c, header: false),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Route transitions paint a background above the shell's Material, so the
    // category tiles need their own to show selection and ink.
    return ReportScreen(
      value: {'screen': l10n.commonSettings},
      child: Material(
        type: MaterialType.transparency,
        child: LayoutBuilder(
          builder: (context, box) {
            _twoPane = box.maxWidth >= _twoPaneWidth;
            if (!_twoPane) return _list(context);
            final c = _categories.firstWhere((c) => c.id == _selected);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: box.maxWidth >= 1200 ? 360 : 320,
                  child: _list(context),
                ),
                Expanded(
                  child: AnimatedSwitcher(
                    duration: context.watch<UiPrefs>().reduceMotion
                        ? Duration.zero
                        : Motion.medium2,
                    switchInCurve: Motion.emphasizedDecelerate,
                    switchOutCurve: Motion.emphasizedAccelerate,
                    transitionBuilder: (child, a) => FadeTransition(
                      opacity: a,
                      child: SlideTransition(
                        position: Tween(
                          begin: const Offset(0, 0.02),
                          end: Offset.zero,
                        ).animate(a),
                        child: child,
                      ),
                    ),
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.topLeft,
                      children: [...previous, ?current],
                    ),
                    child: KeyedSubtree(
                      key: ValueKey(c.id),
                      child: _pane(c, header: true),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  // ---- list pane ----

  Widget _list(BuildContext context) {
    final compact = context.isCompact;
    final cs = Theme.of(context).colorScheme;
    final q = _query.text.trim().toLowerCase();
    final pad = compact ? Space.lg : Space.xl;
    // Pages the current navigation leaves out; the rail shows them all.
    final prefs = context.watch<UiPrefs>();
    final shown = compact ? NavLayout.dock(prefs) : NavLayout.railOrder(prefs);
    final hidden = [
      for (final i in const [Tabs.downloads, Tabs.tasks, Tabs.plugins])
        if (!shown.contains(i)) i,
    ];
    return ListView(
      padding: EdgeInsets.fromLTRB(
        _twoPane ? Space.lg : pad,
        compact ? Space.xl : Space.xxl,
        _twoPane ? Space.sm : pad,
        Space.huge + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        ContentWidth(
          max: 720,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Space.sm),
                child: Text(l10n.commonSettings, style: context.pageTitleStyle),
              ),
              const SizedBox(height: Space.lg),
              SearchBar(
                controller: _query,
                hintText: l10n.settingsSearch,
                elevation: const WidgetStatePropertyAll(0),
                backgroundColor: WidgetStatePropertyAll(
                  cs.surfaceContainerHigh,
                ),
                leading: const Icon(Icons.search_rounded),
                trailing: [
                  if (q.isNotEmpty)
                    IconButton(
                      tooltip: l10n.commonClear,
                      onPressed: () => setState(_query.clear),
                      icon: const Icon(Icons.close_rounded),
                    ),
                ],
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: Space.lg),
              if (q.isEmpty && hidden.isNotEmpty) ...[
                for (final i in hidden) SettingsDestinationTile(tab: i),
                const SizedBox(height: Space.lg),
              ],
              if (q.isEmpty)
                for (final c in _categories)
                  SettingsCategoryTile(
                    category: c,
                    selected: _twoPane && c.id == _selected,
                    onTap: () => _open(c.id),
                  )
              else
                ..._results(context, q),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _results(BuildContext context, String q) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final hits = [
      for (final c in _categories)
        for (final item in [c.title, ...c.items])
          if (item.toLowerCase().contains(q)) (c, item),
    ];
    if (hits.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.lg,
            vertical: Space.xl,
          ),
          child: Text(
            l10n.settingsNoMatch(_query.text.trim()),
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      ];
    }
    return [
      for (final (c, item) in hits)
        ListTile(
          shape: const StadiumBorder(),
          leading: Icon(c.icon, color: cs.onSurfaceVariant),
          title: Text(item),
          subtitle: item == c.title ? null : Text(c.title),
          onTap: () => _open(c.id),
        ),
    ];
  }

  // ---- detail pane ----

  Widget _pane(SettingsCategory c, {required bool header}) {
    final column = ListenableBuilder(
      listenable: _settings,
      builder: (context, _) {
        final tt = Theme.of(context).textTheme;
        final cs = Theme.of(context).colorScheme;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (header) ...[
              Padding(
                padding: const EdgeInsets.only(left: Space.xs),
                child: Text(c.title, style: tt.headlineSmall),
              ),
              Padding(
                padding: const EdgeInsets.only(left: Space.xs, top: Space.xs),
                child: Text(
                  c.summary,
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              ),
            ],
            ..._sections(context, c.id),
          ],
        );
      },
    );
    final key = PageStorageKey('settings-${c.id}');
    if (header) return SettingsWidePane(storageKey: key, child: column);
    final pad = context.isCompact ? Space.lg : Space.xl;
    return ListView(
      key: key,
      padding: EdgeInsets.fromLTRB(
        pad,
        Space.sm,
        pad,
        Space.huge + MediaQuery.paddingOf(context).bottom,
      ),
      children: [ContentWidth(max: settingsColumnWidth, child: column)],
    );
  }

  List<Widget> _sections(BuildContext context, String id) {
    final server = _settings.values;
    return switch (id) {
      'account' => [
        const SizedBox(height: Space.xl),
        const SettingsAccountSection(),
        ListTile(
          leading: const Icon(Icons.school_outlined),
          title: Text(l10n.onboardReopen),
          onTap: () {
            context.read<UiPrefs>().update((p) => p.onboardingRequested = true);
            ShellNav.goTo(Tabs.home);
          },
        ),
        SettingsGroup(
          title: l10n.sourcesTitle,
          icon: Icons.extension_outlined,
          children: const [SettingsSourcesEntry()],
        ),
      ],
      'appearance' => [
        SettingsGroup(
          title: l10n.settingsAppearanceGroup,
          icon: Icons.palette_outlined,
          children: [SettingsAppearance()],
        ),
        SettingsGroup(
          title: l10n.commonPlay,
          icon: Icons.play_circle_outline_rounded,
          children: [SettingsPlayerSettings()],
        ),
        SettingsGroup(
          title: l10n.homeLayoutSettings,
          icon: Icons.dashboard_customize_outlined,
          children: const [SettingsLayoutSettings()],
        ),
        SettingsGroup(
          title:l10n.inkBeautyFonts,icon:Icons.draw_outlined,
          children:[ListTile(title:Text(l10n.inkBeautyFonts),trailing:const Icon(Icons.chevron_right),
            onTap:()=>Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>Scaffold(
              appBar:AppBar(title:Text(l10n.inkBeautyFonts)),body:const SingleChildScrollView(child:HandwritingSettings())))))],
        ),
      ],
      'assistant' => [
        SettingsGroup(
          title: l10n.commonAssistant,
          icon: Icons.auto_awesome_outlined,
          children: [
            SettingsAssistantSettings(),
            ListTile(
              leading: const Icon(Icons.verified_user_outlined),
              title: Text(l10n.deskTrustTitle),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      DeskTrustPage(api: context.read<AppState>().api),
                ),
              ),
            ),
          ],
        ),
        SettingsGroup(
          title: l10n.commonPlugins,
          icon: Icons.extension_outlined,
          children: [PluginSettingsSection()],
        ),
      ],
      'transfer' => [
        SettingsGroup(
          title: l10n.commonDownload,
          icon: Icons.download_outlined,
          children: [_downloads(context)],
        ),
        SettingsGroup(
          title: l10n.assetTranscript,
          icon: Icons.graphic_eq_rounded,
          children: [AsrSettings(server: server, put: _put)],
        ),
        SettingsGroup(
          title: l10n.assetParse,
          leading: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: Image.asset(
              'assets/brands/mineru.png',
              width: 18,
              height: 18,
            ),
          ),
          children: const [MinerUSettings()],
        ),
      ],
      'knowledge' => [KnowledgeSettings(settings: _settings)],
      'data' => const [DataSettings()],
      'notifications' => [
        SettingsGroup(
          title: l10n.settingsWatchGroup,
          icon: Icons.notifications_outlined,
          children: [WatchSettings(server: server, put: _put)],
        ),
      ],
      'about' => const [AboutSection()],
      _ => const [Diagnostics()],
    };
  }

  num _num(String k, num d) => (_settings.values[k] as num?) ?? d;

  Widget _downloads(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final conns = _num('download.max_conns', 8).toDouble();
    final par = _num('download.video_parallel', 2).toDouble();
    final limit = _num('download.rate_limit', 0).toInt();
    final stream = '${_settings.values['download.stream'] ?? ''}';
    final limits = [
      (0, l10n.commonUnlimited),
      (2 << 20, '2 MB/s'),
      (5 << 20, '5 MB/s'),
      (10 << 20, '10 MB/s'),
      (20 << 20, '20 MB/s'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSliderTile(
          title: l10n.settingsConnections,
          subtitle: l10n.settingsConnectionsHint,
          value: conns,
          min: 1,
          max: 16,
          divisions: 15,
          label: l10n.settingsConnectionsValue(conns.round()),
          onChanged: (v) => _settings.set('download.max_conns', v.round()),
          onChangeEnd: (v) => _put('download.max_conns', v.round()),
        ),
        SettingsSliderTile(
          title: l10n.settingsVideoParallel,
          value: par,
          min: 1,
          max: 4,
          divisions: 3,
          label: l10n.settingsVideoParallelValue(par.round()),
          onChanged: (v) => _settings.set('download.video_parallel', v.round()),
          onChangeEnd: (v) => _put('download.video_parallel', v.round()),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.settingsRateLimit),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final (v, l) in limits)
                  ChoiceChip(
                    label: Text(l),
                    selected: limit == v,
                    onSelected: (_) => _put('download.rate_limit', v),
                  ),
              ],
            ),
          ),
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.settingsStream),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: Wrap(
              spacing: Space.sm,
              children: [
                for (final (v, l) in [
                  ('', l10n.commonAuto),
                  (l10n.streamScreen, l10n.streamScreen),
                  (l10n.streamTeacher, l10n.streamTeacher),
                  (l10n.streamStudent, l10n.streamStudent),
                ])
                  ChoiceChip(
                    label: Text(l),
                    selected: stream == v,
                    onSelected: (_) => _put('download.stream', v),
                  ),
              ],
            ),
          ),
        ),
        Text(
          l10n.settingsStreamHint,
          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// A category row. The account row shows who is signed in.
