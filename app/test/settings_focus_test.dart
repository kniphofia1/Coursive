import 'support/compact_view.dart';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/profile.dart';
import 'package:coursive/features/assistant/bot_ops.dart';
import 'package:coursive/features/settings/settings_common.dart';
import 'package:coursive/features/settings/settings_focus.dart';
import 'package:coursive/features/settings/settings_page.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SettingsApi extends Api {
  _SettingsApi() : super('http://localhost', 'test');

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      <String, dynamic>{};
}

class _SettingsApp extends AppState {
  _SettingsApp() : super(DaemonService());

  @override
  final Api api = _SettingsApi();
}

void main() {
  testWidgets('transfer settings with large text in dark mode', (tester) async {
    compactView(tester);
    SharedPreferences.setMockInitialValues({});
    final profile = await UserProfile.load();
    final prefs = await UiPrefs.load();
    final focus = SettingsFocus()..value = 'transfer';
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: focus),
          ChangeNotifierProvider<AppState>(create: (_) => _SettingsApp()),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider.value(value: profile),
          ChangeNotifierProvider.value(value: prefs),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const Scaffold(body: SettingsPage()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final transfer = find.byKey(const PageStorageKey('settings-transfer'));
    expect(transfer, findsOneWidget);
    await rotateWithKeyboard(tester);
    expect(transfer, findsOneWidget);
  });

  testWidgets('the diagnostics transfer link opens before and after mounting', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final profile = await UserProfile.load();
    final prefs = await UiPrefs.load();
    final focus = SettingsFocus()..value = 'transfer';
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: focus),
          ChangeNotifierProvider<AppState>(create: (_) => _SettingsApp()),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider.value(value: profile),
          ChangeNotifierProvider.value(value: prefs),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.pumpAndSettle();
    final transfer = find.byKey(const PageStorageKey('settings-transfer'));
    expect(transfer, findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(transfer, findsNothing);
    focus.value = 'transfer';
    await tester.pumpAndSettle();
    expect(transfer, findsOneWidget);
    expect(focus.value, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    focus.value = 'unknown-section';
    await tester.pumpAndSettle();
    expect(transfer, findsNothing);
    focus.value = 'transcript';
    await tester.pumpAndSettle();
    expect(transfer, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('playback settings choose what opening a lecture shows', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final profile = await UserProfile.load();
    final prefs = await UiPrefs.load();
    final focus = SettingsFocus()..value = 'appearance';
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: focus),
          ChangeNotifierProvider<AppState>(create: (_) => _SettingsApp()),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider.value(value: profile),
          ChangeNotifierProvider.value(value: prefs),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.pumpAndSettle();
    expect(prefs.lectureCanvas, isTrue);
    final player = find.text('视频页');
    await tester.ensureVisible(player);
    await tester.pumpAndSettle();
    await tester.tap(player);
    await tester.pumpAndSettle();
    expect(prefs.lectureCanvas, isFalse);
    expect((await UiPrefs.load()).lectureCanvas, isFalse);
  });

  testWidgets(
    'assistant section requests belong to the invoking provider scope',
    (tester) async {
      final first = SettingsFocus();
      final second = SettingsFocus();
      const target = Key('assistant context');
      await tester.pumpWidget(
        Row(
          textDirection: TextDirection.ltr,
          children: [
            ChangeNotifierProvider.value(value: first, child: const SizedBox()),
            ChangeNotifierProvider.value(
              value: second,
              child: const SizedBox(key: target),
            ),
          ],
        ),
      );
      await BotOps.run(tester.element(find.byKey(target)), {
        'op': 'open',
        'target': 'settings',
        'section': 'models',
      });
      expect(second.value, 'models');
      expect(first.value, isNull);
    },
  );

  testWidgets('a wide pane centers its column beside an outline of groups', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final profile = await UserProfile.load();
    final prefs = await UiPrefs.load();
    final focus = SettingsFocus()..value = 'about';
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: focus),
          ChangeNotifierProvider<AppState>(create: (_) => _SettingsApp()),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider.value(value: profile),
          ChangeNotifierProvider.value(value: prefs),
        ],
        child: const MaterialApp(home: Scaffold(body: SettingsPage())),
      ),
    );
    await tester.pumpAndSettle();
    final pane = tester.getRect(
      find.byKey(const PageStorageKey('settings-about')),
    );
    final groups = find.byType(SettingsGroup);
    final first = tester.getRect(groups.first);
    // 760 for the column, 48 + 200 for the outline, the rest shared evenly.
    final side = (pane.width - 248 - 760) / 2;
    expect(first.width, 760);
    expect(first.left, closeTo(pane.left + side, 0.5));
    expect(find.text('本页内容'), findsOneWidget);
    final outline = tester.getRect(find.text('本页内容'));
    expect(outline.left, greaterThan(first.right));
    expect(outline.right, lessThanOrEqualTo(pane.right - side));

    final last = tester.widget<SettingsGroup>(groups.last).title;
    expect(find.text(last), findsNWidgets(2), reason: 'a group and its entry');
    await tester.tap(find.text(last).last);
    await tester.pumpAndSettle();
    final shown = tester.getRect(groups.last);
    expect(shown.top, inInclusiveRange(pane.top, pane.bottom - 1));
    expect(tester.takeException(), isNull);
  });
}
