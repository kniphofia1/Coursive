import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/models.dart' hide Source;
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_canvas_surface.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FixtureApi extends Api {
  FixtureApi(this.doc) : super('http://127.0.0.1:9', 'fixture');
  // Widget tests run under a virtual clock. The real worker and HTTP body
  // are tested separately with a loopback daemon in real time.
  @override
  Future<String> encodeCanvasText(Map<String, dynamic> document) async =>
      jsonEncode(document);

  Map<String, dynamic> doc;
  final responses = <String, dynamic>{};

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      responses.containsKey(path) ? responses[path] : super.get(path, query);

  final syncEvents = StreamController<Map<String, dynamic>>.broadcast();
  Completer<Map<String, dynamic>>? nextRead;
  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) => syncEvents.stream;
  Uint8List? uploadedSnapshot;
  @override
  Future<dynamic> uploadStudyAttachment(
    String lecture,
    Uint8List bytes,
    Map selection,
  ) async {
    uploadedSnapshot = bytes;
    return {
      'id': 'snapshot',
      'sha256': 'fixture',
      'resource': 'saved.png',
      'mime_type': 'image/png',
      'width': 100,
      'height': 100,
      'selection': selection,
    };
  }

  @override
  Future<List<String>> canvasSessions(String id) async =>
      conversations.keys.toList();

  Map? selection;
  Map? request;
  final conversations = <String, Map>{};
  @override
  Future<dynamic> studyConversation(String lecture, String id) async =>
      conversations[id] ??
      {
        'version': 1,
        'revision': 0,
        'id': id,
        'draft': '',
        'query': {'objects': [], 'selection': {}, 'include_video': false},
        'turns': [],
      };
  @override
  Future<dynamic> saveStudyConversation(
    String lecture,
    String id,
    Map data,
  ) async {
    conversations[id] = jsonDecode(
      jsonEncode({...data, 'revision': (data['revision'] as int) + 1}),
    ) as Map;
    return conversations[id];
  }

  @override
  Future<dynamic> studyCanvas(String id) async {
    final read = nextRead;
    nextRead = null;
    return read == null ? doc : read.future;
  }

  @override
  Future<dynamic> saveStudyCanvas(
    String id,
    Map<String, dynamic> document,
  ) async {
    if (document['revision'] != doc['revision'] ||
        (document['base_hash'] ?? '') != (doc['base_hash'] ?? '')) {
      throw ApiError(409, 'stale canvas');
    }
    final revision = (doc['revision'] as int) + 1;
    doc = {...document, 'revision': revision, 'base_hash': 'saved-$revision'};
    return doc;
  }

  @override
  Future<dynamic> studyContext(String id, Map<String, dynamic> query) async {
    selection = query;
    final selected = query['selection'] as Map? ?? {};
    if ((selected['stroke_ids'] as List? ?? []).isNotEmpty) {
      return {
        'sources': [
          {
            'id': 'selected-ink',
            'kind': 'ink',
            'label': '所选笔迹',
            'availability': 'vision_required',
            'text': '',
            'anchor': {...selected, 'fingerprint': 'fixture-ink'},
          },
        ],
      };
    }
    return {
      'sources': [
        {
          'id': 'object-text',
          'label': '所选原文',
          'text': '真实选择',
          'availability': 'text',
          'anchor': {'objectId': 'text'},
        },
      ],
    };
  }

  @override
  Future<dynamic> startCanvasRun(Map<String, dynamic> value) async {
    request = value;
    return {'id': 'run'};
  }

  @override
  Future<dynamic> canvasRun(String id) async => {
    'state': 'error',
    'error': '尚未配置模型，请到设置添加',
    'trace': [],
  };
}

class DelayedCanvasSaveApi extends FixtureApi {
  DelayedCanvasSaveApi(super.doc);
  Completer<void>? nextWrite;
  Completer<void>? nextReply;
  bool offline = false;
  bool loseAcknowledgement = false;
  int saveAttempts = 0;

  @override
  Future<dynamic> studyCanvas(String id) async {
    if (offline) throw const SocketException('fixture offline');
    return super.studyCanvas(id);
  }

