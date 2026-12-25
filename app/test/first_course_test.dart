import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/courses/local_course_dialog.dart';
import 'package:coursive/features/home/first_course.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:coursive/theme/prefs.dart';

import 'support/desk_capture.dart';

class _Courses extends Api {
  _Courses() : super('http://localhost', 'fixture');
  final response = Completer<List>();
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) =>
      response.future;
}

class _App extends AppState {
  _App() : super(DaemonService());
  final _api = _Courses();
  @override
  Api get api => _api;
  @override
  bool get connected => true;
}

Future<void> _pumpGuide(
  WidgetTester tester,
  double width, {
  _App? loading,
  bool restart = false,
  GlobalKey? boundary,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (!restart) SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load();
  final app = loading ?? (_App()..coursesLoaded = true);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<UiPrefs>.value(value: prefs),
      ],
      child: RepaintBoundary(
        key: boundary,
        child: const MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: FirstCourseGuide(),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (name, width) in [('wide', 1000.0), ('compact', 380.0)]) {
    testWidgets('$name: the panel offers both ways to start a course', (
      tester,
    ) async {
      await _pumpGuide(tester, width);
      final actions = find.byKey(const ValueKey('onboarding-actions'));
      expect(
        find.descendant(
          of: actions,
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
        findsNWidgets(2),
      );
      expect(find.widgetWithText(OutlinedButton, '新建画布'), findsOneWidget);
      expect(find.text('从一份资料开始'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '新建课程'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '导入资料'), findsOneWidget);
      expect(find.text('资料、画布和笔记都保存在本机'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'browse first dismisses immediately and survives course refresh and restart',
    (t) async {
      final boundary = GlobalKey();
      await loadDeskCaptureFonts(t);
      await _pumpGuide(t, 1000, boundary: boundary);
      await t.tap(find.text('先随便逛逛'));
      await t.pumpAndSettle();
      expect(find.byType(FirstCoursePanel), findsNothing);
      final app =
          t.element(find.byType(FirstCourseGuide)).read<AppState>() as _App;
      final refresh = app.loadCourses();
      app._api.response.complete([
        {'id': 'new', 'title': 'Course'},
      ]);
      await refresh;
      await t.pump();
      expect(find.byType(FirstCoursePanel), findsNothing);
      await t.pumpWidget(const SizedBox());
      await _pumpGuide(t, 1000, restart: true, boundary: boundary);
      expect(find.byType(FirstCoursePanel), findsNothing);
      final host = t.element(find.byType(FirstCourseGuide));
      host.read<UiPrefs>().update((p) => p.onboardingRequested = true);
      await t.pumpAndSettle();
      expect(find.text('从一份资料开始'), findsOneWidget);
      expect((await UiPrefs.load()).onboardingRequested, isTrue);
      await t.tap(find.text('连接外部来源'));
      await t.pumpAndSettle();
      expect(find.textContaining('发送给你选择的服务商'), findsOneWidget);
      await captureDeskWidget(t, boundary, 'COURSIVE_ONBOARD_CAPTURE');
      await t.tap(find.text('跳过，直接开始学习'));
      await t.pumpAndSettle();
      expect((await UiPrefs.load()).onboardingRequested, isFalse);
    },
  );

  testWidgets('a delayed existing course library never shows onboarding', (
    t,
  ) async {
    final app = _App();
    await _pumpGuide(t, 1000, loading: app);
    expect(find.byType(FirstCoursePanel), findsNothing);
    final loading = app.loadCourses();
    await t.pump();
    expect(find.byType(FirstCoursePanel), findsNothing);
    app._api.response.complete([
      {'id': 'existing', 'title': '课程'},
    ]);
    await loading;
    await t.pump();
    expect(app.courses.single.id, 'existing');
    expect(find.byType(FirstCoursePanel), findsNothing);
  });

  testWidgets('新建课程 opens the create window', (tester) async {
    await _pumpGuide(tester, 1000);
    await tester.tap(find.widgetWithText(TextButton, '新建课程'));
    await tester.pumpAndSettle();
    expect(find.byType(LocalCourseDialog), findsOneWidget);
  });
}
