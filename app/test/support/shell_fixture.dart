// Shell, home and materials pages over a protocol fixture.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/home_snapshot.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/core/profile.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/assistant/assistant_presentation.dart';
import 'package:coursive/features/assistant/task_inbox.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:coursive/features/settings/settings_focus.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';

import 'study_canvas.dart';

const fixtureNotebook = '0123456789abcdef0123456789abcdef';

class ShellFixtureApi extends FixtureApi {
  ShellFixtureApi() : super(StudyDocument().json());
  final created = <String?>[];
  final placements = <Map>[];
  final removed = <String>[];
  final patched = <String, Map>{};
  final uploads = <String>[];
  List<Map> canvases = [];
  List<Map> searchHits = [];
  final bundles = <int>[];
  final playbackWrites = <int>[];
  @override
  Future<dynamic> importCanvasBundle(Stream<List<int>> data, int length) async {
    await for (final chunk in data) {
      bundles.addAll(chunk);
    }
    return {'id': fixtureNotebook, 'kind': 'notebook', 'title': 'Pack'};
  }

  @override
  Future<dynamic> unifiedSearch(
    String q, {
    String? canvasId,
    String? packId,
    int limit = 40,
  }) async => searchHits;

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if(path==canvasPath(fixtureNotebook))return {'id':fixtureNotebook,'kind':'notebook','title':'Exam map'};
    if (path == '/api/canvases/$fixtureNotebook/document') {
      return studyCanvas(fixtureNotebook);
    }
    return super.get(path, query);
  }

  int reindexes = 0;
  @override
  Future<dynamic> saveStudyCanvas(String id, Map<String,dynamic> document) async {
    if(failSaves)throw StateError('offline');
    return super.saveStudyCanvas(id, document);
  }
  bool failSaves = false;
  bool rejectBranch = false;
  @override
  Future<dynamic> put(String path, Object body) async {
    if (path == '/api/canvases/$fixtureNotebook/document') {
      if (failSaves) throw StateError('offline');
      return saveStudyCanvas(fixtureNotebook, body as Map<String, dynamic>);
    }
    if (path.endsWith('/playback') && path.startsWith('/api/lectures/')) {
      playbackWrites.add((body as Map)['position_ms'] as int);
      return responses[path] ?? {'ok': true};
    }
    return super.put(path, body);
  }

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (rejectBranch && path.endsWith('/branch')) {
      throw Exception('private diagnostic');
    }
    if (path.endsWith('/course-items')) {
      placements.add({'canvas': path, ...body as Map});
      return {
        'card_ids': ['placed'],
      };
    }
    if (path == '/api/library/reindex') {
      reindexes++;
      return {'indexed': 3};
    }
    if (path.startsWith('/api/recent/canvases/')) return {'ok': true};
    return super.post(path, body, timeout);
  }

  @override
  Future<dynamic> upload(
    String path,
    Map<String, String> query,
    Stream<List<int>> data,
    int length,
  ) async {
    await data.drain<void>();
    uploads.add('$path ${query['name']}');
    return {
      'objects': [
        StudyCard(
          id: 'file',
          type: 'text',
          title: query['name']!,
          layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 200, 200),
        ).json(),
      ],
    };
  }

  @override
  Future<dynamic> listCanvases({
    int? offset,
    String? packId,
    String? query,
    int? limit,
  }) async => canvases;

  @override
  Future<dynamic> createCanvas({String? title, List<String>? packIds}) async {
    created.add(title);
    return {'id': fixtureNotebook, 'title': title ?? l10n.canvasUntitled};
  }

  @override
  Future<dynamic> patchCanvas(String id, Map<String, dynamic> changes) async {
    patched[id] = changes;
    return {...canvases.firstWhere((c) => c['id'] == id), ...changes};
  }

  @override
  Future<dynamic> deleteCanvas(String id, {bool onlyEmpty = false}) async {
    expect(onlyEmpty, isTrue);
    removed.add(id);
    return {'ok': true};
  }

  @override
  Future<dynamic> libraryCatalog({String? courseId}) async => [];
}

class _FixtureApp extends AppState {
  _FixtureApp(this.api, HomeSnapshot? home) : super(DaemonService(), home: home);
  @override
  bool get connected => home != null && daemon.state == DaemonState.ready;
  void connect() {
    daemon.state = DaemonState.ready;
    notifyListeners();
  }
  @override
  final ShellFixtureApi api;
  @override
  Stream<Map<String, dynamic>> get events => api.syncEvents.stream;
}

void connectFixture(BuildContext context) =>
    (context.read<AppState>() as _FixtureApp).connect();

class _Agent extends AssistantController {
  _Agent(AppState app) : super(app, ScreenContext(), PlayerHub());
  @override
  bool get ready => true;
  @override
  Future<void> send(String text) async {}
}

Future<(ShellFixtureApi, AssistantController)> pump(
  WidgetTester t,
  Widget body, {
  GlobalKey? capture,
  List<Map> canvases = const [],
  List<Map> searchHits = const [],
  HomeSnapshot? home,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load(),
      api = ShellFixtureApi()
        ..canvases = canvases
        ..searchHits = searchHits;
  final app = _FixtureApp(api, home);
  if (home == null) {
    app.courses = [
    Course({'id': 'new','spaceId':'course:new', 'title': 'Current Pack', 'term': '2026'}),
    Course({'id': 'old', 'title': 'History Pack', 'term': '2025'}),
  ];
  }
  final agent = _Agent(app);
  final profile = await UserProfile.load()
    ..showQuote = false;
  addTearDown(agent.dispose);
  t.view.physicalSize = const Size(1200, 900);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<UserProfile>.value(value: profile),
        ChangeNotifierProvider(create: (_) => ScreenContext()),
        ChangeNotifierProvider(create: (_) => PlayerHub()),
        ChangeNotifierProvider(create: (_) => PluginStore(app)),
        ChangeNotifierProvider(create: (_) => ScheduleStore(app)),
        ChangeNotifierProvider(create: (_) => ScheduleFocus()),
        ChangeNotifierProvider(create: (_) => SettingsFocus()),
        ChangeNotifierProvider(create: (_) => TaskInbox(app)),
        ChangeNotifierProvider<DaemonService>.value(value: app.daemon),
        ChangeNotifierProvider<AppState>.value(value: app),
        ChangeNotifierProvider<AssistantController>.value(value: agent),
        ChangeNotifierProvider<UiPrefs>.value(value: prefs),
        Provider<AssistantViewBuilder>.value(
          value: (_) => const SizedBox(key: ValueKey('assistant-view')),
        ),
      ],
      child: MaterialApp(
        builder: capture == null
            ? null
            : (_, child) => RepaintBoundary(key: capture, child: child),
        home: Scaffold(body: body),
      ),
    ),
  );
  await t.pump();
  return (api, agent);
}
