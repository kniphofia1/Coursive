import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'core/app_state.dart';
import 'core/deep_links.dart';
import 'core/reference_navigation.dart';
import 'core/shell_navigation.dart';
import 'core/daemon_service.dart';
import 'features/assistant/assistant_panel.dart';
import 'features/assistant/assistant_presentation.dart';
import 'features/assistant/tasks_page.dart';
import 'features/player/player_page.dart';
import 'features/player/recording_page_builder.dart';
import 'features/setup/workspace_setup_page.dart';
import 'features/settings/library_upgrade.dart';
import 'reference_routes.dart';
import 'shell.dart';
import 'theme/prefs.dart';
import 'theme/theme.dart';
import 'theme/tokens.dart';
import 'theme/glass.dart';
import 'widgets/states.dart';
import 'l10n/l10n.dart';

Widget _buildAssistantView(AssistantPlacement placement) => switch (placement) {
  AssistantPlacement.docked => const AssistantPanel(AssistantPlacement.docked),
  AssistantPlacement.fullscreen => const AssistantPanel(AssistantPlacement.fullscreen),
  AssistantPlacement.embedded => const AssistantPanel(AssistantPlacement.embedded),
};

class CoursiveApp extends StatelessWidget {
  const CoursiveApp({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<UiPrefs>();
    return DynamicColorBuilder(
      builder: (light, dark) {
        final accent = light?.primary;
        final lightTheme = themeFor(prefs, Brightness.light, accent);
        final darkTheme = themeFor(
          prefs,
          Brightness.dark,
          dark?.primary ?? accent,
        );
        return MaterialApp(
          onGenerateTitle: (context) => l10n.appTitle,
          debugShowCheckedModeBanner: false,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('zh'),
          navigatorKey: rootNavigatorKey,
          theme: lightTheme,
          darkTheme: darkTheme,
          themeMode: prefs.themeMode,
          themeAnimationDuration: prefs.reduceMotion ? Duration.zero : Motion.durationOf(context, Motion.short4),
          themeAnimationCurve: Motion.standard,
          builder: (context, child) {
            l10n = AppLocalizations.of(context);
            final mq = MediaQuery.of(context);
            return MediaQuery(
              data: mq.copyWith(
                textScaler: TextScaler.linear(prefs.textScale),
                disableAnimations: prefs.reduceMotion || mq.disableAnimations,
              ),
              child: MultiProvider(
                providers: [
                  Provider<OpenReference>.value(value: routeReference),
                  Provider<AssistantViewBuilder>.value(value: _buildAssistantView),
                  Provider<RecordingPageBuilder>.value(value: PlayerPage.new),
                ],
                child: ToastHost(
                  child: TaskRunListener(
                    navigator: rootNavigatorKey,
                    child: Consumer<AppState>(builder:(context,app,route)=>Stack(fit:StackFit.expand,children:[
                      ExcludeFocus(excluding:app.frozen,child:IgnorePointer(ignoring:app.frozen,child:route!)),
                      if(app.frozen)const LibraryProgress(overlay:true),
                    ]),child:child!),
                  ),
                ),
              ),
            );
          },
          home: const RootGate(),
        );
      },
    );
  }
}

/// Workspace setup → daemon error → shell, with a fade-through between them.
/// Nothing asks to sign in: sources sign in from 课程 → 来源 once installed.
class RootGate extends StatelessWidget {
  const RootGate({super.key});

  @override
  Widget build(BuildContext context) {
    final daemon = context.watch<DaemonService>();
    final app = context.watch<AppState>();
    Widget child;
    if (daemon.state == DaemonState.setup) {
      child = const WorkspaceSetupPage(key: ValueKey('setup'));
    } else if (daemon.state == DaemonState.failed && app.home?.valid != true) {
      child = Scaffold(
        key: const ValueKey('failed'),
        body: EmptyState(
          icon: Icons.power_off_rounded,
          title: l10n.appDaemonFailed,
          body: l10n.commonConnectionFailed,
          action: FilledButton.tonal(
            onPressed: daemon.restart,
            child: Text(l10n.appRestart),
          ),
        ),
      );
    } else if(app.migrating){
      child=const LibraryProgress();
    } else {
      final libraryId=app.session.libraryId,epoch=app.session.epoch;
      final offline = !app.connected || daemon.state == DaemonState.failed;
      child = Stack(key: ValueKey(app.shellGeneration), fit: StackFit.expand, children: [
        if (app.connected || app.home?.valid == true)
          const AppShell()
        else
          const Scaffold(),
        if (offline)
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConnectionBanner(
                failed: daemon.state == DaemonState.failed,
                retry: app.retryConnection,
              ),
            ),
          ),
      ]);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if(context.mounted&&!offline&&!app.frozen&&!app.migrating&&app.session.key=='$libraryId:$epoch'){
          DeepLinks.ready();
          if(app.takeRepairNotice())showToast(context,l10n.upgradeRepairedToast((app.upgrade['repairs'] as List).length),kind:ToastKind.success,icon:Icons.auto_fix_high_rounded);
        }
      });
    }
    // The switcher stays in the tree either way: toggling motion must not
    // remount the shell and drop every tab's navigation.
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : Motion.short4,
      reverseDuration: reduce ? Duration.zero : Motion.short2,
      layoutBuilder: (current, outgoing) => Stack(
        alignment: Alignment.center,
        children: [
          for (final old in outgoing)
            ExcludeFocus(child: ExcludeSemantics(child: IgnorePointer(child: old))),
          ?current,
        ],
      ),
      switchInCurve: Motion.emphasizedDecelerate,
      switchOutCurve: Motion.emphasizedAccelerate,
      transitionBuilder: (c, a) => FadeTransition(
        opacity: a,
        child: c,
      ),
      child: child,
    );
  }
}


class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.failed, required this.retry});
  final bool failed;
  final VoidCallback retry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: GlassSurface(
          radius: Corners.lgIncreased,
          depth: GlassDepth.float,
          padding: const EdgeInsets.only(left: Space.lg, right: Space.xs),
          child: Material(
            type: MaterialType.transparency,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (failed)
                Icon(Icons.sync_problem_rounded, size: Space.lg, color: theme.colorScheme.error)
              else
                const SizedBox.square(dimension: Space.lg,child:CircularProgressIndicator(strokeWidth:Space.xxs)),
              const SizedBox(width: Space.sm),
              Flexible(child: Text(failed ? l10n.appDaemonFailed : l10n.commonConnecting,
                style: theme.textTheme.labelLarge)),
              const SizedBox(width: Space.sm),
              TextButton(onPressed:retry, child:Text(l10n.commonRetry)),
            ]),
          ),
        ),
      ),
    );
  }
}
