// Protocol fixtures for host-issued citations, the views they lead to and
// pinned answer identity (spec 0027). They do not exercise a real model.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_plugins.dart' show fillWithPlugin;
import 'support/study_citations.dart';

Map<String, dynamic> turn(
  String id,
  String answer,
  List<Map> cited, {
  List suggestions = const [],
}) => {
  'id': id,
  'question': '问题 $id',
  'answer': answer,
  'state': 'done',
  'context_key': 'scope',
  'result': {
    'schema_version': 2,
    'sources': [],
    'evidence': cited,
    'suggestions': suggestions,
  },
};

const escape = KeyDownEvent(
  physicalKey: PhysicalKeyboardKey.escape,
  logicalKey: LogicalKeyboardKey.escape,
  timeStamp: Duration.zero,
);

class InterruptedCanvasApi extends fixture.FixtureApi {
  InterruptedCanvasApi(super.doc);
  final first = StreamController<Map<String, dynamic>>.broadcast();
  int connections = 0;

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) {
    if (path != '/api/events') return super.sse(path, method: method, body: body);
    return connections++ == 0 ? first.stream : syncEvents.stream;
  }
}

class PagedApi extends fixture.FixtureApi {
  PagedApi(super.doc);
  @override
  Future<dynamic> studyPDFPage(String id, String source, int page) async => {
    'file': 'page-$page.png',
    'width': 600,
    'height': 800,
    'count': 3,
    'text': page == 2 ? pageText : 'Page one',
    'boxes': page == 2
        ? [
            {'start': 0, 'end': 8, 'x': .1, 'y': .2, 'w': .5, 'h': .04},
            {'start': 8, 'end': 17, 'x': .1, 'y': .26, 'w': .6, 'h': .04},
          ]
        : [],
  };
}

