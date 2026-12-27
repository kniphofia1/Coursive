import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/core/models.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_plugins.dart' show fillWithPlugin;

class AnswerApi extends fixture.FixtureApi {
  AnswerApi(super.doc, {this.sources = const []});
  final List<Map<String, dynamic>> sources;
  @override
  Future<dynamic> canvasRun(String id) async => {
    'id': id,
    'state': 'done',
    'answer': 'Model transport fixture answer',
    'context_key': 'scope',
    'operations': [
      {
        'op': 'create',
        'id': 'forbidden',
        'kind': 'note',
        'title': 'Unexpected card',
        'blocks': [
          {'type': 'paragraph', 'text': 'must not apply'},
        ],
        'source_ids': [],
      },
    ],
    'sources': sources,
    'editable_ids': [],
    'trace': [],
  };
}

/// A lecture with three subtitle lines, one chapter and one note.
class ShelfPlayer extends fixture.FixturePlayer {
  @override
  final segments = [
    for (final (i, t) in ['缓存命中更快', '未命中要访问主存', '局部性原理'].indexed)
      Segment({
        'idx': i,
        'start_ms': i * 4000,
        'end_ms': i * 4000 + 3500,
        'text': t,
      }),
  ];
  @override
  final chapters = [
    Chapter({'idx': 0, 'start_ms': 0, 'end_ms': 12000, 'title': '存储层次'}),
  ];

  int? sought;
  @override
  int segmentAt(int ms) => segments.lastIndexWhere((s) => s.startMs <= ms);
  @override
  void seekTo(int ms) => sought = ms;
}

