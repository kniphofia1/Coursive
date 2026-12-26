import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'core/app_state.dart';
import 'core/models.dart';
import 'core/shell_navigation.dart';
import 'core/plugins.dart';
import 'features/assistant/assistant_aurora.dart';
import 'features/assistant/assistant_controller.dart';
import 'features/assistant/assistant_launcher.dart';
import 'features/assistant/assistant_presentation.dart';
import 'features/assistant/bot_avatar.dart';
import 'features/assistant/bot_ops.dart';
import 'features/assistant/task_inbox.dart';
import 'features/assistant/tasks_page.dart';
import 'features/materials/materials_page.dart';
import 'features/downloads/downloads_page.dart';
import 'features/settings/app_update.dart';
import 'features/settings/library_sync_page.dart';
import 'features/settings/settings_focus.dart';
import 'features/home/home_page.dart';
import 'features/home/external_action_inbox.dart';
import 'features/library/notebooks.dart';
import 'features/notifications/notification_center.dart';
import 'features/plugins/plugins_page.dart';
import 'features/profile/profile_dialog.dart';
import 'features/schedule/schedule_page.dart';
import 'features/schedule/schedule_store.dart';
import 'features/settings/settings_page.dart';
import 'shell_layout.dart';
import 'features/sources/sources_page.dart';
import 'theme/glass.dart';
import 'theme/prefs.dart';
import 'theme/tokens.dart';
import 'widgets/glass_dock.dart';
import 'widgets/glass_rail.dart';
import 'widgets/organic_shapes.dart';
import 'widgets/page_fab.dart';
import 'widgets/report_screen.dart';
import 'widgets/states.dart';
import 'widgets/user_avatar.dart';
import 'l10n/l10n.dart';

final _dests = shellDestinations;

