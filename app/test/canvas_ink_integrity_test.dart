import 'dart:math';

import 'package:coursive/features/study_canvas/canvas_arrangement.dart';
import 'package:coursive/features/study_canvas/canvas_ink_gesture.dart';
import 'package:coursive/features/study_canvas/study_arrangement.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyCard _card() => StudyCard(
  id: 'c',
  type: 'text',
  layer: 'main',
  rect: const Rect.fromLTWH(240, 200, 500, 310),
);

StudyStroke _dot(double width, {String anchor = ''}) => StudyStroke(
  id: 'dot',
  layer: 'main',
  width: width,
  tool: 'highlighter',
  color: 0xffffcf14,
  anchor: anchor,
  points: [InkPoint(Offset(anchor.isEmpty ? 920 : 460, 320), .7)],
);

void main() {
  test(
    'equal width respects the largest storable nib and stops there',
    () async {
      final d = sheet()
        ..cards.add(_card())
        ..strokes.add(_dot(22));
      addTearDown(d.dispose);
      final before = d.strokes.single;
      bool enlarge() => arrangeSelection(
        d,
        {'c'},
        Arrangement.equalWidth,
        strokeIds: {'dot'},
      );
      expect(enlarge(), isTrue);
      expect(d.strokes.single.width, 200);
      expect(d.strokes.single.bounds.topLeft, before.bounds.topLeft);
      expect(enlarge(), isFalse);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.strokes.single, same(before));
      d.redo();
      expect(d.strokes.single.width, 200);
    },
  );

  test('missing surfaces retain real pen samples as free ink', () {
    final d = sheet()..cards.add(_card());
    final g = CanvasInkGesture();
    addTearDown(d.dispose);
    addTearDown(g.dispose);
    const first = InkPoint(Offset(450, 350), .8);
    g.begin(
      d,
      first,
      surface: 'c',
      preset: const StudyBrush(),
      size: 3,
      argb: 0xff123456,
      highlighter: false,
    );
    expect(g.stroke(d).anchor, 'c');
    d.cards.clear();
    final stroke = g.stroke(d);
    expect(stroke.anchor, isEmpty);
    expect(stroke.page, 0);
    expect(stroke.points.single, same(first));
  });

  test('save snapshots round only sub-pixel numeric noise at size limits', () {
    final d = sheet()
      ..cards.add(
        _card()
          ..rect = const Rect.fromLTRB(
            0,
            0,
            23.99999999999997,
            100000.00000000001,
          ),
      );
    addTearDown(d.dispose);
    final card = (d.saveSnapshot()['objects'] as List).single;
    expect(card['w'], 24);
    expect(card['h'], 100000);
    d.cards.single.rect = const Rect.fromLTRB(0, 0, 23.8, 100000.1);
    final invalid = (d.json()['objects'] as List).single;
    expect(invalid['w'], 23.8);
    expect(invalid['h'], 100000.1);
  });

  test('a folded card and its annotations share one safe scale', () {
    final d = sheet()
      ..cards.add(
        _card()
          ..expandedH = 50000
          ..collapsed = true,
      )
      ..strokes.add(_dot(18, anchor: 'c'));
    addTearDown(d.dispose);
    final s = StudyTransformSession(d, {'c'}, {}, pivot: Offset.zero)
      ..preview(scale: 20);
    addTearDown(s.dispose);
    expect(s.commit(), isTrue);
    expect(d.cards.single.expandedH, 100000);
    expect(d.strokes.single.width, 36);
    expect(d.cards.single.rect.width, 1000);
  });

  test(
    'seeded scale, translate, rotate and undo stay within save limits',
    () async {
      const seed = int.fromEnvironment('CANVAS_SEED', defaultValue: 120419);
      final random = Random(seed);
      for (var i = 0; i < 400; i++) {
        final attached = random.nextBool();
        final width = [
          .1,
          .2,
          1.7,
          12.3,
          22.0,
          87.0,
          199.9,
          200.0,
        ][random.nextInt(8)];
        final d = sheet()
          ..cards.add(_card())
          ..strokes.add(_dot(width, anchor: attached ? 'c' : ''));
        final pivot = Offset(
          random.nextDouble() * 500,
          random.nextDouble() * 320,
        );
        final s = StudyTransformSession(
          d,
          attached ? {'c'} : {},
          attached ? {} : {'dot'},
          pivot: pivot,
        );
        final scale = pow(10, random.nextDouble() * 6 - 3).toDouble();
        s.preview(
          scale: scale,
          angle: random.nextDouble() * pi,
          translation: const Offset(12, 23),
        );
        final why =
            'seed=$seed step=$i scale=$scale width=$width attached=$attached';
        expect(s.commit(), isTrue, reason: why);
        final payload = d.json();
        final saved = (payload['objects'] as List).single;
        expect(saved['w'], inInclusiveRange(24.0, 100000.0), reason: why);
        expect(saved['h'], inInclusiveRange(24.0, 100000.0), reason: why);
        final copy = StudyDocument.fromJson(payload);
        final nib = copy.strokes.single.width;
        expect(nib, inInclusiveRange(.1, 200.0), reason: why);
        if (attached) {
          final rect = copy.cards.single.rect;
          final again = (copy.json()['objects'] as List).single;
          expect(again['h'], inInclusiveRange(24.0, 100000.0), reason: why);
          expect(again['w'], inInclusiveRange(24.0, 100000.0), reason: why);
          expect(nib / width, closeTo(rect.width / 500, 1e-9), reason: why);
        }
        await d.undo();
        expect(d.strokes.single.width, width, reason: why);
        d.redo();
        expect(d.strokes.single.width, nib, reason: why);
        s.dispose();
        copy.dispose();
        d.dispose();
      }
    },
  );

  testWidgets('a second hand cannot undo the card under a live pen', (t) async {
    final source = sheet();
    addTearDown(source.dispose);
    final key = await fixture.open(
      t,
      fixture.FixtureApi(source.json()),
      notebook: true,
    );
    final d = key.currentState!.document!;
    d.checkpointAppend();
    d.cards.add(_card());
    d.changed();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final at =
        t.getTopLeft(find.byKey(const ValueKey('study-card/c'))) +
        const Offset(130, 130);
    final pen = await t.startGesture(
      at,
      pointer: 91,
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(27, 3));
    await t.pump();
    await t.tap(find.byTooltip('撤销').first);
    await t.pump();
    await pen.up();
    await t.pumpAndSettle();
    final ink = d.strokes.single;
    expect(ink.anchor, 'c');
    expect(d.cardById(ink.anchor), isNotNull);
    expect(d.debugUndoDepth, 2);
    await t.tap(find.byTooltip('撤销').first);
    await t.pumpAndSettle();
    expect(d.strokes, isEmpty);
    expect(d.cards, hasLength(1));
    await d.undo();
    expect(d.cards, isEmpty);
    d.redo();
    d.redo();
    expect(d.cardById(d.strokes.single.anchor), isNotNull);
    await fixture.close(t);
  });
}
