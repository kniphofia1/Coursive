import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:coursive/theme/prefs.dart';

import 'package:coursive/core/api.dart' show ApiError;
import 'package:coursive/core/models.dart' show Course;
import 'package:coursive/features/player/player_page.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/player/recording_page_builder.dart';
import 'package:coursive/features/study_canvas/document_lecture_links.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/timestamp_links.dart';

import 'support/desk_capture.dart';
import 'support/shell_fixture.dart' as shell;
import 'support/study_canvas.dart' as f;
import 'support/study_ink.dart' show sheet;

StudyCard note(
  String id, {
  String lecture = '',
  String text = '[12:48] 讲义正文',
  double y = 160,
}) => StudyCard(
  id: id,
  type: 'text',
  layer: 'main',
  format: 'markdown',
  title: id,
  sourceLectureId: lecture,
  text: text,
  rect: Rect.fromLTWH(120, y, 570, 240),
);

StudyCard recording(
  String id,
  String lecture, {
  bool online = false,
  double y = 160,
}) => StudyCard(
  id: id,
  type: 'video',
  layer: 'main',
  title: id,
  generation: online ? 'desk-lecture' : '',
  documentId: online ? lecture : '',
  sourceLectureId: online ? '' : lecture,
  path: online ? '' : 'recordings/$id.mp4',
  rect: Rect.fromLTWH(820, y, 470, 260),
);

StudyConnection edge(String a, String b) => StudyConnection('$a-$b', a, b, '');
Finder face(String id) => find.byKey(ValueKey('study-card/$id'));
Finder inside(String id, Finder child) =>
    find.descendant(of: face(id), matching: child);

class _Board extends f.FixtureApi {
  _Board(StudyDocument d) : super(d.json()) {
    responses['${canvasPath('fixture')}/document'] = doc;
    for (final id in ['a', 'b']) {
      responses['/api/lectures/$id'] = {
        'lecture': {'id': id, 'has_playback': true},
        'assets': [],
      };
    }
  }
  @override
  Future<dynamic> put(String path, Object body) async {
    if (path != '${canvasPath('fixture')}/document') {
      return super.put(path, body);
    }
    final next = (body as Map).cast<String, dynamic>();
    for (final card in next['objects'] as List) {
      if ((card['source_lecture_id'] ?? '') != '') {
        throw ApiError(400, 'Notebook cards cannot store a source lecture ID');
      }
    }
    return responses[path] = await saveStudyCanvas('fixture', next);
  }
}

class _Player extends LecturePlayer {
  _Player({required super.api, required super.lectureId, required super.prefs});
  int? started;
  @override
  Future<void> playFrom(int ms, {int? ticket}) async {
    started = ms;
    position.value = Duration(milliseconds: ms);
  }
}

class _Playback {
  _Playback(this.prefs);
  final UiPrefs prefs;
  static Future<_Playback> setup() async {
    SharedPreferences.setMockInitialValues({});
    return _Playback(await UiPrefs.load());
  }

  final requests = <(String, int?)>[];
  _Player? local;
  Widget wrap(Widget app) => MultiProvider(
    providers: [
      ChangeNotifierProvider<UiPrefs>.value(value: prefs),
      ChangeNotifierProvider(
        create: (_) => AppState(DaemonService())
          ..courses = [
            Course({'id': 'pack', 'title': 'Library course'}),
          ],
      ),
      ChangeNotifierProvider(create: (c) => ScheduleStore(c.read<AppState>())),
      Provider<CanvasVideoPlayerBuilder>.value(
        value: ({required api, required lectureId, required prefs}) =>
            local = _Player(api: api, lectureId: lectureId, prefs: prefs),
      ),
      Provider<RecordingPageBuilder>.value(
        value: ({required lectureId, required playbackTicket, int? startMs}) {
          requests.add((lectureId, startMs));
          return Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                child: const Text('Return to handout'),
                onPressed: () {
                  context.read<CanvasRecordingPosition>()(
                    lectureId,
                    const Duration(seconds: 770),
                  );
                  Navigator.pop(context);
                },
              ),
            ),
          );
        },
      ),
    ],
    child: app,
  );
}

