import 'dart:async';

import 'package:coursive/widgets/toast.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/features/library/markdown_material.dart';
import 'package:coursive/features/library/markdown_focus_reader.dart';
import 'package:coursive/features/materials/materials_page.dart';

import 'support/shell_fixture.dart' as shell;
import 'support/desk_capture.dart';

import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _Api extends Api {
  _Api() : super('http://localhost', 'synthetic');
  final writes = <Map>[];
  final replies = <Completer<Map>>[];
  final reads = <Completer<Map>>[];

  @override
  Future<dynamic> put(String path, Object body) {
    expectSync(path, '/api/notes');
    writes.add(body as Map);
    final reply = Completer<Map>();
    replies.add(reply);
    return reply.future;
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) {
    expect(path, '/api/notes/n1');
    final reply = Completer<Map>();
    reads.add(reply);
    return reply.future;
  }
}

class _App extends AppState {
  _App() : super(DaemonService());
  @override
  final _Api api = _Api();
  final changes = StreamController<Map<String, dynamic>>.broadcast();
  @override
  Stream<Map<String, dynamic>> get events => changes.stream;
}

void main() {
  late _App app;
  late List<Note> saved;
  setUp(() {
    app = _App();
    saved = [];
  });
  tearDown(() async {
    await app.changes.close();
    app.dispose();
  });
  Future<void> open(
    WidgetTester tester, {
    bool existing = true,
    String lectureId = '',
  }) => tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: app,
      child: MaterialApp(
        home: Scaffold(
          body: MarkdownNoteForm(
            note: existing
                ? Note({'id': 'n1', 'title': '算法', 'body': '初稿'})
                : null,
            lectureId: lectureId,
            onSaved: saved.add,
          ),
        ),
      ),
    ),
  );
  testWidgets(
    'materials opens the course workspace, places selected files, and reads search hits',
    (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final capture = GlobalKey();
      await loadDeskCaptureFonts(t);
      final (api, _) = await shell.pump(
        t,
        const MaterialsPage(),
        capture: capture,
        searchHits: [
          {'kind': 'note', 'title': 'Search result', 'note_id': 'n1'},
          {
            'kind': 'transcript',
            'title': 'A transcript match',
            'lecture_id': 'lecture',
            'start_ms': 5000,
          },
        ],
      );
      api.responses['/api/library'] = {
        'stats': {'local_lectures': 3, 'bytes': 1024},
      };
      await t.tap(find.byKey(const ValueKey('materials-index')));
      await t.pumpAndSettle();
      expect(find.textContaining('3 ${l10n.libraryStatLocal}'), findsOneWidget);
      await t.tap(find.text(l10n.libraryReindex));
      await t.pumpAndSettle();
      expect(api.reindexes, 1);
      expect(find.text(l10n.libraryReindexed(3)), findsOneWidget);
      await t.tap(find.text(l10n.commonClose));
      await t.pumpAndSettle();
      api.responses['/api/notes/n1'] = {
        'id': 'n1',
        'title': 'Saved note',
        'body': 'Original body',
      };
      api.responses['${api.canvasPath('course:new')}/folder'] = {
        'library_dir': 'courses/new',
        'items': [
          {'path': 'handout.pdf', 'directory': false},
          {'path': 'summary.md', 'directory': false},
        ],
      };
      api.responses['/api/courses/new/lectures'] = {
        'course': {'id': 'new','spaceId':'course:new', 'title': 'Current Pack'},
        'lectures': [
          {
            'id': 'intro',
            'course_id': 'new',
            'title': 'Introduction',
            'has_playback': true,
          },
        ],
      };
      api.responses['/api/notes'] = [];
      api.canvases = [
        {
          'id': shell.fixtureNotebook,
          'title': 'Reading notes',
          'kind': 'notebook',
          'pack_ids': ['new'],
        },
      ];
      await t.tap(find.text('Current Pack'));
      await t.pumpAndSettle();
      expect(find.text(l10n.courseCanvases), findsOneWidget);
      expect(find.text('Reading notes'), findsOneWidget);
      api.canvases = [
        {...api.canvases.single, 'title': 'Seminar notes'},
      ];
      api.syncEvents.add({'type': 'canvas_changed', 'data': {}});
      await t.pumpAndSettle();
      expect(find.text('Seminar notes'), findsOneWidget);
      await captureDeskWidget(t, capture, 'COURSIVE_COURSE_CAPTURE');
      await t.ensureVisible(find.text(l10n.courseMaterialsFolder));
      await t.tap(find.text(l10n.courseMaterialsFolder));
      await t.pumpAndSettle();
      expect(find.text('handout.pdf'), findsOneWidget);
      for (final name in ['handout.pdf', 'summary.md']) {
        await t.tap(find.byKey(ValueKey('material-select-$name')));
        await t.pump();
      }
      await t.tap(find.widgetWithText(FilledButton, l10n.coursePlaceItems));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.coursePlaceInNew));
      await t.pumpAndSettle();
      expect(api.placements.single['files'], ['handout.pdf', 'summary.md']);
      expect(api.placements.single['course_id'], 'new');
      await t.tap(find.byTooltip(l10n.commonBack).first);
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'query');
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      await t.pumpAndSettle();
      expect(find.text('A transcript match'), findsOneWidget);
      await t.tap(find.text('Search result'));
      await t.pumpAndSettle();
      expect(find.byType(MarkdownFocusReader), findsOneWidget);
      expect(find.text('Original body', findRichText: true), findsOneWidget);
      await t.tap(find.byTooltip(l10n.commonEdit));
      await t.pumpAndSettle();
      expect(find.byType(MarkdownNoteForm), findsOneWidget);
      expect(
        t.widget<TextField>(find.byKey(const ValueKey('e'))).controller!.text,
        'Original body',
      );
    },
  );

  final title = find.byType(TextField).first;
  final body = find.byKey(const ValueKey('e'));
  final save = find.text(l10n.commonSave);

  Future<void> createOnRoute(WidgetTester tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: app,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => const MarkdownMaterialPage.create('course'),
                  ),
                ),
                child: const Text('Open note'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open note'));
    await tester.pumpAndSettle();
  }

  testWidgets('note back protects a changed title and allows explicit discard', (
    tester,
  ) async {
    await createOnRoute(tester);
    await tester.enterText(title, '我的标题');
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(l10n.noteUnsavedChanges), findsOneWidget);
    await tester.tap(find.text(l10n.studyKeepEditing));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(title).controller!.text, '我的标题');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.deskDiscard));
    await tester.pumpAndSettle();
    expect(find.text('Open note'), findsOneWidget);
    expect(app.api.writes, isEmpty);
  });

  testWidgets('note back skips a draft that was edited and reverted', (
    tester,
  ) async {
    await createOnRoute(tester);
    await tester.enterText(body, '撤销前');
    await tester.pump();
    await tester.enterText(body, '');
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Open note'), findsOneWidget);
    expect(app.api.writes, isEmpty);
  });

  testWidgets('back during a save shows progress and exits only once on success', (t) async {
    await createOnRoute(t);
    await t.enterText(body, 'Pending note');
    await t.pump();
    await t.tap(save);
    await t.pump();
    await t.binding.handlePopRoute();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(l10n.commonSaving), findsOneWidget);
    expect(find.byType(MarkdownNoteForm), findsOneWidget);
    await t.binding.handlePopRoute();
    app.api.replies.single.complete({'id': 'n1', 'title': 'Note', 'body': 'Pending note'});
    await t.pumpAndSettle();
    expect(find.text('Open note'), findsOneWidget);
    expect(app.api.writes, hasLength(1));
  });

  test('English note exits have a note-specific heading and translated choices', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect([en.noteUnsavedChanges, en.studyKeepEditing, en.deskDiscard, en.commonSave],
        ['Unsaved changes', 'Keep editing', 'Discard', 'Save']);
  });

  testWidgets('note back waits for a successful save of the latest draft', (
    tester,
  ) async {
    await createOnRoute(tester);
    Future<void> saveOnExit() async {
      final before = app.api.writes.length;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: find.byType(AlertDialog), matching: save),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(AlertDialog), findsNothing);
      expect(app.api.writes.length, before + 1);
    }

    await tester.enterText(body, '本地笔记');
    await tester.pump();
    await tester.tap(save);
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MarkdownNoteForm), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    app.api.replies.single.completeError(ApiError(503, 'offline'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, '本地笔记');
    Toast.of(tester.element(save)).dismiss();
    await tester.pumpAndSettle();

    await saveOnExit();
    app.api.replies.last.completeError(ApiError(503, 'offline'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, '本地笔记');
    Toast.of(tester.element(save)).dismiss();
    await tester.pumpAndSettle();

    await saveOnExit();
    await tester.enterText(body, '补充例子');
    app.api.replies.last.complete({'id': 'n1', 'title': '笔记', 'body': '本地笔记'});
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(body).controller!.text, '补充例子');
    await saveOnExit();
    expect(app.api.writes.last['base_body'], '本地笔记');
    expect(app.api.writes.last['body'], '补充例子');
    app.api.replies.last.complete({'id': 'n1', 'title': '笔记', 'body': '补充例子'});
    await tester.pumpAndSettle();
    expect(find.text('Open note'), findsOneWidget);
    expect(app.api.writes.length, 4);
  });

  testWidgets(
    'typing during a save remains a draft based on the acknowledged body',
    (tester) async {
      await open(tester, existing: false, lectureId: 'lecture');
      await tester.enterText(body, '第一版');
      await tester.pump();
      await tester.tap(save);
      expect(app.api.writes.single['lecture_id'], 'lecture');
      await tester.enterText(body, '第二版');
      await tester.enterText(title, '新标题');
      app.api.replies.single.complete({
        'id': 'n1',
        'title': '未命名笔记',
        'body': '第一版',
      });
      await tester.pump();
      expect(saved.single.body, '第一版');
      expect(tester.widget<TextField>(body).controller!.text, '第二版');
      await tester.pump();
      await tester.tap(save);
      expect(app.api.writes.last, containsPair('id', 'n1'));
      expect(app.api.writes.last, containsPair('base_body', '第一版'));
      expect(app.api.writes.last, containsPair('base_title', '未命名笔记'));
      expect(app.api.writes.last, containsPair('title', '新标题'));
      expect(app.api.writes.last, containsPair('body', '第二版'));
      app.api.replies.last.complete({
        'id': 'n1',
        'title': '新标题',
        'body': '第二版',
      });
      await tester.pump();
    },
  );
  testWidgets('discard returns to the refreshed note and keeps the newest save base', (t) async {
    final (api, _) = await shell.pump(
      t,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const MarkdownMaterialPage.note('n1'),
            ),
          ),
          child: const Text('Open existing'),
        ),
      ),
    );
    const path = '/api/notes/n1';
    api.responses[path] = {'id': 'n1', 'title': '第一版', 'body': '旧正文'};
    await t.tap(find.text('Open existing'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonEdit));
    await t.pumpAndSettle();
    final slow = Completer<Map>();
    api.responses[path] = slow.future;
    api.syncEvents.add({'type': 'notes_changed'});
    await t.pump();
    api.responses[path] = {'id': 'n1', 'title': '第三版', 'body': '最新正文'};
    api.syncEvents.add({'type': 'notes_changed'});
    await t.pumpAndSettle();
    slow.complete({'id': 'n1', 'title': '第二版', 'body': '迟到的正文'});
    await t.pumpAndSettle();
    expect(t.widget<TextField>(body).controller!.text, '最新正文');
    await t.enterText(body, '尚未提交的改动');
    await t.pump();
    await t.tap(find.widgetWithText(TextButton, l10n.commonBack));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.deskDiscard));
    await t.pumpAndSettle();
    final reader = t.widget<MarkdownFocusReader>(find.byType(MarkdownFocusReader));
    expect(reader.document.body, '最新正文');
    expect(reader.document.title, '第三版');
    await t.tap(find.byTooltip(l10n.commonEdit));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(body).controller!.text, '最新正文');
    expect(t.widget<MarkdownNoteForm>(find.byType(MarkdownNoteForm)).note!.body, '最新正文');
  });

  testWidgets('changes received while typing are visible on discard, never the save base', (t) async {
    final refreshed = <Note>[];
    await t.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: app,
        child: MaterialApp(
          home: Scaffold(
            body: MarkdownNoteForm(
              note: Note({'id': 'n1', 'title': '迭代', 'body': '第一版'}),
              onSaved: saved.add,
              onReloaded: refreshed.add,
              onRead: () {},
            ),
          ),
        ),
      ),
    );
    await t.enterText(body, '我的新草稿');
    await t.pump();
    app.changes.add({'type': 'notes_changed', 'data': {'id': 'other'}});
    app.changes.add({'type': 'notes_changed', 'data': {'canvas_id': 'c'}});
    await t.pump();
    expect(app.api.reads, isEmpty);
    app.changes.add({'type': 'notes_changed', 'data': {'id': 'n1'}});
    await t.pump();
    expect(app.api.reads, hasLength(1));
    app.api.reads.single.complete({'id': 'n1', 'title': '同步', 'body': '第二版'});
    await t.pumpAndSettle();
    expect(t.widget<TextField>(body).controller!.text, '我的新草稿');
    expect(app.api.writes, isEmpty);
    await t.tap(save);
    await t.pump();
    expect(app.api.writes.single['base_body'], '第一版');
    expect(app.api.writes.single['base_title'], '迭代');
    app.api.replies.single.completeError(ApiError(409, 'conflict'));
    // The save indicator is still animating behind the conflict dialog.
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.text(l10n.studyKeepEditing));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(TextButton, l10n.commonBack));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.deskDiscard));
    await t.pumpAndSettle();
    expect(saved, isEmpty);
    expect(refreshed.single.body, '第二版');
  });

  testWidgets('a reload is not a save and cannot switch the editor to another note', (tester) async {
    await open(tester);
    for (final id in ['n1', 'other']) {
      app.changes.add({'type': 'notes_changed'});
      await tester.pump();
      app.api.reads.last.complete({'id': id, 'title': '算法', 'body': '内容 $id'});
      await tester.pump();
      expect(tester.widget<TextField>(body).controller!.text, '内容 n1');
    }
    expect(app.api.writes, isEmpty);
    expect(saved, isEmpty);
  });

  testWidgets('a refresh started before a save cannot replace the saved note', (
    tester,
  ) async {
    await open(tester);
    app.changes.add({'type': 'notes_changed'});
    await tester.pump();
    await tester.enterText(body, '已保存');
    await tester.pump();
    await tester.tap(save);
    app.api.replies.single.complete({'id': 'n1', 'title': '算法', 'body': '已保存'});
    await tester.pump();
    app.api.reads.single.complete({'id': 'n1', 'title': '算法', 'body': '初稿'});
    await tester.pump();
    expect(tester.widget<TextField>(body).controller!.text, '已保存');
  });
  testWidgets(
    'a failed conflict copy keeps the original guard for a later save',
    (tester) async {
      await open(tester);
      await tester.enterText(body, '本地修改');
      await tester.pump();
      await tester.tap(save);
      app.api.replies.single.completeError(ApiError(409, 'conflict'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text(l10n.noteSaveCopy));
      await tester.pump();
      expect(app.api.writes.length, 2);
      expect(app.api.writes.last.containsKey('id'), isFalse);
      app.api.replies.last.completeError(ApiError(503, 'unavailable'));
      await tester.pump();
      await tester.pumpAndSettle();
      Toast.of(tester.element(save)).dismiss();
      await tester.pumpAndSettle();
      await tester.tap(save);
      expect(app.api.writes.last['id'], 'n1');
      expect(app.api.writes.last['base_body'], '初稿');
      expect(app.api.writes.last['body'], '本地修改');
      app.api.replies.last.complete({
        'id': 'n1',
        'title': '算法',
        'body': '本地修改',
      });
      await tester.pump();
    },
  );

  testWidgets('closing the editor during a save does not notify the old host', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(body, '修改');
    await tester.pump();
    await tester.tap(save);
    await tester.pumpWidget(const SizedBox());
    app.api.replies.single.complete({'id': 'n1', 'title': '算法', 'body': '修改'});
    await tester.pump();
    expect(saved, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
