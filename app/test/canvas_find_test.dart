import 'dart:async';

import 'package:coursive/features/study_canvas/canvas_card_search.dart';
import 'package:coursive/features/study_canvas/canvas_search_panel.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet, stroke;

final _search = find.byKey(const ValueKey('canvas-command-search'));
final _surface = find.byKey(const ValueKey('study-input'));

Future<void> _palette(WidgetTester t, {bool findCard = false}) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (!findCard) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(
    findCard ? LogicalKeyboardKey.keyF : LogicalKeyboardKey.keyP,
  );
  if (!findCard) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pumpAndSettle();
  expect(_search, findsOneWidget);
}

class _SlowCanvasApi extends fixture.FixtureApi {
  _SlowCanvasApi(super.doc);
  final response = Completer<List<Map>>();
  @override
  Future<dynamic> listCanvases({
    String? packId,
    String? query,
    int? limit,
    int? offset,
  }) => response.future;
}

void main() {
  testWidgets(
    'a remote canvas response never changes the highlighted local destination',
    (t) async {
      final source = sheet()
        ..cards.addAll([
          for (final i in [1, 2])
            StudyCard(
              id: 'target$i',
              layer: 'main',
              type: 'text',
              title: 'identical titles',
              rect: Rect.fromLTWH(6000.0 * i, 200, 300, 180),
            ),
        ]);
      addTearDown(source.dispose);
      final api = _SlowCanvasApi(source.json());
      final key = await fixture.open(t, api, notebook: true);
      await _palette(t);
      await t.enterText(_search, 'identical');
      await t.pump(const Duration(milliseconds: 220));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      api.response.complete([
        {'id': 'remote', 'title': 'identical titles'},
      ]);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('canvas/jump-remote')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      final doc = key.currentState!.document!;
      final area = Offset.zero & t.getSize(_surface);
      expect(
        area.contains(
          doc.camera + doc.cardById('target1')!.rect.center * doc.zoom,
        ),
        isTrue,
      );
      expect(
        area.contains(
          doc.camera + doc.cardById('target2')!.rect.center * doc.zoom,
        ),
        isFalse,
      );
      await fixture.close(t);
    },
  );

  test(
    'mixed-language matches cross a cached prefix and follow answer edits',
    () {
      final doc = sheet();
      addTearDown(doc.dispose);
      final text = 'Opening${' ' * 117}eUleR 第 11 讲${' ' * 600}End №22';
      final card = StudyCard(
        id: 'p',
        type: 'knowledge',
        layer: 'main',
        title: '证明',
        blocks: [StudyBlock(type: 'paragraph', text: text)],
        rect: const Rect.fromLTWH(0, 0, 300, 240),
      );
      doc.cards.add(card);
      final search = CanvasCardSearch(doc, (c) => c.title);
      expect(search.find('opening').single.id, 'p');
      expect(search.find('Euler 第 12 讲'), isEmpty);
      expect(search.find('Euler 第 11 讲').single.snippet, contains('eUleR'));
      expect(search.find('END №22').single.snippet, contains('End'));
      card.blocks.first.text = 'Changed';
      doc.changed();
      expect(search.find('opening'), isEmpty);
      expect(search.find('changed').single.id, 'p');
    },
  );

  for (final rotate in [false, true]) {
    testWidgets(
      'search centers after the soft keyboard closes (rotate: $rotate)',
      (t) async {
        final source = sheet()
          ..cards.add(
            StudyCard(
              id: 'far',
              type: 'text',
              layer: 'main',
              title: '目标页',
              rect: const Rect.fromLTWH(5200, 3200, 360, 215),
            ),
          );
        addTearDown(source.dispose);
        final key = await fixture.open(
          t,
          fixture.FixtureApi(source.json()),
          notebook: true,
        );
        t.view.physicalSize = rotate
            ? const Size(390, 844)
            : const Size(844, 390);
        await t.pumpAndSettle();
        await _palette(t, findCard: true);
        if (rotate) t.view.physicalSize = const Size(844, 390);
        t.view.viewInsets = const FakeViewPadding(bottom: 260);
        await t.enterText(_search, '目标');
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(CanvasSearchResult, '目标页'));
        await t.pumpAndSettle();
        expect(_search, findsNothing);
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        final d = key.currentState!.document!;
        final visible = Offset.zero & t.getSize(_surface);
        final at = d.camera + d.cards.single.rect.center * d.zoom;
        expect(visible.contains(at), isTrue, reason: '$at outside $visible');
        expect(d.zoom, greaterThan(.35));
        expect(d.canUndo, isFalse);
        await fixture.close(t);
      },
    );
  }

  testWidgets(
    'a phone can find an offscreen card without a hardware keyboard',
    (t) async {
      final source = sheet()
        ..cards.add(
          StudyCard(
            id: 'phone',
            type: 'text',
            layer: 'main',
            title: '远处的证明',
            rect: const Rect.fromLTWH(4200, 3500, 360, 260),
          ),
        );
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      t.view.physicalSize = const Size(390, 844);
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      final findCards = find.text('查找卡片标题或正文');
      expect(findCards.hitTestable(), findsOneWidget);
      await t.tap(findCards);
      await t.pumpAndSettle();
      t.view.viewInsets = const FakeViewPadding(bottom: 315);
      await t.enterText(_search, '证明');
      await t.pumpAndSettle();
      final hit = find.widgetWithText(CanvasSearchResult, '远处的证明');
      expect(hit.hitTestable(), findsOneWidget);
      await t.tap(hit);
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(_search, findsNothing);
      final d = key.currentState!.document!;
      final visible = Offset.zero & t.getSize(_surface);
      expect(
        visible.contains(d.camera + d.cards.single.rect.center * d.zoom),
        isTrue,
      );
      expect(d.canUndo, isFalse);
      await fixture.close(t);
    },
  );

  testWidgets(
    'a covered search result is temporarily visible and draggable without restacking the document',
    (t) async {
      const rect = Rect.fromLTWH(220, 280, 390, 265);
      final source = sheet()
        ..cards.addAll([
          for (final id in ['lower', 'upper'])
            StudyCard(
              id: id,
              type: 'text',
              layer: 'main',
              title: id,
              text: id,
              rect: rect,
            ),
        ]);
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      Future<void> visit() async {
        await _palette(t, findCard: true);
        await t.enterText(_search, 'lower');
        await t.pumpAndSettle();
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pumpAndSettle();
      }

      Key? topCard() => find
          .byWidgetPredicate(
            (w) =>
                w.key == const ValueKey('study-card/lower') ||
                w.key == const ValueKey('study-card/upper'),
          )
          .evaluate()
          .last
          .widget
          .key;
      expect(topCard(), const ValueKey('study-card/upper'));
      await visit();
      expect(topCard(), const ValueKey('study-card/lower'));
      expect(d.cards.map((c) => c.id), ['lower', 'upper']);
      expect(d.canUndo, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await t.pumpAndSettle();
      expect(topCard(), const ValueKey('study-card/upper'));
      await visit();
      final point =
          t.getTopLeft(_surface) +
          d.camera +
          (rect.topLeft + const Offset(88, 12)) * d.zoom;
      final g = await t.startGesture(point, kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(122, 0));
      await g.up();
      await t.pumpAndSettle();
      expect(d.cards.first.rect.left, greaterThan(rect.left + 50));
      expect(d.cards.last.rect, rect);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      await t.pumpAndSettle();
      await t.tapAt(
        t.getTopLeft(_surface) + const Offset(200, 300),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      expect(topCard(), const ValueKey('study-card/upper'));
      await fixture.close(t);
    },
  );

  testWidgets('landscape soft keyboard leaves no-match feedback reachable', (
    t,
  ) async {
    final source = sheet();
    addTearDown(source.dispose);
    await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
    t.view.physicalSize = const Size(844, 390);
    await t.pumpAndSettle();
    await _palette(t, findCard: true);
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    await t.enterText(_search, 'missing');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(_search.hitTestable(), findsOneWidget);
    expect(find.byTooltip('清除').hitTestable(), findsOneWidget);
    await t.tap(find.byTooltip('清除'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(_search).controller!.text, isEmpty);
    await t.tap(find.byTooltip('关闭').hitTestable().first);
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(_search, findsNothing);
    await fixture.close(t);
  });

  test('duplicate titles stay distinct, heading hits lead and excerpts remain bounded', () {
    final d = sheet();
    addTearDown(d.dispose);
    final text = '课堂推导 ' * 2000;
    for (final id in ['first', 'second', 'detail']) {
      d.cards.add(
        StudyCard(
          id: id,
          type: 'text',
          layer: 'main',
          title: id == 'detail' ? '附录' : '习题 [8]',
          text: '$text🧭证据 [8] · 第三章',
          rect: const Rect.fromLTWH(20, 20, 250, 230),
        ),
      );
    }
    final search = CanvasCardSearch(d, (c) => c.title);
    final results = search.find('[8]');
    expect(results.map((h) => h.id), ['second', 'first', 'detail']);
    expect(results.last.snippet, contains('🧭证据 [8]'));
    expect(results.last.snippet.length, lessThan(100));
    expect(search.find('a.*'), isEmpty);
    d.cards.last.text = 'Euler';
    expect(search.find('euler').single.id, 'detail');
    d.cards.last.text = 'Fourier';
    expect(search.find('euler'), isEmpty);
    expect(search.find('FOURIER').single.id, 'detail');
    d.layers.single.visible = false;
    expect(search.find('FOURIER'), isEmpty);
  });

  testWidgets(
    'palette wraps visibly on short screens and accepts a typed shortcut',
    (t) async {
      final source = sheet();
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      t.view.physicalSize = const Size(860, 340);
      await t.pumpAndSettle();
      await _palette(t);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      // Skip the four disabled transfer commands when no card is selected.
      final last = find.byKey(const ValueKey('canvas/export'));
      expect(last.hitTestable(), findsOneWidget);
      expect(t.widget<CanvasSearchResult>(last).selected, isTrue);
      await t.enterText(_search, '移动到');
      await t.pumpAndSettle();
      final disabled = find.byKey(const ValueKey('canvas/move-to'));
      expect(t.widget<CanvasSearchResult>(disabled).selected, isFalse);
      expect(t.widget<CanvasSearchResult>(disabled).row.detail, isNotEmpty);
      await t.enterText(_search, 'shift+1');
      await t.pumpAndSettle();
      expect(
        find.widgetWithText(CanvasSearchResult, '显示全部材料').hitTestable(),
        findsOneWidget,
      );
      await t.enterText(_search, '-');
      await t.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('canvas/zoom-out')).hitTestable(),
        findsOneWidget,
      );
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(d.zoom, closeTo(1 / 1.2, .00001));
      await _palette(t);
      await t.enterText(_search, '+');
      await t.pumpAndSettle();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(d.zoom, closeTo(1, .00001));
      expect(d.canUndo, isFalse);
      await fixture.close(t);
    },
  );

  testWidgets(
    'find locates offscreen notes, skips hidden layers and preserves the way back',
    (t) async {
      final source = sheet()
        ..layers.add(StudyLayer('private', '隐藏', visible: false))
        ..cards.addAll([
          for (var i = 0; i < 60; i++)
            StudyCard(
              id: 'c$i',
              type: 'text',
              title: '讲义 $i',
              layer: 'main',
              text: i == 58 ? '这是推导中的 Euler[1] 恒等式' : '例题',
              rect: Rect.fromLTWH(2400.0 + i * 510, 4300, 400, 270),
            ),
          StudyCard(
            id: 'hidden',
            type: 'text',
            title: 'Euler[1] 答案',
            layer: 'private',
            rect: const Rect.fromLTWH(200, 300, 350, 200),
          ),
          StudyCard(
            id: 'other',
            type: 'conversation',
            title: 'Euler[1] 对话',
            layer: 'main',
            rect: const Rect.fromLTWH(800, 300, 350, 200),
          ),
        ]);
      source.cards[58].rotation = .31;
      source.cards[59].headerTitle = '坐标变换';
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final before = (d.camera, d.zoom, d.edit);
      await _palette(t, findCard: true);
      await t.enterText(_search, 'euler[1]');
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(CanvasSearchResult),
        ),
        findsOneWidget,
      );
      expect(find.text('讲义 58'), findsOneWidget);
      expect(find.textContaining('恒等式'), findsOneWidget);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      final bounds = Offset.zero & t.getSize(_surface);
      for (final p in d.cardById('c58')!.corners) {
        expect(bounds.contains(d.camera + p * d.zoom), isTrue);
      }
      await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await t.pumpAndSettle();
      expect((d.camera, d.zoom, d.edit), before);
      await _palette(t);
      await t.enterText(_search, '坐标变换');
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(CanvasSearchResult, '坐标变换'));
      await t.pumpAndSettle();
      expect(
        bounds.contains(d.camera + d.cardById('c59')!.rect.center * d.zoom),
        isTrue,
      );
      expect(d.canUndo, isFalse);
      await fixture.close(t);
    },
  );

  testWidgets(
    'palette filters and consumes editing keys, fits ink-only notes',
    (t) async {
      final doc = sheet()..strokes.add(stroke('solo', y: 2400));
      final key = await fixture.open(
        t,
        fixture.FixtureApi(doc.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyP);
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      final search = find.byKey(const ValueKey('canvas-command-search'));
      expect(search, findsOneWidget);
      await t.enterText(search, '全部');
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(d.camera, Offset.zero);
      await t.tap(find.text('显示全部材料').last);
      await t.pumpAndSettle();
      final view =
          Offset.zero & t.getSize(find.byKey(const ValueKey('study-input')));
      expect(
        view.contains(d.strokes.first.bounds.center * d.zoom + d.camera),
        true,
      );
      expect(d.canUndo, false);
      await fixture.close(t);
      doc.dispose();
    },
  );
}
