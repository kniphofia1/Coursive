import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/features/materials/import_materials.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/courses/course_page.dart';
import 'package:coursive/features/courses/course_collection.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/tokens.dart';
import 'package:coursive/features/courses/local_course_dialog.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LocalApi extends Api {
  LocalApi() : super('http://localhost', 'test');
  @override
  Future<dynamic> get(String path,[Map<String,String>? query]) async {
    if(path=='/api/spaces') {
      return [
      {'spaceId':'space:personal','personal':true,'title':'Personal','state':'active'},
      {'spaceId':'course:local-test','courseId':'local-test','title':'Local','state':'active'}
    ];
    }
    return super.get(path,query);
  }
  final materials = <String>[];
  @override
  Future<dynamic> uploadCanvasFile(
    String id,
    String path,
    Stream<List<int>> bytes,
    int length,
  ) async {
    await bytes.drain<void>();
    materials.add('$id/$path');
    return {};
  }

  String? instructor;
  int creates = 0;
  bool failSecond = true;
  final uploaded = <String>[];
  @override
  Future<dynamic> createLocalCourse(String title, {String teacher = ''}) async {
    instructor = teacher;
    creates++;
    return {'id': 'local-test'};
  }

  @override
  Future<dynamic> importLocalVideo(
    String course,
    String name,
    Stream<List<int>> data,
    int length,
  ) async {
    await data.drain<void>();
    if (name == '02.mp4' && failSecond) throw ApiError(400, '无法读取视频');
    uploaded.add(name);
    return {'id': 'lesson'};
  }
}

class _CourseDetailApi extends LocalApi {
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path == '/api/courses/local-test/lectures') {
      return {
        'course': {'id': 'local-test', 'title': '新课程', 'term': 'local'},
        'lectures': [],
      };
    }
    throw StateError('Unexpected request: $path');
  }
}

/// Holds the lecture list until [gate] completes.
class _PendingDetailApi extends _CourseDetailApi {
  final gate = Completer<void>();
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    await gate.future;
    return super.get(path, query);
  }
}

/// Holds course creation until [gate] completes.
class _SlowApi extends LocalApi {
  final gate = Completer<void>();
  @override
  Future<dynamic> createLocalCourse(String title, {String teacher = ''}) async {
    await gate.future;
    return super.createLocalCourse(title, teacher: teacher);
  }
}

/// A connected app with no source plugin and no course.
class _App extends AppState {
  _App(this._api) : super(DaemonService());
  final Api _api;
  final patches = <(String, Map<String, dynamic>)>[];
  @override
  Future<void> patchCourse(String id, Map<String, dynamic> patch) async {
    patches.add((id, patch));
  }

  @override
  Api get api => _api;
  @override
  bool get connected => true;
  @override
  Future<void> loadCourses({bool sync = false, bool quiet = false}) async {}
}

XFile video(String name) => XFile.fromData(Uint8List(1), path: name);

/// Reports a size past the import limit without holding the bytes.
class _Huge extends XFile {
  _Huge(String name) : super.fromData(Uint8List(1), path: name);
  @override
  Future<int> length() async => 5 << 30;
}

Future<void> pumpDialog(
  WidgetTester tester,
  LocalApi api,
  List<XFile> files,
) async {
  tester.view.physicalSize = const Size(900, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: LocalCourseDialog(api: api, pickFiles: () async => files),
      ),
    ),
  );
}

Future<void> pumpCollection(WidgetTester tester, AppState app) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<UiPrefs>.value(value: prefs),
      ],
      child: const MaterialApp(home: Scaffold(body: CourseCollection())),
    ),
  );
}

