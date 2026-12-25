import 'dart:typed_data';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/shell_navigation.dart';
import 'package:coursive/features/courses/course_card.dart';
import 'package:coursive/features/courses/course_page.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/materials/materials_page.dart';
import 'package:coursive/features/courses/course_collection.dart';
import 'package:coursive/features/materials/unified_search.dart';
import 'package:coursive/features/library/canvas_folder_browser.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/shell_fixture.dart';
import 'support/toasts.dart';

class _Api extends ShellFixtureApi {
  int? failure;
  int requests = 0;
  String? owner;
  bool hasCourse = true,
      hasFile = false,
      hasCanvas = false,
      moved = false,
      reject = false;
  Map? change;
  int? tab;
  _Api() {
    responses['/api/courses/os/lectures'] = {
      'course': {'id': 'os', 'title': 'Operating systems'},
      'lectures': [],
    };
    responses['/api/notes'] = [];
    canvases = [
      {
        'id': 'nb:paper',
        'title': 'Scratchpad',
        'kind': 'notebook',
        'pack_ids': [],
      },
    ];
  }
  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path != '/api/spaces/course%3Aos') {
      return super.post(path, body, timeout);
    }
    if (reject) throw ApiError(409, '/private/library/internal');
    change = body as Map;
    if (change!['action'] == 'moveMaterial') {
      hasFile = false;
    } else {
      moved = true;
    }
    return [(await get('/api/spaces') as List).last];
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path != '/api/spaces') return super.get(path, query);
    requests++;
    if (failure != null) throw ApiError(failure!, 'internal error');
    return [
      {
        'spaceId': 'space:personal','personal':true,
        'title': '',
        'state': 'active',
        'materialRoots': ['space:personal'],
        'canvases': [if (hasCanvas && !moved) 'nb:paper'],
      },
      if (hasCourse)
        {
          'canvases': [if (moved) 'nb:paper'],
          'spaceId': 'course:os',
          'title': 'Operating systems',
          'state': 'active',
          'courseId': 'os',
          'materialRoots': ['course:os'],
        },
    ];
  }

  @override
  Future<Map> listCanvasFolder(
    String id, [
    String path = '',
    String query = '',
  ]) async => {
    'library_dir': 'personal/materials',
    'items': [
      if (hasFile) {'path': 'paper.pdf', 'directory': false},
    ],
  };
  @override
  Future<dynamic> uploadCanvasFile(
    String id,
    String path,
    Stream<List<int>> data,
    int length,
  ) async {
    owner = id;
    await data.drain<void>();
    return {};
  }
}

class _Library extends AppState {
  _Library() : super(DaemonService()) {
    courses = [
      Course({'id': 'os','spaceId':'course:os', 'title': 'Operating systems', 'teacher': 'Lin'}),
    ];
  }
  @override
  final _Api api = _Api();
  @override
  bool connected = false;
  void connect([bool online = true]) {
    connected = online;
    notifyListeners();
  }
}