  @override
  Future<dynamic> saveStudyCanvas(
    String id,
    Map<String, dynamic> document,
  ) async {
    saveAttempts++;
    final write = nextWrite;
    final reply = nextReply;
    nextWrite = null;
    nextReply = null;
    if (write != null) await write.future;
    if (offline) throw const SocketException('fixture offline');
    final saved = await super.saveStudyCanvas(id, document);
    if (reply != null) await reply.future;
    if (loseAcknowledgement) {
      loseAcknowledgement = false;
      throw const SocketException('fixture lost acknowledgement');
    }
    return saved;
  }
}

class FixturePlayer implements LecturePlayer {
  @override
  final lectureId = 'fixture';
  @override
  final course = Course({'id': 'test-course'});
  @override
  List<Note> notes = [];
  @override
  Lecture? get lecture => null;
  @override
  String get canvasId=>'lec:fixture';
  @override
  List<CoursewareFile> get courseware => [];
  @override
  LectureMedia? get media => null;
  @override
  bool get mediaLoading => false;
  @override
  Object? get mediaError => null;
  @override
  Source? source;
  int? requestedPlayback;
  int? seekedMs;
  @override
  bool get playing => false;
  @override
  void seekTo(int ms) {
    seekedMs = ms;
    position.value = Duration(milliseconds: ms);
  }

  @override
  Future<void> openCitedTime(int ms) async => seekTo(ms);

  @override
  Future<void> showFrameAt(int ms, {int? ticket}) async {
    seekTo(ms);
    await pause();
  }

  bool pausedAfterCitation = false;
  @override
  Future<void> playFrom(int ms, {int? ticket}) async {
    requestedPlayback = ms;
  }

  @override
  Future<void> pause() async {
    pausedAfterCitation = true;
  }

  @override
  List<Segment> get segments => [];
  @override
  List<Chapter> get chapters => [];
  @override
  final position = ValueNotifier(const Duration(seconds: 530));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<GlobalKey<StudyCanvasState>> open(
  WidgetTester t,
  FixtureApi api, {
  GlobalKey? capture,
  Brightness brightness = Brightness.light,
  bool resetPreferences = true,
  String? notebookId,
  bool seedLessonMaterials = false,
  bool fullscreen = false,
  LecturePlayer? player,
  Widget? video,
  Future<List<String>> Function()? clipboard,
  Future<Uint8List?> Function()? clipboardImage,
  Widget Function(Widget app)? wrap,
  VoidCallback? onClassic,
  VoidCallback? onNewCanvas,
  bool notebook = false,
}) async {
  if (resetPreferences) SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load();
  t.view.physicalSize = const Size(1600, 1100);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final key = GlobalKey<StudyCanvasState>();
  final app = RepaintBoundary(
    key: capture,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(buildScheme(prefs, brightness), prefs),
      home: Scaffold(
        body: StudyCanvasSurface(
          prefs: prefs,
          child: notebook || notebookId != null ? StudyCanvas.notebook(
            key: key,
            api: api,
            id: notebookId ?? 'fixture',
            name: notebookId ?? 'Notebook',
            onNewCanvas: onNewCanvas,
            onBack: () {},
          ) : StudyCanvas(
            key: key,
            api: api,
            seedLessonMaterials: seedLessonMaterials,
            fullscreen: fullscreen,
            ctl: player ?? FixturePlayer(),
            video: video ?? const Text('视频占位'),
            readClipboardFiles: clipboard ?? () async => [],
            readClipboardImage: clipboardImage ?? () async => null,
            panel: const SizedBox(width: 240),
            onClassic: onClassic ?? () {},
            onNewCanvas: onNewCanvas,
            onAsk: (_) {},
            onBack: () {},
          ),
        ),
      ),
    ),
  );
  await t.pumpWidget(wrap == null ? app : wrap(app));
  await t.pumpAndSettle();
  return key;
}

Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpAndSettle();
}

Future<void> startShelfConversation(WidgetTester t) async {
  final shelf = find.byKey(const ValueKey('study-open-shelf'));
  await t.tap(shelf);
  await t.pumpAndSettle();
  await t.tap(find.byKey(const ValueKey('study-shelf-threads')));
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('放到画布').first);
  await t.pumpAndSettle();
  await t.tap(shelf);
  await t.pumpAndSettle();
}