Future<void> select(WidgetTester t) async {
  await t.tap(find.byKey(const ValueKey('study-tool-select')));
  await t.pumpAndSettle();
}

Future<void> fitCanvas(WidgetTester t) async {
  final fit = find.byTooltip('显示全部材料');
  if (fit.evaluate().isEmpty) {
    await t.tap(find.byTooltip('画布菜单'));
    await t.pumpAndSettle();
    await t.tap(find.text('显示全部材料'));
  } else {
    await t.tap(fit);
  }
  await t.pumpAndSettle();
}

void main() {
  test('explicit times, provenance, card identity and single-lesson default have strict priority', () {
    final a =
        note(
            'Overview',
            lecture: 'own',
            text: '[00:02](coursive://lecture/one?t=2) [00:02](coursive://lecture/two?t=2)',
          )
          ..sources.add(
            StudyAnchor(
              id: 'transcript',
              objectId: 'src',
              kind: 'video',
              sourceLectureId: 'proof',
              timeStartMs: 1000,
              timeEndMs: 3000,
            ),
          );
    final d = sheet()
      ..cards.addAll([a, recording('film', 'linked')])
      ..connections.add(edge('film', a.id));
    final links = DocumentLectureLinks(d, 'lesson');
    final explicit = <String?>[];
    prepareMarkdown(
      a.text,
      onTime: (stamp) {
        explicit.add(links.resolve(a, stamp.ref).lectureId);
        return null;
      },
    );
    expect(explicit, ['one', 'two']);
    expect(links.resolve(a, const TimeRef('', 2)).lectureId, 'proof');
    a.rect = a.rect.shift(const Offset(2300, 0));
    a.title = 'film';
    expect(links.resolve(a, const TimeRef('', 4)).lectureId, 'own');
    a.sourceLectureId = '';
    expect(links.resolve(a, const TimeRef('', 4)).lectureId, 'lesson');
  });

  test('one hop in either direction, distinct IDs, visible-only fallback and conflicting handouts', () {
    final a = note('A'),
        b = note('B'),
        f = recording('film', 'two', online: true),
        copy = recording('copy', 'two');
    final d = sheet()
      ..cards.addAll([a, b, f, copy])
      ..connections.addAll([
        edge(a.id, b.id),
        edge(f.id, b.id),
        edge(b.id, copy.id),
      ]);
    DocumentLectureLinks links() => DocumentLectureLinks(d, '');
    expect(links().resolve(a).lectureId, isNull);
    expect(links().resolve(b).lectureId, 'two');
    d.connections.clear();
    expect(links().resolve(a).lectureId, 'two');
    final other = recording('other', 'one');
    d.cards.add(other);
    expect(links().resolve(a).lectureId, isNull);
    d.connections.addAll([edge(a.id, other.id), edge(f.id, a.id)]);
    expect(links().resolve(a).candidates, unorderedEquals(['one', 'two']));
    d.layers.add(StudyLayer('hidden', 'hidden', visible: false));
    other.layer = 'hidden';
    expect(links().resolve(a).lectureId, 'two');
    d.connections.clear();
    a.text = '[01:00](coursive://lecture/other?t=60) and [02:00]';
    expect(links().resolve(a).lectureId, isNull);
  });

  test('ranges are inclusive, point windows stop at the next same-lecture timestamp or 60 seconds', () {
    final a = note(
      'A',
      lecture: 'x',
      text:
          '[01:00] [01:03](coursive://lecture/y?t=63) [01:05] [12:48]–[12:50]',
    );
    final links = DocumentLectureLinks(sheet()..cards.add(a), '');
    final refs = <TimeRef>[];
    prepareMarkdown(
      a.text,
      onTime: (s) {
        refs.add(s.ref);
        return null;
      },
    );
    expect(links.endExclusive(a, refs.first, 'x'), 65);
    expect(links.endExclusive(a, refs[2], 'x'), 125);
    expect(links.endExclusive(a, refs.last, 'x'), 771);
  });

  test(
    'a verified passage owns all its timestamps before time-window provenance',
    () {
      const passage = '[01:00] to [02:00]';
      final n = note('notes', text: passage, lecture: 'card')
        ..sources.addAll([
          StudyAnchor(
            id: 'quote',
            objectId: 'notes',
            kind: 'text',
            start: 0,
            end: passage.length,
            quote: passage,
            sourceLectureId: 'passage',
            timeStartMs: 60000,
            timeEndMs: 61000,
          ),
          StudyAnchor(
            id: 'time',
            objectId: 'source',
            kind: 'video',
            sourceLectureId: 'interval',
            timeStartMs: 120000,
            timeEndMs: 121000,
          ),
        ]);
      final links = DocumentLectureLinks(sheet()..cards.add(n), '');
      expect(
        links
            .resolve(n, const TimeRef('', 120), passage.indexOf('[02:00]'))
            .lectureId,
        'passage',
      );
      n.text = 'Edited: $passage';
      expect(
        links
            .resolve(n, const TimeRef('', 120), n.text.indexOf('[02:00]'))
            .lectureId,
        'interval',
      );
    },
  );

  test('stale receipt falls through to card, lesson, direct recording and singleton', () {
    final a = StudyAnchor(
      id: 'stale',
      kind: 'video',
      objectId: 'source',
      documentId: 'desk-source/task',
      fingerprint: 'old',
      timeStartMs: 768000,
      timeEndMs: 770000,
    );
    final n = note('Notes', lecture: 'own')..sources.add(a);
    final doc = sheet()
      ..cards.addAll([
        n,
        recording('A', 'a', online: true),
        recording('B', 'b', online: true),
      ])
      ..connections.add(edge('A', 'Notes'));
    const stamp = TimeRef('', 768);
    DocumentLectureLinks index(String lesson) => DocumentLectureLinks(
      doc,
      lesson,
      verified: {DocumentLectureLinks.receiptKey(a): ''},
    );
    expect(index('lesson').resolve(n, stamp).lectureId, 'own');
    n.sourceLectureId = '';
    expect(index('lesson').resolve(n, stamp).lectureId, 'lesson');
    expect(index('').resolve(n, stamp).lectureId, 'a');
    doc.connections.clear();
    doc.cards.removeWhere((c) => c.id == 'A');
    expect(index('').resolve(n, stamp).lectureId, 'b');
    expect(index('').relatedDocuments('b'), [n]);
  });

  for (final stale in [false, true]) {
    testWidgets(
      'signed transcript proof is checked before resolving a timestamp (stale=$stale)',
      (t) async {
        final anchor = StudyAnchor(
          id: 'proof',
          kind: 'video',
          objectId: 'source',
          documentId: 'desk-source/task',
          fingerprint: 'fixture-fingerprint',
          timeStartMs: 768000,
          timeEndMs: 770000,
        );
        final a = note('Notes')..sources.add(anchor);
        final api = _Board(
          sheet()
            ..cards.addAll([
              a,
              recording('Film A', 'a', online: true),
              recording('Film B', 'b', online: true, y: 560),
            ])
            ..connections.add(edge('Film B', 'Notes')),
        );
        api.responses['/api/desk/notebook/fixture/drafts/task/sources/proof'] =
            {
              'kind': 'read_transcript',
              'lecture_id': 'a',
              'anchor': {...anchor.json(), if (stale) 'fingerprint': 'changed'},
            };
        final playback = await _Playback.setup();
        final canvas = await f.open(
          t,
          api,
          notebook: true,
          wrap: playback.wrap,
        );
        await select(t);
        await t.tap(find.text('12:48'));
        await t.pumpAndSettle();
        expect(playback.requests, [(stale ? 'b' : 'a', 768000)]);
        if (stale) {
          await t.tap(find.text('Return to handout'));
          await t.pumpAndSettle();
          final live = canvas.currentState!.document!;
          expect(DocumentLectureLinks(live, '').relatedDocuments('b').map((c) => c.id), [
            'Notes',
          ]);
          await fitCanvas(t);
          await t.tap(find.text('12:48').hitTestable());
          await t.pumpAndSettle();
          expect(playback.requests, [('b', 768000), ('b', 768000)]);
          expect(find.byType(SimpleDialog), findsNothing);
        }
        await f.close(t);
      },
    );
  }

  testWidgets(
    'an unavailable explicit lecture never falls back to another recording',
    (t) async {
      final a = note(
        'Notes',
        text: '[12:48](coursive://lecture/missing?t=768)',
      );
      final api = _Board(
        sheet()..cards.addAll([a, recording('Other', 'a', online: true)]),
      );
      final playback = await _Playback.setup();
      await f.open(t, api, notebook: true, wrap: playback.wrap);
      await select(t);
      await t.tap(find.text('12:48'));
      await t.pumpAndSettle();
      expect(playback.requests, isEmpty);
      expect(find.text('视频暂不可用'), findsOneWidget);
      await f.close(t);
    },
  );

  testWidgets(
    'handout timestamp asks for the source host before external playback',
    (t) async {
      const id = 'transcript-only', host = 'recording.example';
      final launches = <String>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'launch');
        launches.add(call.arguments['url'] as String);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final (api, _) = await shell.pump(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    const PlayerPage(lectureId: id, startInCanvas: true),
              ),
            ),
            child: const Text('Open lesson'),
          ),
        ),
      );
      api.responses['/api/lectures/$id'] = {
        'lecture': {'id': id, 'canvasId':'transcript-board','spaceId':'test-space','title': 'Transcript lesson'},
      };
      api.responses['/api/lectures/$id/media'] = {
        'transcript_only': true,
        'streams': [],
        'duration': 1800,
        'source_url': 'https://$host/watch?lesson=1',
      };
      api.doc =
          (sheet()
                ..cards.addAll([
                  note('Notes'),
                  StudyCard(
                    id: 'recording',
                    type: 'lecture',
                    layer: 'main',
                    rect: const Rect.fromLTWH(720, 160, 450, 250),
                  ),
                ]))
              .json();
      await t.tap(find.text('Open lesson'));
      await t.pumpAndSettle();
      await select(t);
      for (final confirm in [false, true]) {
        await fitCanvas(t);
        await t.tap(find.text('12:48').hitTestable());
        await t.pumpAndSettle();
        final dialog = find.byType(AlertDialog);
        expect(
          find.descendant(of: dialog, matching: find.text(host)),
          findsOneWidget,
        );
        expect(launches, isEmpty);
        await t.tap(
          find.descendant(
            of: dialog,
            matching: find.text(confirm ? '打开' : '取消'),
          ),
        );
        await t.pumpAndSettle();
        expect(
          launches,
          confirm ? ['https://$host/watch?lesson=1#t=768'] : isEmpty,
        );
      }
      await f.close(t);
    },
  );

  testWidgets(
    'untimed lecture link preserves resume and an explicit zero starts at zero',
    (t) async {
      for (final (suffix, offset) in [('', null), ('?t=0', 0)]) {
        final doc = sheet()
          ..cards.addAll([
            note('Notes', text: '[Watch](coursive://lecture/a$suffix)'),
            recording('Film', 'a', online: true),
          ]);
        final playback = await _Playback.setup();
        await f.open(t, _Board(doc), notebook: true, wrap: playback.wrap);
        await select(t);
        await t.tap(find.text('Watch', findRichText: true));
        await t.pumpAndSettle();
        expect(playback.requests, [('a', offset)]);
        await f.close(t);
      }
    },
  );

  for (final online in [false, true]) {
    testWidgets(
      'one-hop notebook timestamp plays the matching ${online ? "online" : "local"} recording at 768000ms',
      (t) async {
        final doc = sheet()
          ..cards.addAll([
            note('Notes'),
            recording('Film', 'a', online: online),
            recording('Other', 'b', y: 570),
          ])
          ..connections.add(edge('Film', 'Notes'));
        final playback = await _Playback.setup();
        await f.open(t, _Board(doc), notebook: true, wrap: playback.wrap);
        await select(t);
        await t.tap(find.text('12:48'));
        await t.pumpAndSettle();
        if (online) {
          expect(playback.requests, [('a', 768000)]);
          await t.tap(find.text('Return to handout'));
          await t.pumpAndSettle();
          final chip = t.widget<TimestampChip>(
            find.byType(TimestampChip).first,
          );
          expect(chip.clock!.value, (lectureId: 'a', seconds: 770));
          expect(chip.activeAt!(chip.clock!.value!), isTrue);
        } else {
          expect(playback.requests, isEmpty);
          expect(playback.local?.source?.uri, contains('Film.mp4'));
          expect(playback.local?.started, 768000);
        }
        await f.close(t);
      },
    );
  }

  testWidgets(
    'notebook rebinding preserves unrelated and chosen edges and undoes in one step',
    (t) async {
      final doc = sheet()
        ..cards.addAll([
          note('Notes'),
          note('Peer', y: 530),
          recording('A', 'a', online: true),
          recording('B', 'b', online: true, y: 550),
        ])
        ..connections.addAll([
          edge('A', 'Notes'),
          edge('Notes', 'B')..label = 'Keep',
          edge('Notes', 'Peer'),
          edge('Peer', 'A'),
        ]);
      final api = _Board(doc);
      final playback = await _Playback.setup();
      final key = await f.open(t, api, notebook: true, wrap: playback.wrap);
      await select(t);
      await t.tap(inside('Notes', find.text('12:48')));
      await t.pumpAndSettle();
      await t.tap(find.text('仅跳转这一次'));
      await t.pumpAndSettle();
      await t.tap(find.text('将整张讲义绑定到此课次').last);
      await t.pumpAndSettle();
      await t.tap(
        find.descendant(
          of: find.byType(SimpleDialog),
          matching: find.text('B'),
        ),
      );
      await t.pumpAndSettle();
      final state = key.currentState!;
      expect(await state.flush(), isTrue);
      final saved = StudyDocument.fromJson(api.doc);
      expect(saved.cards.first.sourceLectureId, isEmpty);
      expect(saved.connections.map((e) => e.id), [
        'Notes-B',
        'Notes-Peer',
        'Peer-A',
      ]);
      expect(saved.connections.first.label, 'Keep');
      expect(
        DocumentLectureLinks(saved, '').resolve(saved.cards.first).lectureId,
        'b',
      );
      await state.document!.undo();
      expect(await state.flush(), isTrue);
      expect(
        StudyDocument.fromJson(api.doc).connections.map((e) => e.id),
        doc.connections.map((e) => e.id),
      );
      await f.close(t);
    },
  );

  testWidgets('lesson binding saves the lecture on the card and is undoable', (
    t,
  ) async {
    final n = note('Notes')
      ..sources.addAll([
        for (final id in ['a', 'b'])
          StudyAnchor(
            id: id,
            objectId: 'source',
            kind: 'video',
            sourceLectureId: id,
            timeStartMs: 768000,
            timeEndMs: 769000,
          ),
      ]);
    final api = _Board(sheet()..cards.add(n));
    final playback = await _Playback.setup();
    final key = await f.open(t, api, wrap: playback.wrap);
    await select(t);
    await t.tap(find.text('12:48'));
    await t.pumpAndSettle();
    await t.tap(find.text('仅跳转这一次'));
    await t.pumpAndSettle();
    await t.tap(find.text('将整张讲义绑定到此课次').last);
    await t.pumpAndSettle();
    await t.tap(
      find.descendant(of: find.byType(SimpleDialog), matching: find.text('b')),
    );
    await t.pumpAndSettle();
    expect(playback.requests, [('b', 768000)]);
    final state = key.currentState!;
    expect(await state.flush(), isTrue);
    expect(StudyDocument.fromJson(api.doc).cards.single.sourceLectureId, 'b');
    await state.document!.undo();
    expect(await state.flush(), isTrue);
    expect(
      StudyDocument.fromJson(api.doc).cards.single.sourceLectureId,
      isEmpty,
    );
    await f.close(t);
  });

  testWidgets(
    'a library lecture without a visible recording offers only a jump or timestamp URI',
    (t) async {
      final api = _Board(sheet()..cards.add(note('Notes')));
      api.responses['/api/courses/pack/lectures'] = {
        'lectures': [
          {'id': 'b', 'title': 'Library film', 'has_playback': true},
        ],
      };
      final playback = await _Playback.setup();
      final key = await f.open(t, api, notebook: true, wrap: playback.wrap);
      await select(t);
      await t.tap(find.text('12:48'));
      await t.pumpAndSettle();
      await t.tap(find.text('仅跳转这一次'));
      await t.pumpAndSettle();
      expect(find.text('将整张讲义绑定到此课次'), findsNothing);
      await t.tap(find.text('补全这条时间戳的链接').last);
      await t.pumpAndSettle();
      await t.tap(find.text('Library course'));
      await t.pumpAndSettle();
      await t.tap(find.text('Library film'));
      await t.pumpAndSettle();
      expect(playback.requests, [('b', 768000)]);
      expect(await key.currentState!.flush(), isTrue);
      final saved = StudyDocument.fromJson(api.doc);
      expect(
        saved.cards.single.text,
        startsWith('[12:48](coursive://lecture/b?t=768)'),
      );
      expect(saved.cards.single.sourceLectureId, isEmpty);
      expect(saved.connections, isEmpty);
      await f.close(t);
    },
  );

  for (final mode in ['仅跳转这一次', '补全这条时间戳的链接', '将整张讲义绑定到此课次']) {
    testWidgets(
      'unbound duplicate timestamps wait for an explicit recording choice: $mode',
      (t) async {
        final a = note('Notes', text: '[12:48] one\n\n[12:48] two');
        final doc = sheet()
          ..cards.addAll([
            a,
            recording('Film A', 'a', online: true),
            recording('Film B', 'b', online: true, y: 570),
          ]);
        final playback = await _Playback.setup();
        final api = _Board(doc);
        final key = await f.open(t, api, notebook: true, wrap: playback.wrap);
        await select(t);
        await t.tap(find.text('12:48').last);
        await t.pumpAndSettle();
        expect(playback.requests, isEmpty);
        final dialog = find.byType(SimpleDialog);
        expect(dialog, findsOneWidget);
        if (mode != '仅跳转这一次') {
          await t.tap(find.text('仅跳转这一次'));
          await t.pumpAndSettle();
          await t.tap(find.text(mode).last);
          await t.pumpAndSettle();
        }
        await t.tap(find.descendant(of: dialog, matching: find.text('Film B')));
        await t.pumpAndSettle();
        expect(playback.requests, [('b', 768000)]);
        expect(await key.currentState!.flush(), isTrue);
        final persisted = StudyDocument.fromJson(api.doc);
        final saved = persisted.cards.firstWhere((c) => c.id == 'Notes');
        expect(saved.sourceLectureId, isEmpty);
        expect(
          persisted.connections.map((e) => (e.from, e.to)),
          mode.startsWith('将') ? [('Notes', 'Film B')] : isEmpty,
        );
        expect(
          saved.text,
          mode.startsWith('补')
              ? '[12:48] one\n\n[12:48](coursive://lecture/b?t=768) two'
              : a.text,
        );
        await f.close(t);
      },
    );
  }
  testWidgets(
    'two handouts highlight at whole seconds without moving the view or rebuilding Markdown',
    (t) async {
      final a = note('讲义一', text: '# 线性模型\n\n[12:48] 参数估计\n\n[20:00] 模型检验'),
          b = note(
            '课堂笔记',
            text: '# 复习笔记\n\n[12:48] 例题讨论\n\n[20:00] 练习',
            y: 520,
          );
      final player = f.FixturePlayer();
      final capture = GlobalKey();
      await loadDeskCaptureFonts(t);
      final key = await f.open(
        t,
        _Board(sheet()..cards.addAll([a, b])),
        player: player,
        capture: capture,
      );
      final doc = key.currentState!.document!;
      final before = (doc.zoom, doc.camera);
      final markdown = inside(a.id, find.byType(CoursiveMarkdown));
      final renderer = t.widget(markdown);
      final chips = find.byType(TimestampChip);
      final clock = t.widget<TimestampChip>(chips.first).clock!;
      var updates = 0;
      void count() {
        updates++;
      }

      clock.addListener(count);
      int highlighted(String text) => find
          .descendant(
            of: find.byWidgetPredicate(
              (w) => w is TimestampChip && w.label == text,
            ),
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.selected == true,
            ),
          )
          .evaluate()
          .length;
      player.position.value = const Duration(minutes: 12, seconds: 50);
      await t.pumpAndSettle();
      expect(highlighted('12:48'), 2);
      expect(highlighted('20:00'), 0);
      await captureDeskWidget(t, capture, 'COURSIVE_HANDOUT_TIME_CAPTURE');
      player.position.value = const Duration(
        minutes: 12,
        seconds: 50,
        milliseconds: 950,
      );
      await t.pump();
      expect(updates, 1);
      player.position.value = const Duration(minutes: 20);
      await t.pumpAndSettle();
      expect(highlighted('12:48'), 0);
      expect(highlighted('20:00'), 2);
      expect(t.widget(markdown), same(renderer));
      expect((doc.zoom, doc.camera), before);
      clock.removeListener(count);
      await f.close(t);
    },
  );

  for (final multiple in [false, true]) {
    testWidgets(
      'recording locates the selected related handout (multiple: $multiple)',
      (t) async {
        final a = note('第一张'),
            b = note('第二张', y: 490),
            video = recording('Film', 'a', online: true);
        final doc = sheet()
          ..cards.addAll([a, if (multiple) b, video])
          ..connections.addAll([
            edge(a.id, video.id),
            if (multiple) edge(video.id, b.id),
          ]);
        final key = await f.open(t, _Board(doc), notebook: true);
        await select(t);
        await t.tapAt(t.getTopLeft(face('Film')) + const Offset(55, 16));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('关联讲义'));
        await t.pumpAndSettle();
        if (multiple) {
          final dialog = find.byType(SimpleDialog);
          expect(
            find.descendant(of: dialog, matching: find.text(a.title)),
            findsOneWidget,
          );
          await t.tap(
            find.descendant(of: dialog, matching: find.text(b.title)),
          );
          await t.pumpAndSettle();
        } else {
          expect(find.byType(SimpleDialog), findsNothing);
        }
        final live = key.currentState!.document!;
        final target = multiple ? b : a;
        final rendered = t.getCenter(face(target.id));
        expect(rendered.dx, closeTo(800, 160));
        expect(rendered.dy, closeTo(550, 160));
        expect(live.camera, isNot(Offset.zero));
        await f.close(t);
      },
    );
  }

  for (final cross in [false, true]) {
    testWidgets(
      'insert at the caret and play the saved ${cross ? "cross-lecture link" : "bare timestamp"}',
      (t) async {
        final a = note('讲义', lecture: cross ? 'other' : 'fixture', text: 'AB');
        final lesson = StudyCard(
          id: 'lecture',
          type: 'lecture',
          layer: 'main',
          rect: const Rect.fromLTWH(800, 160, 500, 300),
        );
        final doc = sheet()..cards.addAll([a, lesson]);
        final player = _LessonPlayer();
        final key = await f.open(t, _Board(doc), player: player);
        player.position.value = const Duration(minutes: 12, seconds: 48);
        await t.tap(inside(a.id, find.byTooltip('更多')));
        await t.pumpAndSettle();
        await t.tap(find.text('编辑 Markdown'));
        await t.pumpAndSettle();
        final editor = t.widget<TextField>(
          find.byKey(const ValueKey('study-inline-text')),
        );
        editor.controller!.selection = const TextSelection.collapsed(offset: 1);
        await t.tap(find.byTooltip('插入 [mm:ss]'));
        await t.pump();
        final expected = cross
            ? 'A[12:48](coursive://lecture/fixture?t=768) B'
            : 'A[12:48] B';
        expect(editor.controller!.text, expected);
        await t.tap(find.byTooltip('保存'));
        await t.pumpAndSettle();
        expect(
          key.currentState!.document!.cards
              .firstWhere((c) => c.id == a.id)
              .text,
          expected,
        );
        await t.tap(find.text('12:48'));
        await t.pumpAndSettle();
        expect(player.requestedPlayback, 768000);
        await f.close(t);
      },
    );
  }
}

class _LessonPlayer extends f.FixturePlayer {
  _LessonPlayer() {
    source = Source(label: 'recording', uri: 'memory://recording', local: true);
  }
}