Future<_Library> _landing(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load()
    ..compactDensity = true;
  final app = _Library();
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider(create: (_) => PluginStore(app)),
        ChangeNotifierProvider.value(value: prefs),
      ],
      child: MaterialApp(
        theme: ThemeData(
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        home: ShellScope(
          goTo: (tab) => app.api.tab = tab,
          child: Scaffold(
            body: MaterialsPage(
              pickFiles: () async => [
                XFile.fromData(Uint8List(1), path: 'lecture.pdf'),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await t.pump();
  return app;
}

void main() {
  testWidgets(
    'reconnect distinguishes absent endpoint from damaged ownership and retries',
    (t) async {
      final app = await _landing(t);
      expect(app.api.requests, 0);
      app.api.failure = 422;
      app.connect();
      await t.pumpAndSettle();
      expect(find.text(l10n.spaceDamaged), findsOneWidget);
      expect(find.textContaining('ownership.json'), findsNothing);
      expect(find.textContaining('internal error'), findsNothing);
      app.api.failure = 500;
      await t.tap(find.text(l10n.commonRetry));
      await t.pumpAndSettle();
      expect(find.text(l10n.spaceUnavailable), findsOneWidget);
      app.api.failure = 404;
      await t.tap(find.text(l10n.commonRetry));
      await t.pumpAndSettle();
      expect(find.text(l10n.spaceUnavailable), findsNothing);
      expect(
        t.widget<CourseCollection>(find.byType(CourseCollection)).visibleIds,
        isNull,
      );
      await t.enterText(find.byType(SearchBar), 'Lin');
      await t.pump(const Duration(milliseconds: 250));
      await t.pumpAndSettle();
      expect(find.text('Operating systems'), findsWidgets);
      expect(t.widget<CourseRow>(find.byType(CourseRow)).course.teacher, 'Lin');
      expect(app.api.requests, 3);
    },
  );
  void noFilters() {
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.text(l10n.commonAll), findsNothing);
    expect(find.text(l10n.spacePersonal), findsNothing);
    expect(find.byTooltip(l10n.commonCourses), findsNothing);
  }

  void target(WidgetTester t, Finder f) {
    final size = t.getSize(f);
    expect(size.width, greaterThanOrEqualTo(48), reason: f.toString());
    expect(size.height, greaterThanOrEqualTo(48), reason: f.toString());
  }

  final more = find.byKey(const ValueKey('materials-index'));
  final add = find.widgetWithText(FilledButton, l10n.spaceImport);
  final create = find.widgetWithText(OutlinedButton, l10n.localCourseCreate);

  testWidgets(
    'course-only shelf, direct destinations and no persistent space filter',
    (t) async {
      final app = await _landing(t);
      app.connect();
      await t.pumpAndSettle();
      noFilters();
      expect(find.text(l10n.shelfUnfiled), findsNothing);
      expect(find.text(l10n.coursesCount(1)), findsOneWidget);
      expect(find.byType(CourseCard), findsOneWidget);
      expect(find.text(l10n.catalogSearchHint), findsOneWidget);
      expect(
        t.getRect(find.byType(SearchBar)).right,
        lessThanOrEqualTo(800 - 104),
      );
      expect(find.byTooltip(l10n.spaceStorageIndex), findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      for (final personal in [true, false, true]) {
        await clearToast(t);
        await t.tap(add);
        await t.pumpAndSettle();
        await t.tap(
          find
              .text(personal ? l10n.shelfUnfiledDefault : 'Operating systems')
              .last,
        );
        await t.pumpAndSettle();
        expect(app.api.owner, personal ? 'space:personal' : 'course:os');
      }
    },
  );
  testWidgets(
    'files and independent notebooks move to a course without changing its original links',
    (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      t.view.physicalSize = const Size(1280, 1100);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = await _landing(t);
      app.api
        ..hasFile = true
        ..hasCanvas = true;
      app.connect();
      await t.pumpAndSettle();
      noFilters();
      expect(find.text(l10n.shelfUnfiled), findsOneWidget);
      expect(find.textContaining(l10n.shelfUnfiledCount(2)), findsOneWidget);
      final left = t.getRect(find.byType(SearchBar)).left;
      expect(t.getRect(find.text(l10n.panelMaterials)).left, left);
      expect(t.getRect(find.text(l10n.shelfUnfiled)).left, left);
      expect(t.getRect(more).right, 1280 - left);
      final folderAction = find.widgetWithText(
        FilledButton,
        l10n.shelfOpenFolder,
      );
      expect(t.getRect(folderAction).right, 1280 - left);
      expect(
        t.getTopLeft(find.byType(CourseCard)).dy,
        lessThan(t.getTopLeft(find.text(l10n.shelfUnfiled)).dy),
      );
      await t.tap(find.text(l10n.shelfOpenFolder));
      await t.pumpAndSettle();
      expect(
        t.widget<CanvasFolderBrowser>(find.byType(CanvasFolderBrowser)).canvas,
        'space:personal',
      );
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      Future<void> move() async {
        await clearToast(t);
        await t.tap(find.text(l10n.shelfMove).first);
        await t.pumpAndSettle();
        expect(find.text(l10n.shelfUnfiledDefault), findsNothing);
        await t.tap(find.text('Operating systems').last);
        await t.pumpAndSettle();
      }

      app.api.reject = true;
      await move();
      expect(find.text(l10n.shelfMoveConflict), findsOneWidget);
      expect(find.textContaining('/private/'), findsNothing);
      expect(find.text('paper.pdf'), findsOneWidget);
      app.api.reject = false;
      await move();
      expect(app.api.change, {
        'action': 'moveMaterial',
        'path': 'paper.pdf',
        'confirm': false,
      });
      expect(find.text('paper.pdf'), findsNothing);
      expect(find.text('Scratchpad'), findsOneWidget);
      await move();
      expect(app.api.change, {
        'action': 'moveCanvas',
        'canvasId': 'nb:paper',
        'confirm': false,
      });
      expect(find.text(l10n.shelfUnfiled), findsNothing);
      await t.tap(find.byType(CourseCard));
      await t.pumpAndSettle();
      expect(t.widget<CoursePage>(find.byType(CoursePage)).courseId, 'os');
      expect(find.text('Scratchpad'), findsOneWidget);
      expect(find.text(l10n.courseMaterialsFolder), findsOneWidget);
    },
  );
  testWidgets('compact shelf wraps and keeps actions tappable at 360dp', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 1050);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final app = await _landing(t);
    app.api.hasFile = true;
    app.connect();
    await t.pumpAndSettle();
    noFilters();
    for (final f in [
      find.byType(SearchBar),
      add,
      create,
      more,
      find.widgetWithText(FilledButton, l10n.shelfOpenFolder),
      find.widgetWithText(TextButton, l10n.shelfMove),
    ]) {
      target(t, f);
    }
    expect(t.takeException(), isNull);
    app.connect(false);
    await t.pump();
    expect(find.text(l10n.spaceUnavailable), findsOneWidget);
    app.api.hasFile = false;
    app.connect();
    await t.pumpAndSettle();
    expect(app.api.requests, 2);
    expect(find.text(l10n.shelfUnfiled), findsNothing);
  });
  testWidgets(
    'zero setup keeps storage and automations reachable and imports without a course',
    (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final app = await _landing(t);
      app.courses = [];
      app.api.hasCourse = false;
      app.connect();
      await t.pumpAndSettle();
      noFilters();
      expect(find.text(l10n.coursesEmptyBody), findsOneWidget);
      expect(find.text(l10n.spaceImport), findsOneWidget);
      expect(find.text(l10n.localCourseCreate), findsOneWidget);
      expect(more, findsOneWidget);
      target(t, add);
      target(t, create);
      target(t, more);
      await t.tap(add);
      await t.pumpAndSettle();
      expect(app.api.owner, 'space:personal');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('search presents the actual filename', (t) async {
    final api = _Api()
      ..searchHits = [
        {'kind': 'courseware', 'path': 'course/lesson.pdf', 'title': 'Reading'},
      ];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UnifiedResults(api: api, query: 'lesson'),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(find.text('lesson.pdf'), findsOneWidget);
  });
}