class FakeMedia implements Player {
  bool paused = false;
  @override
  PlayerState get state => const PlayerState();
  @override
  Future<void> pause() async => paused = true;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class SeekPlayer extends fixture.FixturePlayer {
  final fake = FakeMedia();
  final seeks = <int>[];
  @override
  Future<void> pause() => fake.pause();
  @override
  void seekTo(int ms) {
    seeks.add(ms);
    position.value = Duration(milliseconds: ms);
  }
}

void main() {
  testWidgets('a saved answer accounts for plugin slots and can be pinned after freeing one', (t) async {
    final key = await openWith(t, [
      turn('t1', '已保存的回答', [evidence('e1', 'text')]),
    ]);
    final d = key.currentState!.document!;
    fillWithPlugin(d);
    final before = (d.edit, d.debugUndoDepth, d.cards.length);
    final pin = find.descendant(
      of: find.byKey(const ValueKey('study-pin-answer-t1')),
      matching: find.text('留在画布'),
    );
    await t.tap(pin);
    await t.pumpAndSettle();
    expect((d.edit, d.debugUndoDepth, d.cards.length), before);
    expect(pin, findsOneWidget);
    d.cards.removeLast();
    await t.tap(pin);
    await t.pumpAndSettle();
    expect(d.cards.last.pinnedAnswer, isTrue);
    expect(d.cards.length + d.pluginObjects.length, 2000);
    await fixture.close(t);
  });

  test('markers become numbered links and pinned identities stay bounded', () {
    expect(
      studyEvidenceMarkdown('a [[e:e2]] b [[e:e1]][[e:e7]]', [
        {'id': 'e2'},
        {'id': 'e1'},
      ]),
      'a [1](coursive-evidence:e2) b [2](coursive-evidence:e1)',
    );
    expect(
      studyPlainAnswer('依据 [[e:e1]] 与 [[next:propose_outline]]'),
      '依据  与 ',
    );
    expect(studyPinGeneration('c', 't'), 'canvas-turn:c:t');
    final long = studyPinGeneration('c' * 80, 't' * 40);
    expect(long.length, lessThanOrEqualTo(100));
    expect(long, studyPinGeneration('c' * 80, 't' * 40));
    expect(long, isNot(studyPinGeneration('c' * 80, '${'t' * 39}u')));
  });

  test('answer sources prefer the selected occurrence and retain distinct local evidence', () {
    final chosen = evidence('e1', 'text'), cited = evidence('e2', 'far');
    final saved =
        turn('read', 'answer', [
            cited,
            chosen,
            {...cited, 'status': 'stale'},
            {
              ...chosen,
              'course_source': {'id': 'elsewhere'},
            },
          ])
          ..['chips'] = [
            {'kind': 'card', 'object_id': 'text'},
            {
              'kind': 'passage',
              'anchor': {
                ...chosen['anchor'] as Map,
                'id': 'md-0-0-8',
                'canvasId': '',
              },
            },
          ];
    final sources = studyAnswerSources(saved, canvas().cards, 'lec:fixture');
    expect(sources.map((a) => (a.id, a.objectId, a.end)), [
      ('md-0-0-8', 'text', 8),
      ('object-far', 'far', 8),
      ('object-text', 'text', 0),
    ]);
  });

  test('pinned answers retain local visual and slide evidence', () {
    final photo = evidence(
      'image',
      'far',
      kind: 'visual_observation',
      start: 0,
      end: 0,
      quote: '',
      anchor: {'kind': 'image'},
    );
    final slide = evidence(
      'slide',
      'text',
      anchor: {'kind': 'slide', 'page': 3},
    )..['teaching_ref'] = 'coursive://slide/lecture/3?v=1';
    final saved = turn('read', 'answer', [
      photo,
      slide,
      {
        ...photo,
        'course_source': {'id': 'another-course'},
      },
      {...slide, 'status': 'stale'},
    ]);
    final sources = studyAnswerSources(saved, canvas().cards, 'lec:fixture');
    expect(sources.map((a) => (a.objectId, a.kind, a.page)), [
      ('text', 'slide', 3),
      ('far', 'image', 0),
    ]);
  });

  testWidgets(
    'hover leaves Markdown in place, following scrolls and the visible return restores it',
    (t) async {
      final doc = canvas();
      final card = doc.cards.first..format = 'markdown';
      card.text = List.generate(60, (i) => '**进程** 第 $i 节').join('\n\n');
      final at = card.text.lastIndexOf('进程');
      final e = evidence('e1', card.id, start: at, end: at + 2, quote: '进程');
      final key = await openWith(t, [
        turn('read', '具体见 [[e:e1]]', [e]),
      ], doc: doc);
      final scroll = t
          .widget<SingleChildScrollView>(
            find.byKey(
              const PageStorageKey<String>('study-reader/text'),
              skipOffstage: false,
            ),
          )
          .controller!
          .position;
      scroll.jumpTo(82);
      final camera = key.currentState!.document!.camera;
      final pointer = await t.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: Offset.zero);
      await pointer.moveTo(t.getCenter(marks().first));
      await t.pumpAndSettle();
      expect(scroll.pixels, 82);
      await t.tap(marks().first, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(scroll.pixels, greaterThan(82));
      await t.tap(find.text('返回上一视图'));
      await t.pumpAndSettle();
      expect(scroll.pixels, 82);
      expect(key.currentState!.document!.camera, camera);
      expect(find.text('返回上一视图'), findsNothing);
      await pointer.removePointer();
      await fixture.close(t);
    },
  );

  for (final failure in [false, true]) {
    testWidgets('canvas reconnects and catches missed changes after SSE failure=$failure', (t) async {
      final doc = canvas();
      final api = InterruptedCanvasApi(doc.json());
      final key = await openWith(t, [], doc: doc, api: api);
      final camera = key.currentState!.document!.camera;
      final zoom = key.currentState!.document!.zoom;
      expect(api.connections, 1);
      if (failure) api.first.addError(StateError('interrupted'));
      await api.first.close();
      await t.pump();
      api.doc = (StudyDocument.fromJson(api.doc)..baseHash = 'while-offline').json();
      await t.pump(const Duration(milliseconds: 650));
      await t.pumpAndSettle();
      expect(api.connections, 2);
      expect(key.currentState!.document!.baseHash, 'while-offline');
      api.doc = (StudyDocument.fromJson(api.doc)..baseHash = 'after-reconnect').json();
      api.syncEvents.add({
        'type': 'canvas_changed',
        'data': {
          'reason': 'sync',
          'canvasIds': [key.currentState!.widget.canvasId],
        },
      });
      await t.pumpAndSettle();
      expect(key.currentState!.document!.baseHash, 'after-reconnect');
      expect(key.currentState!.document!.camera, camera);
      expect(key.currentState!.document!.zoom, zoom);
      await api.syncEvents.close();
      await t.pump();
      await fixture.close(t);
      await t.pump(const Duration(seconds: 2));
      expect(api.connections, 2);
    });
  }

  testWidgets(
    'targeted refresh retains the reader and only applies its own canvas', (t) async {
      final doc = canvas();
      final api = fixture.FixtureApi(doc.json());
      final key = await openWith(t, [], doc: doc, api: api);
      final local = key.currentState!.document!;
      final camera = local.camera;
      final zoom = local.zoom;
      final replacement = StudyDocument.fromJson(api.doc)..baseHash = 'updated';
      api.doc = replacement.json();
      void notify(String id) => api.syncEvents.add({
        'type': 'canvas_changed',
        'data': {'reason':'sync','canvasIds':[id]},
      });
      notify('elsewhere');
      await t.pumpAndSettle();
      expect(key.currentState!.document, same(local));
      notify(key.currentState!.widget.canvasId);
      await t.pumpAndSettle();
      final updated = key.currentState!.document!;
      expect(updated.baseHash, 'updated');
      expect(updated.camera, camera);
      expect(updated.zoom, zoom);
      await fixture.close(t);
    },
  );
  testWidgets(
    'document replacement discards prior navigation and card scroll positions',
    (t) async {
      final doc = canvas();
      final card = doc.cards.first..format = 'markdown';
      card.text = List.generate(60, (i) => '第 $i 段讲义').join('\n\n');
      final api = fixture.FixtureApi(doc.json());
      final cite = evidence('e1', card.id, end: 1, quote: '第');
      final key = await openWith(
        t,
        [
          turn('read', '[[e:e1]]', [cite]),
        ],
        doc: doc,
        api: api,
      );
      ScrollController scroll() => t
          .widget<SingleChildScrollView>(
            find.byKey(
              const PageStorageKey<String>('study-reader/text'),
              skipOffstage: false,
            ),
          )
          .controller!;
      scroll().jumpTo(90);
      await t.tap(marks().first, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.text('返回上一视图'), findsOneWidget);
      final oldController = scroll();
      final replacement = StudyDocument.fromJson(api.doc)
        ..baseHash = 'new-document';
      api.doc = replacement.json();
      api.syncEvents.add({
        'type': 'sync_done',
        'data': {'downloaded': 1},
      });
      await t.pumpAndSettle();
      expect(key.currentState!.document!.baseHash, 'new-document');
      expect(find.text('返回上一视图'), findsNothing);
      expect(scroll(), isNot(same(oldController)));
      expect(scroll().offset, 0);
      await fixture.close(t);
    },
  );

  testWidgets(
    'hover previews without moving; a click centers the source and Esc returns',
    (t) async {
      final key = await openWith(t, [
        turn('t1', '命中更快 [[e:e1]]，远处也提到 [[e:e2]][[e:e9]]。', [
          evidence('e1', 'text'),
          evidence('e2', 'far', end: 4, quote: 'Far '),
        ]),
      ]);
      final s = key.currentState!, d = s.document!;
      expect(marks(), findsNWidgets(2));
      expect(find.text('依据 2 段原文'), findsOneWidget);
      final camera = d.camera, zoom = d.zoom, undo = d.canUndo;
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(1, 1));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(t.getCenter(marks().first));
      await t.pumpAndSettle();
      expect(find.text(passage), findsOneWidget, reason: 'preview quotes it');
      expect(d.camera, camera);
      expect(d.zoom, zoom);
      await mouse.moveTo(const Offset(1, 1));
      await t.pumpAndSettle();
      expect(find.text(passage), findsNothing);

      await t.tap(marks().at(1), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.text('返回原处'), findsNothing);
      final far = d.cards.firstWhere((c) => c.id == 'far').rect;
      final shown = Rect.fromPoints(
        far.topLeft * d.zoom + d.camera,
        far.bottomRight * d.zoom + d.camera,
      );
      expect(shown.left, greaterThanOrEqualTo(0));
      expect(shown.top, greaterThanOrEqualTo(0));
      expect(
        shown.right,
        lessThanOrEqualTo(1600),
        reason: 'the complete source is on screen',
      );
      expect(d.canUndo, undo, reason: 'following a citation is not an edit');

      expect(s.handleKey(escape), isTrue);
      await t.pumpAndSettle();
      expect(d.camera, camera);
      expect(d.zoom, zoom);
      expect(find.byKey(const ValueKey('study-return')), findsNothing);
      expect(marks(), findsNWidgets(2));
      expect(
        s.handleKey(escape),
        isTrue,
        reason: 'close the archived conversation reader',
      );
      await t.pumpAndSettle();
      expect(s.handleKey(escape), isFalse);
      await fixture.close(t);
    },
  );