class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  bool _restored = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.watch<AppState>();
    if (_restored || !app.connected) return;
    _restored = true;
    final tab = Tabs.names.indexOf(app.home?.page ?? 'home');
    if (tab > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _index == Tabs.home) _select(tab);
      });
    }
  }
  final _navKeys = List.generate(
    _dests.length,
    (_) => GlobalKey<NavigatorState>(),
  );
  late final VoidCallback _detachNavigation;
  final _built = <int>{0};

  /// Pages pushed above each tab's root; the phone dock shows on roots only
  /// (M3: navigation bar on primary pages, toolbars on the ones below).
  late final _depths = List.generate(_dests.length, (_) => ValueNotifier(0));
  late final _observers = [for (final d in _depths) _DepthObserver(d)];

  /// The phone dock shrinks to the current tab while a page scrolls down.
  bool _dockSmall = false;
  StreamSubscription<String>? _notices;
  StreamSubscription? _botOps;
  StreamSubscription? _daemonNotes;
  late final ExternalActionInbox _externalActions;
  late final UiPrefs _prefs = context.read<UiPrefs>();
  late final AssistantController _assistant = context
      .read<AssistantController>();

  @override
  void initState() {
    super.initState();
    _externalActions = ExternalActionInbox(context.read<AppState>(), context);
    _detachNavigation = ShellNav.attach(_navKeys, _select, () => _index);
    // Plugin notices (coursive.notify) show wherever the user is.
    _notices = context.read<PluginStore>().notices.listen((m) {
      if (mounted) showToast(context, m, icon: Icons.extension_outlined);
    });
    // The bot's app operations (docs/specs/0007-resident-bot-and-course-agents.md)
    // and the preferences it may read.
    _botOps = _assistant.appOps.listen((op) {
      if (mounted) BotOps.run(context, op);
    });
    // New replays, lectures and Canvas items (docs/specs/0010-live-refresh.md).
    _daemonNotes = context
        .read<AppState>()
        .events
        .where((e) => e['type'] == 'notification')
        .listen((e) {
          if (!mounted) return;
          final n = (e['data'] as Map).cast<String, dynamic>();
          showToast(
            context,
            '${n['title']}',
            icon: notificationIcon('${n['kind']}'),
            action: l10n.commonView,
            onAction: () => openNotification(context, n),
          );
        });
    // A new version, once a day at most (docs/specs/draft-in-app-updates.md).
    context.read<AppUpdater?>()?.checkWhenReady(context.read<AppState>(), (r) {
      if (!mounted) return;
      showToast(
        context,
        l10n.aboutUpdateFound(r.version),
        icon: Icons.system_update_alt_rounded,
        action: l10n.commonView,
        onAction: () {
          ShellNav.goTo(Tabs.settings);
          context.read<SettingsFocus>().value = 'about';
        },
      );
    });
    _prefs.addListener(_pushPrefs);
    _pushPrefs();
  }

  void _pushPrefs() => _assistant.pushAppState(_prefs.toJson());

  @override
  void dispose() {
    _detachNavigation();
    _notices?.cancel();
    _botOps?.cancel();
    _daemonNotes?.cancel();
    _externalActions.dispose();
    _prefs.removeListener(_pushPrefs);
    for (final d in _depths) {
      d.dispose();
    }
    super.dispose();
  }

  Widget _root(int i) => switch (i) {
    Tabs.home => const HomePage(),
    Tabs.materials => const Material(child: MaterialsPage()),
    Tabs.schedule => const SchedulePage(),
    Tabs.downloads => const DownloadsPage(),
    Tabs.tasks => const TasksPage(),
    Tabs.plugins => const PluginsPage(),
    _ => const SettingsPage(),
  };

  void _select(int i) {
    if (i == _index) {
      _navKeys[i].currentState?.popUntil((r) => r.isFirst);
      return;
    }
    setState(() {
      _index = i;
      _built.add(i);
      _dockSmall = false;
    });
    unawaited(context.read<AppState>().home?.save(tab: Tabs.names[i]));
    context.read<TaskInbox>().viewing = i == Tabs.tasks;
    context.read<ScreenContext>().set({'screen': _dests[i].screen});
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () =>
            createDocument(context, ''),
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): () =>
            createDocument(context, ''),
      },
      child: Focus(autofocus: true, child: _layout(context)),
    );
  }

  Widget _layout(BuildContext context) {
    final sc = context.sizeClass;
    final app = context.watch<AppState>();
    final prefs = context.watch<UiPrefs>();
    final cs = Theme.of(context).colorScheme;
    final downloads = app.activeJobCount;
    final dueSoon = context.watch<ScheduleStore>().dueSoon;
    final unread = context.watch<TaskInbox>().unread;
    final attention = context.watch<PluginStore>().attention;

    // Tabs keep their navigators alive; switching uses an MD3 fade-through.
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        for (var i = 0; i < _dests.length; i++)
          if (_built.contains(i))
            _TabSlot(
              key: ValueKey(i),
              active: i == _index,
              child: HeroControllerScope(
                controller: MaterialApp.createMaterialHeroController(),
                child: Navigator(
                  key: _navKeys[i],
                  observers: [_observers[i]],
                  // The root reports the tab itself, so leaving a course or
                  // lecture page drops what it reported.
                  onGenerateRoute: (_) => MaterialPageRoute(
                    builder: (_) => ReportScreen(
                      value: {'screen': _dests[i].screen},
                      child: _root(i),
                    ),
                  ),
                ),
              ),
            ),
      ],
    );

    Widget icon(int i, bool sel) {
      final d = _dests[i];
      final ic = Icon(sel ? d.selected : d.icon);
      if (i == Tabs.downloads && downloads > 0) {
        return Badge.count(count: downloads, child: ic);
      }
      if (i == Tabs.schedule && dueSoon > 0) {
        return Badge.count(count: dueSoon, child: ic);
      }
      if (i == Tabs.tasks && unread > 0) {
        return Badge.count(count: unread, child: ic);
      }
      if (i == Tabs.plugins && attention > 0) {
        return Badge.count(count: attention, child: ic);
      }
      if (i == Tabs.settings &&
          sc == SizeClass.compact &&
          unread + attention > 0) {
        return Badge(child: ic);
      }
      return ic;
    }

    final body = Column(
      children: [
        for (final s in app.sources.where((s) => s.expired))
          _ExpiredBanner(source: s),
        Expanded(child: stack),
      ],
    );

    final activities = <(IconData, String, int, VoidCallback)>[
      if (downloads > 0)
        (
          Icons.downloading,
          l10n.activityDownloading,
          downloads,
          () => _select(Tabs.downloads),
        ),
      if (app.syncing)
        (
          Icons.sync,
          l10n.backgroundSyncing,
          1,
          () {
            Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const LibrarySyncPage()));
          },
        ),
      if (app.parsing > 0)
        (
          Icons.document_scanner_outlined,
          l10n.spaceOCR,
          app.parsing,
          () => _select(Tabs.materials),
        ),
    ];
    final count = activities.fold(0, (n, entry) => n + entry.$3);
    Future<void> showActivity() async {
      if (activities.length == 1) {
        activities.single.$4();
        return;
      }
      final open = await showModalBottomSheet<VoidCallback>(
        context: context,
        builder: (sheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (icon, title, n, go) in activities)
                ListTile(
                  leading: Icon(icon),
                  title: Text(title),
                  trailing: Text('$n'),
                  onTap: () => Navigator.pop(sheet, go),
                ),
            ],
          ),
        ),
      );
      if (mounted) open?.call();
    }

    Widget activity(double bottom) => Positioned(
      left: Space.lg,
      bottom: bottom,
      child: AnimatedSwitcher(
        duration: Motion.durationOf(context, Motion.medium2),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: SlideTransition(
            position: Tween(
              begin: const Offset(0, .2),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          ),
        ),
        child: count == 0
            ? const SizedBox.shrink()
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: (MediaQuery.sizeOf(context).width - 120)
                      .clamp(96, 248)
                      .toDouble(),
                ),
                child: FilledButton.tonalIcon(
                  key: const ValueKey('background-activity'),
                  onPressed: showActivity,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    elevation: 2,
                  ),
                  icon: Icon(
                    activities.length == 1
                        ? activities.single.$1
                        : Icons.pending_actions_rounded,
                    size: 18,
                  ),
                  label: Text(
                    '$count · ${activities.length == 1 ? activities.single.$2 : l10n.activityRunning}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
      ),
    );
    final content = NavigatorPopHandler(
      onPopWithResult: (_) => _navKeys[_index].currentState?.maybePop(),
      child: ShellScope(goTo: _select, child: body),
    );

    if (sc == SizeClass.compact) {
      final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
      final barTabs = NavLayout.dock(prefs);
      final selected = barTabs.contains(_index)
          ? barTabs.indexOf(_index)
          : barTabs.indexOf(Tabs.settings);
      return Scaffold(
        body: ValueListenableBuilder<int>(
          valueListenable: _depths[_index],
          builder: (context, depth, _) {
            final mq = MediaQuery.of(context);
            final show = depth == 0 && !keyboard;
            final inset = mq.padding.bottom;
            // Pages scroll beneath the glass; their padding clears its top.
            final clear = show
                ? inset + Space.sm + GlassNavDock.clearance
                : inset;
            return Stack(
              children: [
                MediaQuery(
                  data: mq.copyWith(
                    padding: mq.padding.copyWith(bottom: clear),
                    // Scaffolds float their buttons and snack bars off the
                    // view padding, so it clears the dock too.
                    viewPadding: show
                        ? mq.viewPadding.copyWith(bottom: clear)
                        : mq.viewPadding,
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: NotificationListener<UserScrollNotification>(
                      onNotification: _scrolled,
                      child: content,
                    ),
                  ),
                ),
                if (!keyboard) activity(clear + Space.md),
                if (show)
                  Positioned(
                    right: Space.md,
                    bottom: clear + Space.sm,
                    child: PageFabClearance(
                      child: FloatingActionButton(
                        heroTag: null,
                        tooltip: l10n.canvasStartNew,
                        onPressed: () => createDocument(context, ''),
                        child: const Icon(Icons.add),
                      ),
                    ),
                  ),
                Positioned(
                  left: Space.lg,
                  right: Space.lg,
                  bottom: inset + Space.sm,
                  child: AnimatedSlide(
                    offset: show ? Offset.zero : const Offset(0, 1.6),
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : Motion.medium2,
                    curve: show
                        ? Motion.emphasizedDecelerate
                        : Motion.emphasizedAccelerate,
                    child: IgnorePointer(
                      ignoring: !show,
                      child: GlassNavDock(
                        key: const ValueKey('shell-dock'),
                        selected: selected,
                        minimized: _dockSmall,
                        onExpand: () => setState(() => _dockSmall = false),
                        onSelected: (b) => _select(barTabs[b]),
                        items: [
                          for (final i in barTabs)
                            GlassNavItem(
                              icon: icon(i, false),
                              selectedIcon: icon(i, true),
                              label: _dests[i].label,
                            ),
                        ],
                        accessory: const _AssistantDockButton(),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      );
    }

    final docked =
        sc.index >= SizeClass.expanded.index && prefs.assistantDocked;
    final railOrder = NavLayout.railOrder(prefs);
    final railMain = railOrder.take(NavLayout.railMain(prefs)).toList();
    final railTools = [
      for (final i in railOrder.skip(railMain.length))
        if (i != Tabs.settings) i,
    ];
    // An unlabeled destination shows where the learner is with the same
    // container the labeled ones use.
    Widget railIcon(int i) => IconButton(
      key: ValueKey('shell-rail-${Tabs.names[i]}'),
      isSelected: i == _index,
      tooltip: _dests[i].label,
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? cs.secondaryContainer
              : null,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? cs.onSecondaryContainer
              : cs.onSurfaceVariant,
        ),
      ),
      icon: icon(i, i == _index),
      onPressed: () => _select(i),
    );
    return Scaffold(
      body: Row(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.sm,
              Space.xs,
              Space.lg,
            ),
            // Right-click (or hold, on touch) to rearrange the rail.
            child: GestureDetector(
              onSecondaryTap: () => showNavEditor(context, NavTarget.rail),
              onLongPress: () => showNavEditor(context, NavTarget.rail),
              child: GlassNavRail(
                key: const ValueKey('shell-rail'),
                selected: railMain.indexOf(_index),
                onSelected: (i) => _select(railMain[i]),
                brand: const _BrandMark(),
                // Tools that report progress, then the app's own controls;
                // space, not a line, separates the two groups.
                trailing: Column(
                  children: [
                    for (final i in railTools) railIcon(i),
                    if (railTools.isNotEmpty) const SizedBox(height: Space.lg),
                    const NotificationBell(),
                    if (!railMain.contains(Tabs.settings))
                      railIcon(Tabs.settings),
                    const SizedBox(height: Space.sm),
                    Tooltip(
                      message: l10n.shellProfileTooltip(
                        userDisplayName(context),
                      ),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => showProfileDialog(context),
                        child: const UserAvatar(size: 40),
                      ),
                    ),
                  ],
                ),
                items: [
                  for (final i in railMain)
                    GlassNavItem(
                      icon: icon(i, false),
                      selectedIcon: icon(i, true),
                      label: _dests[i].label,
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(
                right: docked ? 0 : Space.lg,
                top: Space.sm,
                bottom: Space.lg,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Corners.xl),
                child: ColoredBox(
                  color: cs.surfaceContainerLowest,
                  child: Stack(
                    children: [
                      Positioned.fill(child: content),
                      activity(Space.lg),
                      if (!docked)
                        const Positioned(
                          right: Space.lg,
                          bottom: Space.lg,
                          child: PageFabClearance(child: AssistantLauncher()),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.medium4,
            curve: Motion.emphasized,
            child: docked
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                      Space.sm,
                      Space.sm,
                      Space.lg,
                      Space.lg,
                    ),
                    child: SizedBox(
                      width: sc.index >= SizeClass.large.index ? 440 : 380,
                      child: const _DockedAssistant(),
                    ),
                  )
                : const SizedBox(height: double.infinity),
          ),
        ],
      ),
    );
  }

  /// Shrinks the dock while the page scrolls toward its end and brings it
  /// back on the way up (iOS 26 tab bars, M3 bottom bars on scroll).
  bool _scrolled(UserScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final small = switch (n.direction) {
      ScrollDirection.reverse => n.metrics.pixels > Space.xxl,
      ScrollDirection.forward => false,
      ScrollDirection.idle => n.metrics.pixels > Space.xxl && _dockSmall,
    };
    if (small != _dockSmall) setState(() => _dockSmall = small);
    return false;
  }
}

/// Counts the pages pushed above a tab's root.
class _DepthObserver extends NavigatorObserver {
  _DepthObserver(this.depth);
  final ValueNotifier<int> depth;
  final _pages = <Route<dynamic>>{};

  // Deferred: routes change while the navigator builds.
  void _sync() => Future.microtask(() => depth.value = _pages.length);

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previous) {
    if (route is PageRoute && previous != null) _pages.add(route);
    _sync();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previous) {
    _pages.remove(route);
    _sync();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previous) {
    _pages.remove(route);
    _sync();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    if (_pages.remove(oldRoute) && newRoute is PageRoute) _pages.add(newRoute);
    _sync();
  }
}

/// The assistant beside the phone dock, in the same glass.
class _AssistantDockButton extends StatelessWidget {
  const _AssistantDockButton();

  @override
  Widget build(BuildContext context) {
    final a = context.watch<AssistantController>();
    return Semantics(
      button: true,
      label: l10n.botMoodLabel(a.botName, kBotMoodLabels[a.mood]!),
      child: Tooltip(
        message: a.botName,
        child: GlassSurface(
          radius: Corners.full,
          child: InkWell(
            key: const ValueKey('shell-assistant'),
            customBorder: const CircleBorder(),
            onTap: () => openAssistantPanel(context),
            child: Center(
              child: BotAvatar(
                size: 40,
                shape: a.botShape,
                color: a.botColor,
                mood: a.mood,
                followPointer: false,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fade-through host for one tab: the incoming tab fades and settles in
/// while the outgoing one leaves immediately (MD3 fade-through, simplified).
class _TabSlot extends StatefulWidget {
  const _TabSlot({super.key, required this.active, required this.child});
  final bool active;
  final Widget child;
  @override
  State<_TabSlot> createState() => _TabSlotState();
}

class _TabSlotState extends State<_TabSlot>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: Motion.medium2,
    value: widget.active ? 1 : 0,
  );
  late final _fade = CurvedAnimation(
    parent: _c,
    curve: const Interval(0.3, 1, curve: Motion.emphasizedDecelerate),
  );
  late final _scale = Tween(
    begin: 0.97,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _c, curve: Motion.emphasizedDecelerate));

  @override
  void didUpdateWidget(_TabSlot old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active) {
      MediaQuery.disableAnimationsOf(context)
          ? _c.value = 1
          : _c.forward(from: 0);
    } else {
      _c.value = 0;
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !widget.active,
    child: TickerMode(
      enabled: widget.active,
      child: FadeTransition(
        opacity: _fade,
        child: ScaleTransition(scale: _scale, child: widget.child),
      ),
    ),
  );
}

/// App mark on the rail: a soft twelve-lobed cookie holding a play glyph.
class _BrandMark extends StatelessWidget {
  const _BrandMark();
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: 'Coursive',
      child: CustomPaint(
        size: const Size.square(36),
        painter: _BrandPainter(cs.primaryContainer, cs.primary),
        child: SizedBox.square(
          dimension: 36,
          child: Icon(
            Icons.play_arrow_rounded,
            size: 20,
            color: cs.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

class _BrandPainter extends CustomPainter {
  _BrandPainter(this.fill, this.ring);
  final Color fill, ring;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    canvas.drawPath(
      shapePath(shapeRadii(OrganicShape.cookie12), r),
      Paint()..color = fill,
    );
    canvas.drawCircle(r.topRight.translate(-4, 4), 3.5, Paint()..color = ring);
  }

  @override
  bool shouldRepaint(_BrandPainter o) => o.fill != fill || o.ring != ring;
}

/// The docked panel: it slides in from the launcher's edge, and an aurora
/// edge brightens and turns while the bot works.
class _DockedAssistant extends StatelessWidget {
  const _DockedAssistant();

  @override
  Widget build(BuildContext context) {
    final busy = context.select<AssistantController, bool>((a) => a.busy);
    final cs = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Motion.durationOf(context, Motion.long2),
      curve: Motion.emphasizedDecelerate,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(24 * (1 - t), 0),
          child: child,
        ),
      ),
      child: AuroraEdge(
        active: busy,
        radius: Corners.xl,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(Corners.xl),
          child: ColoredBox(
            color: cs.surfaceContainerLow,
            child: buildAssistantView(context, AssistantPlacement.docked),
          ),
        ),
      ),
    );
  }
}

class _ExpiredBanner extends StatelessWidget {
  const _ExpiredBanner({required this.source});
  final Source source;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.errorContainer,
      child: InkWell(
        onTap: () => signInSource(context, source),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.lg,
            vertical: Space.md,
          ),
          child: Row(
            children: [
              Icon(Icons.lock_clock_outlined, color: cs.onErrorContainer),
              const SizedBox(width: Space.md),
              Expanded(
                child: Text(
                  l10n.sourceExpiredBanner(source.title),
                  style: TextStyle(color: cs.onErrorContainer),
                ),
              ),
              Text(
                l10n.loginSignInAgain,
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: cs.onErrorContainer),
              ),
              Icon(Icons.chevron_right_rounded, color: cs.onErrorContainer),
            ],
          ),
        ),
      ),
    );
  }
}
