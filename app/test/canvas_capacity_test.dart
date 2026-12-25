import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_pdf_column.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_pdf.dart' as paper;
import 'support/study_plugins.dart';

StudyCard _card(int n) => StudyCard(
  id: 'text-$n',
  type: 'text',
  layer: 'main',
  title: 'Note $n',
  rect: Rect.fromLTWH(8000.0 + n * 210, 5000, 180, 150),
);

void _fill(StudyDocument d, int total) {
  final count = total - d.pluginObjects.length - d.cards.length;
  final start = d.cards.length;
  d.cards.addAll(List.generate(count, (i) => _card(start + i)));
}

void main() {
  test('an incorrect import count cannot partially replace live or historical slots', () async {
    final d = withObjects([object('plugin')]);
    addTearDown(d.dispose);
    final slot = _card(-1)..generation = 'import-pending';
    d.cards.add(slot);
    _fill(d, 2000);
    d.checkpoint();
    d.changed();
    var placements = 0;
    expect(d.completeImport(slot, 1, (_) {
      placements++;
      return [_card(-2), if (placements == 2) _card(-3)];
    }, transformRect: (card) => card.rect), isFalse);
    expect(placements, 2);
    expect(d.cardById(slot.id), same(slot));
    await d.undo();
    expect(d.cardById(slot.id)!.generation, 'import-pending');
    expect(d.cards.length + d.pluginObjects.length, 2000);
  });

  testWidgets(
    'Alt-drag uses the final slot once and leaves the original and history intact on refusal',
    (t) async {
      final source = withObjects([object('plugin')]);
      addTearDown(source.dispose);
      final card = _card(-1)..rect = const Rect.fromLTWH(540, 220, 300, 200);
      source.cards.add(card);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      _fill(d, 1999);
      final at =
          t.getTopLeft(find.byKey(const ValueKey('study-card/text--1'))) +
          const Offset(74, 15);
      Future<void> duplicate() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        final g = await t.startGesture(at, kind: PointerDeviceKind.mouse);
        await g.moveBy(const Offset(350, 30));
        await t.pump();
        await g.up();
        await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await t.pumpAndSettle();
      }

      await duplicate();
      expect(d.cards, hasLength(1999));
      final copy = d.cards.last;
      expect(copy.rect, isNot(card.rect));
      await duplicate();
      expect(d.cards, hasLength(1999));
      expect(d.cards.last, same(copy));
      expect(d.cardById(card.id)!.rect, card.rect);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.cards.length + d.pluginObjects.length, 1999);
      expect(d.cardById(copy.id), isNull);
      await fixture.close(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  for (final redo in [false, true]) {
    test(
      'a multi-page import cannot overfill the ${redo ? "redo" : "undo"} snapshot',
      () async {
        final d = withObjects([object('plugin')]);
        final slot = _card(-1)..generation = 'import-pending';
        d.cards.add(slot);
        _fill(d, 2000);
        if (redo) {
          final plugins = d.pluginObjects.toList();
          d.pluginObjects = [];
          d.checkpoint();
          d.pluginObjects = plugins;
          d.changed();
          await d.undo();
        } else {
          d.removePluginObject('plugin');
        }
        expect(d.pluginObjects, isEmpty);
        final before = (d.edit, d.debugUndoDepth, d.canRedo);
        final current = d.cardById(slot.id)!;
        var placements = 0;
        expect(
          d.completeImport(current, 2, (c) {
            placements++;
            return [_card(-2), _card(-3)];
          }, transformRect: (card) => card.rect),
          isFalse,
        );
        expect(placements, 0);
        expect((d.edit, d.debugUndoDepth, d.canRedo), before);
        expect(d.cardById(slot.id), same(current));
        if (redo) {
          d.redo();
        } else {
          await d.undo();
        }
        expect(d.pluginObjects, hasLength(1));
        expect(d.cards, hasLength(1999));
        expect(
          d.completeImport(d.cardById(slot.id)!, 1, (_) => [_card(-2)], transformRect: (card) => card.rect),
          isTrue,
        );
        expect(d.cards, hasLength(1999));
      },
    );
  }

  test('PDF expansion checks free slots both before folding and after awaiting a page', () {
    final d = withObjects([object('plugin')]);
    final root = paper.pdf();
    d.cards.add(root);
    _fill(d, 1998);
    expect(() => d.beginPDFColumn(root), throwsFormatException);
    expect(root.collapsed, isFalse);
    expect(d.canUndo, isFalse);

    d.cards.removeLast();
    d.beginPDFColumn(root);
    d.appendPDFPage(root, 1, paper.page(1));
    d.appendPDFPage(root, 3, paper.page(3));
    final last = d.pdfPages(root.id).last;
    final rect = last.rect;
    d.cards.add(_card(-1));
    expect(
      () => d.appendPDFPage(root, 2, paper.page(2)),
      throwsFormatException,
    );
    expect(last.rect, rect);
    expect(d.pdfPages(root.id).map((c) => c.page), [1, 3]);
    d.cards.removeLast();
    d.appendPDFPage(root, 2, paper.page(2));
    expect(d.pdfPages(root.id).map((c) => c.page), [1, 2, 3]);
    expect(d.cards.length + d.pluginObjects.length, 2000);
  });

  testWidgets(
    'text added at capacity stays editable until there is room to save',
    (t) async {
      final api = fixture.FixtureApi(withObjects([object('plugin')]).json());
      final key = await fixture.open(t, api);
      final d = key.currentState!.document!;
      _fill(d, 1999);
      final insert = find.byTooltip('插入文字笔记');
      final field = find.byKey(const ValueKey('study-inline-text'));
      await t.tap(insert);
      await t.pumpAndSettle();
      await t.enterText(field, '最后一张卡片');
      d.cards.add(_card(-1));
      await t.tap(find.byTooltip('保存'));
      await t.pumpAndSettle();
      expect(field, findsOneWidget);
      expect(t.widget<TextField>(field).controller!.text, '最后一张卡片');
      expect(d.cards.length + d.pluginObjects.length, 2000);
      expect(d.canUndo, isFalse);
      d.cards.removeLast();
      await t.tap(find.byTooltip('保存'));
      await t.pumpAndSettle();
      expect(d.cards.last.text, '最后一张卡片');
      expect(d.cards.length + d.pluginObjects.length, 2000);
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
      await t.tap(insert);
      await t.pumpAndSettle();
      expect(field, findsNothing);
      expect(d.debugUndoDepth, 1);
      await fixture.close(t);
    },
  );
}