  testWidgets('on a phone the preview stays on screen', (t) async {
    await openWith(t, [
      turn('t1', '命中更快 [[e:e1]]。', [evidence('e1', 'text')]),
    ]);
    t.view.physicalSize = const Size(412, 900);
    await t.pumpAndSettle();
    // A touch pins the preview.
    await t.tap(marks().first, kind: PointerDeviceKind.touch);
    await t.pumpAndSettle();
    final quote = t.getRect(find.text(passage));
    expect(quote.left, greaterThanOrEqualTo(12));
    expect(quote.right, lessThanOrEqualTo(412 - 12));
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });

  testWidgets('pointer input stops a flight where it is', (t) async {
    final key = await openWith(t, [
      turn('t1', '远处 [[e:e2]]', [evidence('e2', 'far', end: 4, quote: 'Far ')]),
    ]);
    final d = key.currentState!.document!;
    await t.tap(marks().first, kind: PointerDeviceKind.mouse);
    await t.pump(const Duration(milliseconds: 120));
    await t.tapAt(const Offset(700, 1000), kind: PointerDeviceKind.touch);
    final stopped = d.camera;
    await t.pumpAndSettle();
    expect(d.camera, stopped);
    await fixture.close(t);
  });

  testWidgets('stale and forged citations push nothing', (t) async {
    final key = await openWith(t, [
      turn('t1', '原文 [[e:e1]]', [evidence('e1', 'text')]),
    ]);
    final d = key.currentState!.document!;
    d.checkpoint();
    d.cards.firstWhere((c) => c.id == 'text').text = '改过的原文';
    d.changed();
    await t.pumpAndSettle();
    expect(find.textContaining('1 处已失效'), findsOneWidget);
    final camera = d.camera;
    await t.tap(marks().first, kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(find.text('来源已失效：原文已修改或删除'), findsOneWidget);
    expect(find.byKey(const ValueKey('study-return')), findsNothing);
    expect(d.camera, camera);
    await fixture.close(t);
  });

  testWidgets(
    'a PDF page turned by a citation is reading state and turns back',
    (t) async {
      final doc = canvas()
        ..cards.add(
          StudyCard(
            id: 'pdf',
            type: 'pdfdoc',
            layer: 'main',
            rect: const Rect.fromLTWH(1200, 150, 400, 600),
            source: 'deck.pdf',
            page: 1,
            pageCount: 3,
            text: 'Page one',
          ),
        );
      final key = await openWith(t, [
        turn('t1', '第二页 [[e:e1]]', [
          evidence('e1', 'pdf', anchor: {'kind': 'pdf', 'page': 2}),
        ]),
      ], api: PagedApi(doc.json()));
      final s = key.currentState!, d = s.document!;
      final pdf = d.cards.firstWhere((c) => c.id == 'pdf');
      final undo = d.canUndo;
      await t.runAsync(() async {
        await t.tap(marks().first, kind: PointerDeviceKind.mouse);
        for (var i = 0; i < 10; i++) {
          await t.pump();
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await t.pumpAndSettle();
      expect(pdf.page, 2);
      expect(pdf.text, pageText);
      expect(d.canUndo, undo);
      expect(s.returnFromSource(), isTrue);
      await t.pumpAndSettle();
      expect(pdf.page, 1);
      expect(pdf.text, 'Page one');
      await fixture.close(t);
    },
  );

  testWidgets(
    'a transcript citation seeks and pauses, and the return restores time',
    (t) async {
      final doc = canvas()
        ..cards.add(
          StudyCard(
            id: 'lecture',
            type: 'lecture',
            layer: 'main',
            rect: const Rect.fromLTWH(1200, 150, 480, 300),
            title: '课程视频',
          ),
        );
      final player = SeekPlayer();
      final key = await openWith(
        t,
        [
          turn('t1', '老师讲过 [[e:e1]]', [
            {
              'id': 'e1',
              'source_id': 'lecture-video',
              'kind': 'timestamped_transcript',
              'status': 'verified',
              'label': '课堂',
              'anchor': {
                'id': 'lecture-video',
                'canvasId': 'lec:fixture',
                'objectId': 'lecture',
                'kind': 'video',
                'time_start_ms': 512000,
                'time_end_ms': 515000,
                'quote': '缓存失效时需要读取主存',
              },
            },
          ]),
        ],
        doc: doc,
        player: player,
      );
      expect(find.text('依据 1 句讲解'), findsOneWidget);
      await t.tap(marks().first, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(player.seeks, [512000]);
      expect(player.fake.paused, isTrue);
      expect(key.currentState!.handleKey(escape), isTrue);
      await t.pumpAndSettle();
      expect(player.seeks, [512000, 530000]);
      await fixture.close(t);
    },
  );

  testWidgets(
    'identical answers pin separately, stay linked when edited and can pin again',
    (t) async {
      final cited = [evidence('e1', 'text')];
      final key = await openWith(t, [
        turn('t1', '同样的回答 [[e:e1]]', cited),
        turn('t2', '同样的回答 [[e:e1]]', cited),
      ]);
      final d = key.currentState!.document!;
      final source = d.cardById('text')!.visualBounds;
      for (final left in [source.right + 24, source.left - 424]) {
        d.cards.add(
          StudyCard(
            id: 'neighbor-$left',
            type: 'text',
            layer: 'main',
            rect: Rect.fromLTWH(left, source.top, 400, 3400),
          ),
        );
      }
      expect(find.text('留在画布'), findsNWidgets(2));
      await t.tap(
        find.descendant(
          of: find.byKey(const ValueKey('study-pin-answer-t1')),
          matching: find.text('留在画布'),
        ),
      );
      await t.pumpAndSettle();
      final pinned = d.cards.last;
      expect(pinned.generation, 'canvas-turn:chat:t1');
      expect(pinned.text, '同样的回答');
      expect(pinned.sources.single.objectId, 'text');
      for (final other in d.cards.where((c) => c != pinned && c.onCanvas)) {
        expect(
          pinned.visualBounds.overlaps(other.visualBounds),
          isFalse,
          reason: other.id,
        );
      }
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      expect(find.text('留在画布'), findsOneWidget, reason: 't2 is its own answer');
      pinned.text = '我改写了它';
      d.changed();
      await t.pumpAndSettle();
      expect(find.text('已在画布 · 查看'), findsOneWidget);
      d.checkpoint();
      d.cards.remove(pinned);
      d.changed();
      await t.pumpAndSettle();
      expect(find.text('留在画布'), findsNWidgets(2));
      await fixture.close(t);
    },
  );
}
