import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'core/desktop_window.dart';

import 'app.dart';
import 'core/activity_tracker.dart';
import 'core/app_state.dart';
import 'core/home_snapshot.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'core/deep_links.dart';
import 'core/background_work.dart';
import 'core/daemon_service.dart';
import 'core/plugins.dart';
import 'core/plugin_navigation.dart';
import 'core/ui_slots.dart';
import 'features/plugins/plugin_contributions.dart';
import 'features/plugins/plugin_web_page.dart';
import 'core/profile.dart';
import 'features/assistant/assistant_controller.dart';
import 'features/assistant/task_inbox.dart';
import 'features/schedule/schedule_store.dart';
import 'features/settings/app_update.dart';
import 'features/settings/settings_focus.dart';
import 'theme/prefs.dart';

Future<void> main(List<String> arguments) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final daemon = DaemonService();
  unawaited(daemon.start());
  final (prefs, profile, store, _) = await (
    UiPrefs.load(), UserProfile.load(), SharedPreferences.getInstance(),
    DesktopWindow.initialize(),
  ).wait;
  final app = AppState(daemon, home: HomeSnapshot(store));
  profile.bind(app);
  unawaited(app.init());
  ActivityTracker.bind(app);
  if (Platform.isAndroid) BackgroundWork(app);
  final screen = ScreenContext();
  final players = PlayerHub();
  final plugins = PluginStore(app);
  final pluginPages = PluginNavigationRegistry();
  final pluginSlots = UiSlotRegistry();
  PluginContributionBinder(store: plugins, pages: pluginPages, slots: pluginSlots);

  runApp(MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: prefs),
      ChangeNotifierProvider.value(value: profile),
      ChangeNotifierProvider.value(value: daemon),
      ChangeNotifierProvider.value(value: app),
      ChangeNotifierProvider.value(value: screen),
      ChangeNotifierProvider.value(value: players),
      ChangeNotifierProvider(create: (_) => AssistantController(app, screen, players)),
      ChangeNotifierProvider(create: (_) => ScheduleStore(app)),
      ChangeNotifierProvider(create: (_) => TaskInbox(app)),
      ChangeNotifierProvider.value(value: plugins),
      ChangeNotifierProvider.value(value: pluginPages),
      ChangeNotifierProvider.value(value: pluginSlots),
      Provider<PluginPageBuilderRegistry>(create: (_) {
        final builders = PluginPageBuilderRegistry();
        builders.register('declarative', declarativePageBuilder);
        builders.register('web-ui', pluginWebPageBuilder);
        return builders;
      }),
      ChangeNotifierProvider(create: (_) => ScheduleFocus()),
      ChangeNotifierProvider(create: (_) => SettingsFocus()),
      ChangeNotifierProvider(
        create: (_) => AppUpdater(
          version: () => '${app.health['version'] ?? ''}',
          mirrors: () async => await app.api.call('GET', '/api/sources/market/mirrors') as Map?,
        )..load(),
      ),
    ],
    child: const CoursiveApp(),
  ));
  unawaited(DeepLinks.start(arguments));
}