void main() {
  testWidgets('import errors hide exception and path details', (t) async {
    await pumpCollection(t, _App(LocalApi()));
    await importMaterials(
      t.element(find.byType(CourseCollection)),
      pick: () async => throw StateError('/private/secret.pdf'),
    );
    await t.pump();
    expect(find.text(l10n.spaceImportFailed), findsOneWidget);
    expect(find.textContaining('secret.pdf'), findsNothing);
  });

  testWidgets('a new empty course can optionally record an instructor', (
    tester,
  ) async {
    final api = LocalApi();
    await pumpDialog(tester, api, []);
    await tester.enterText(find.byType(TextFormField).first, 'Math');
    await tester.enterText(
      find.widgetWithText(TextFormField, l10n.localCourseTeacher),
      '  Lin  ',
    );
    await tester.tap(find.text(l10n.localCourseSubmit));
    await tester.pumpAndSettle();
    expect(api.instructor, 'Lin');
    expect(api.uploaded, isEmpty);
  });

  testWidgets('a PDF imports without creating a course', (tester) async {
    final api = LocalApi();
    await pumpCollection(tester, _App(api));
    await importMaterials(
      tester.element(find.byType(CourseCollection)),
      pick: () async => [video('notes.pdf')],
    );
    expect(api.materials, ['space:personal/notes.pdf']);
    expect(api.creates, 0);
    await tester.pumpAndSettle();
  });

  for (final file in ['handout.pdf', 'recording.mp4']) {
    testWidgets('course imports $file as ordinary material by default', (
      tester,
    ) async {
      final api = LocalApi();
      await pumpDialog(tester, api, [video(file)]);
      await tester.enterText(find.byType(TextFormField).first, 'space');
      expect(find.textContaining('4 GiB'), findsNothing);
      await tester.tap(find.text(l10n.spaceAdd));
      await tester.pumpAndSettle();
      expect(
        find.text(l10n.spaceLessons),
        file.endsWith('.pdf') ? findsNothing : findsOneWidget,
      );
      await tester.tap(find.text(l10n.localCourseSubmitWithVideos(1)));
      await tester.pumpAndSettle();
      expect(api.materials, ['course:local-test/$file']);
      expect(api.uploaded, isEmpty);
    });
  }
  testWidgets(
    'local course creation validates name and resumes remaining uploads',
    (tester) async {
      final api = LocalApi();
      await pumpDialog(tester, api, [video('02.mp4'), video('01.mp4')]);
      expect(find.text('新建课程'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '创建课程'));
      await tester.pump();
      expect(find.text('请填写课程名称'), findsOneWidget);
      expect(api.creates, 0);
      await tester.enterText(find.byType(TextFormField).first, '操作系统期末速成');
      await tester.tap(find.text('添加资料'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按视频生成课次'));
      await tester.pumpAndSettle();
      expect(find.text('2 个文件 · 共 2 B'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '创建并导入 2 个文件'));
      await tester.pumpAndSettle();
      expect(api.creates, 1);
      expect(api.uploaded, ['01.mp4']);
      expect(find.text('无法导入“02.mp4”：无法读取视频'), findsOneWidget);
      expect(find.widgetWithText(TextButton, '稍后添加'), findsOneWidget);
      api.failSecond = false;
      await tester.tap(find.widgetWithText(FilledButton, '继续导入'));
      await tester.pumpAndSettle();
      expect(api.creates, 1);
      expect(api.uploaded, ['01.mp4', '02.mp4']);
    },
  );

  testWidgets('an oversized video blocks import until it is removed', (
    tester,
  ) async {
    final api = LocalApi()..failSecond = false;
    await pumpDialog(tester, api, [_Huge('01.mp4'), video('02.mp4')]);
    await tester.enterText(find.byType(TextFormField).first, '线性代数');
    await tester.tap(find.text('添加资料'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按视频生成课次'));
    await tester.pumpAndSettle();
    expect(find.text('超过 4 GiB，请移除后再导入'), findsOneWidget);
    final submit = find.widgetWithText(FilledButton, '创建并导入 2 个文件');
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);
    await tester.tap(find.byTooltip('移除').first);
    await tester.pump();
    expect(find.text('01.mp4'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '创建并导入 1 个文件'));
    await tester.pumpAndSettle();
    expect(api.uploaded, ['02.mp4']);
  });

  testWidgets('course list rename can be cancelled, reopened and saved', (
    tester,
  ) async {
    final app = _App(LocalApi())
      ..courses = [
        Course({'id': 'local-demo', 'title': '操作系统', 'alias': '旧名'}),
      ];
    await pumpCollection(tester, app);
    Future<void> rename() async {
      await tester.longPress(find.text('旧名'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重命名'));
      await tester.pumpAndSettle();
    }

    await rename();
    final field = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, '草稿');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(app.patches, isEmpty);
    await rename();
    expect(tester.widget<TextField>(field).controller!.text, '旧名');
    await tester.enterText(field, '  新名  ');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(app.patches.single.$1, 'local-demo');
    expect(app.patches.single.$2, {'alias': '新名'});
  });

  testWidgets('creating from an existing list opens the returned course once', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    final api = _CourseDetailApi();
    final app = _App(api)
      ..courses = [
        Course({'id': 'local-first', 'title': '原课程', 'term': 'local'}),
      ];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<UiPrefs>.value(value: prefs),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider(create: (_) => PluginStore(app)),
        ],
        child: const MaterialApp(home: Scaffold(body: CourseCollection())),
      ),
    );
    await tester.tap(find.byTooltip(l10n.coursesView));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.localCourseCreate));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '新课程');
    await tester.tap(find.widgetWithText(FilledButton, '创建课程'));
    // The course header keeps animating while the detail route is visible.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(api.creates, 1);
    expect(
      tester.widget<CoursePage>(find.byType(CoursePage)).courseId,
      'local-test',
    );
    expect(find.byType(LocalCourseDialog), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('原课程'), findsOneWidget);
  });

  testWidgets('an empty course list starts a local course', (tester) async {
    final app = _App(LocalApi());
    await pumpCollection(tester, app);
    expect(find.text('还没有学习资料'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '新建课程'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, '创建课程'), findsOneWidget);
    expect(find.text('添加资料'), findsOneWidget);
  });

  testWidgets('the create window is a bottom sheet on compact windows', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpCollection(tester, _App(LocalApi()));
    await tester.tap(find.widgetWithText(TextButton, '新建课程'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the create window closes from Esc and its barrier', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = _SlowApi();
    String? result = 'unset';
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async =>
                  result = await openLocalCourseDialog(c, api),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    Future<void> open() async {
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(LocalCourseDialog), findsOneWidget);
    }

    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(LocalCourseDialog), findsNothing);
    expect(result, isNull);

    await open();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(find.byType(LocalCourseDialog), findsNothing);

    // While the course is being created the window stays open; closing it
    // afterwards still reports the course.
    await open();
    await tester.enterText(find.byType(TextFormField).first, '线性代数');
    await tester.tap(find.widgetWithText(FilledButton, '创建课程'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.tapAt(const Offset(8, 8));
    await tester.pump();
    expect(find.byType(LocalCourseDialog), findsOneWidget);
    api.gate.complete();
    await tester.pumpAndSettle();
    expect(find.byType(LocalCourseDialog), findsNothing);
    expect(result, 'local-test');
  });

  testWidgets('the course page shows its loader only after the transition', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    final api = _PendingDetailApi();
    final app = _App(api)
      ..courses = [
        Course({'id': 'local-test', 'title': '新课程', 'term': 'local'}),
      ];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<UiPrefs>.value(value: prefs),
          ChangeNotifierProvider(create: (_) => ScreenContext()),
          ChangeNotifierProvider(create: (_) => PluginStore(app)),
        ],
        child: const MaterialApp(home: CoursePage(courseId: 'local-test')),
      ),
    );
    expect(find.text('正在读取课表'), findsNothing);
    await tester.pump(Motion.medium4);
    expect(find.text('正在读取课表'), findsOneWidget);
    api.gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('正在读取课表'), findsNothing);
  });

  test('local course has a distinct label', () {
    expect(Course({'id': 'local-test', 'term': 'local'}).termLabel, '本地课程');
    expect(Course({'id': '40309', 'term': '20261'}).isLocal, false);
  });
}