void main() {
  testWidgets('pasting a drawer answer cannot displace the last plugin slot', (t) async {
    final api = AnswerApi(StudyDocument().json());
    final key = await fixture.open(t, api);
    await t.tap(find.byKey(const ValueKey('study-ai-tab')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('drawer-input')), '讲解例题');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    fillWithPlugin(d);
    final before = (d.edit, d.debugUndoDepth, d.cards.length);
    final paste = find.byTooltip('贴到画布');
    await t.tap(paste);
    await t.pumpAndSettle();
    expect((d.edit, d.debugUndoDepth, d.cards.length), before);
    expect(paste, findsOneWidget);
    d.cards.removeLast();
    await t.tap(paste);
    await t.pumpAndSettle();
    expect(d.cards.last.pinnedAnswer, isTrue);
    expect(d.cards.length + d.pluginObjects.length, 2000);
    await fixture.close(t);
  });

  test('note Markdown becomes headings, lists, code and paragraphs', () {
    final blocks = studyBlocksFromMarkdown(
      '# 缓存\n命中率高。\n\n- 时间局部性\n- 空间局部性\n\n1. 查标签\n2. 比较\n\n```c\nint x;\n```',
    );
    expect(blocks.map((b) => b.type), [
      'heading',
      'paragraph',
      'list',
      'steps',
      'code',
    ]);
    expect(blocks[2].items, ['时间局部性', '空间局部性']);
    expect(blocks[4].language, 'c');
    expect(
      studyBlocksFromMarkdown(List.filled(40, '段落').join('\n\n')).length,
      32,
    );
  });

  testWidgets('subtitles drag from the shelf onto the canvas as cited cards', (
    t,
  ) async {
    final api = AnswerApi(StudyDocument().json());
    final player = ShelfPlayer();
    final key = await fixture.open(t, api, player: player);
    await t.tap(find.byKey(const ValueKey('study-open-shelf')));
    await t.pumpAndSettle();
    expect(find.text('存储层次'), findsOneWidget);
    // Tapping a line seeks; ＋ places it in view.
    await t.tap(find.text('未命中要访问主存'));
    expect(player.sought, 4000);
    await t.tap(find.byTooltip('放到画布').at(1));
    await t.pumpAndSettle();
    final cards = key.currentState!.document!.cards;
    final placed = cards.singleWhere((c) => c.type == 'note');
    expect(placed.blocks.single.text, contains('缓存命中更快'));
    expect(placed.sources.single.kind, 'video');
    expect(placed.sources.single.objectId, 'lecture');
    // A chapter drags sideways out of the shelf and lands where it drops.
    final chapter = t.getCenter(find.text('存储层次'));
    final gesture = await t.startGesture(chapter);
    await gesture.moveBy(const Offset(40, 0));
    await t.pump();
    await gesture.moveTo(const Offset(900, 500));
    await t.pump();
    expect(find.byType(CustomPaint), findsWidgets);
    await gesture.up();
    await t.pumpAndSettle();
    final chapterCard = key.currentState!.document!.cards.lastWhere(
      (c) => c.type == 'note',
    );
    expect(chapterCard, isNot(same(placed)));
    expect(chapterCard.blocks.single.text.split('\n'), hasLength(3));
    final d = key.currentState!.document!;
    final world = (const Offset(900, 500) - d.camera) / d.zoom;
    expect((chapterCard.rect.center - world).distance, lessThan(80));
    await t.tap(find.byKey(const ValueKey('study-shelf-threads')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('放到画布').first);
    await t.pumpAndSettle();
    expect(d.cards.where((c) => c.type == 'conversation'), isEmpty);
    expect(find.byKey(const ValueKey('canvas-drawer')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets('notebook and lecture menus offer the same working actions', (
    t,
  ) async {
    final menus = <List<String>>[];
    var created = 0;
    for (final notebook in [false, true]) {
      final api = AnswerApi(StudyDocument().json());
      api.responses['${api.canvasPath('fixture')}/document'] = api.doc;
      await fixture.open(
        t,
        api,
        notebook: notebook,
        onNewCanvas: () => created++,
      );
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      menus.add(
        t
            .widgetList<PopupMenuItem<String>>(
              find.byType(PopupMenuItem<String>),
            )
            .where((item) => item.value != null)
            .map((item) => item.value!.replaceFirst('canvas/', ''))
            .toList(),
      );
      await t.tap(find.text('新建空白画布'));
      await t.pumpAndSettle();
      await fixture.close(t);
    }
    expect(menus.first, [
      'plugins',
      'find',
      'sessions',
      'desk',
      'record',
      'paste',
      'fork',
      'brush',
      'links',
      'export',
      'new-canvas',
    ]);
    expect(menus.last, menus.first);
    expect(created, 2);
  });

  testWidgets(
    'a lecture canvas switches to the video page from the video tools',
    (t) async {
      var classic = 0;
      await fixture.open(
        t,
        AnswerApi(StudyDocument().json()),
        onClassic: () => classic++,
      );
      await t.tap(find.byTooltip('页面与材料'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ListTile, '视频'));
      await t.pumpAndSettle();
      await t.tap(find.text('切换到视频页'));
      await t.pumpAndSettle();
      expect(classic, 1);
    },
  );

  testWidgets(
    'drawer restores complete answers and ignores historical canvas operations',
    (t) async {
      final api = AnswerApi(StudyDocument().json());
      final key = await fixture.open(t, api);
      expect(find.byTooltip('课程资料'), findsNothing);
      await fixture.startShelfConversation(t);
      final input = find.byKey(const ValueKey('drawer-input'));
      for (final question in ['first question', 'second question']) {
        await t.enterText(input, question);
        await t.pump();
        await t.tap(find.byTooltip('发送问题'));
        await t.pumpAndSettle();
      }
      final saved = api.conversations.values.single;
      expect((saved['turns'] as List).map((t) => t['state']), ['done', 'done']);
      expect(key.currentState!.document!.cards, isEmpty);
      saved['turns'][0]['state'] = 'pending';
      saved['turns'][0]['result'] = {
        'operations': [
          {'op': 'create', 'id': 'legacy-card'},
        ],
      };
      await fixture.close(t);
      final reopened = await fixture.open(t, api);
      await t.tap(find.byKey(const ValueKey('drawer-capsule')));
      await t.pumpAndSettle();
      expect(find.text('first question'), findsOneWidget);
      expect(find.text('second question'), findsOneWidget);
      expect(reopened.currentState!.document!.cards, isEmpty);
      await fixture.close(t);
    },
  );
  testWidgets(
    'conversation cards retain drafts while folded and pins only on request',
    (t) async {
      final doc = StudyDocument()
        ..camera = Offset.zero
        ..zoom = 1
        ..cards.add(
          StudyCard(
            id: 'text',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(100, 150, 300, 200),
            text: '课程原文',
          ),
        );
      final api = AnswerApi(
        doc.json(),
        sources: [
          {'kind': 'text', 'objectId': 'text', 'quote': '课程原文'},
        ],
      );
      final key = await fixture.open(t, api);
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, '保留这份草稿');
      await t.tap(find.byTooltip('收起小 C').hitTestable().last);
      await t.pumpAndSettle();
      expect(find.byTooltip('发送问题'), findsNothing);
      final camera = key.currentState!.document!.camera;
      await t.dragFrom(const Offset(1300, 600), const Offset(-100, 40));
      await t.pumpAndSettle();
      expect(
        key.currentState!.document!.camera,
        isNot(camera),
        reason: 'a folded card leaves the canvas available',
      );
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byType(TextField).last).controller!.text,
        '保留这份草稿',
      );
      await t.tap(find.byTooltip('发送问题'));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      expect(d.cards.where((c) => c.type == 'text'), hasLength(1));
      await t.tap(find.byTooltip('贴到画布'));
      await t.pumpAndSettle();
      final pinned = d.cards.last;
      expect(pinned.type, 'text');
      expect(pinned.text, 'Model transport fixture answer');
      expect(pinned.sources.single.objectId, 'text');
      await key.currentState!.flush();
      expect(StudyDocument.fromJson(api.doc).cards.last.text, pinned.text);
      // The answer now leads back to its card instead of pinning a copy.
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      expect(find.byTooltip('贴到画布'), findsOneWidget);
      await t.tap(find.byTooltip('贴到画布'));
      await t.pumpAndSettle();
      expect(d.cards.where((c) => c.type == 'text'), hasLength(2));
      d.undo();
      await t.pumpAndSettle();
      expect(d.cards.any((c) => c.id == pinned.id), false);
      expect(api.conversations.values.single['turns'], hasLength(1));
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('the agent stage fits a phone in dark mode', (t) async {
    final api = AnswerApi(StudyDocument().json());
    await fixture.open(t, api, brightness: Brightness.dark);
    t.view.physicalSize = const Size(400, 800);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const ValueKey('study-ai-tab')));
    await t.pumpAndSettle();
    final send = t.getRect(find.byTooltip('发送问题'));
    expect(send.right, lessThanOrEqualTo(400));
    expect(send.bottom, lessThanOrEqualTo(800));
    await t.enterText(find.byType(TextField).last, 'phone question');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(
      find.textContaining('Model transport fixture answer', findRichText: true),
      findsOneWidget,
    );
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  test('PDF page ink survives persistence', () {
    final d = StudyDocument()
      ..cards.add(
        StudyCard(
          id: 'pdf',
          type: 'pdfdoc',
          layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 600, 800),
          page: 1,
          pageCount: 2,
        ),
      );
    final ink = StudyStroke(
      id: 'ink',
      layer: 'main',
      points: [const InkPoint(Offset(30, 30), .5)],
      color: 0xff000000,
      width: 3,
      anchor: 'pdf',
      page: 1,
    );
    d.strokes.add(ink);
    expect(d.strokeVisible(ink), true);
    d.cards.first.page = 2;
    expect(d.strokeVisible(ink), false);
    expect(d.erase(const Offset(30, 30), const Offset(35, 35), 20), false);
    final reopened = StudyDocument.fromJson(d.json());
    expect(reopened.strokes.first.page, 1);
  });
}
