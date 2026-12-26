import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

void main() {
  test('gesture names and stroke IDs can overlap', () async {
    final d = sheet();
    addTearDown(d.dispose);
    final left = stroke('shared', y: 100, gesture: 'first');
    final middle = stroke('first', y: 200);
    final right = stroke('last', y: 300, gesture: 'shared');
    d.strokes.addAll([left, middle, right]);
    final original = d.json();
    const lasso = [
      Offset(290, 90), Offset(510, 90),
      Offset(510, 110), Offset(290, 110),
    ];
    expect(d.strokesInPolygon(lasso).toList(), ['shared', 'first']);
    d.beginErase();
    expect(
      d.eraseWhole(const Offset(400, 288), const Offset(400, 312), 2),
      isTrue,
    );
    d.finishErase(cancel: false);
    expect(d.strokes, [left, middle]);
    await d.undo();
    expect(d.json(), original);
    d.redo();
    expect(d.strokes, [left, middle]);
    await d.undo();

    d.beginErase();
    expect(d.erase(const Offset(400, 188), const Offset(400, 212), 2), isTrue);
    expect(d.strokeById('first'), isNull);
    expect(
      d.strokesInPolygon(lasso).toList(),
      d.strokes.take(3).map((s) => s.id),
    );
    expect(d.eraseLasso(lasso), isTrue);
    expect(d.strokes, [right]);
    d.finishErase(cancel: true);
    expect(d.json(), original);
    expect(d.strokesInPolygon(lasso).toList(), ['shared', 'first']);
    expect(d.canUndo, isFalse);
  });

  test('stacked cuts keep paint order, intervening marks and journal slots', () async {
    final d = sheet();
    final thick = stroke('thick');
    addTearDown(d.dispose);
    d.strokes.addAll([
      for (var i = 0; i < 63; i++) stroke('prefix$i', y: 100),
      stroke('thin'),
      thick.withPoints(thick.points, width: 18),
      stroke('gap', y: 510),
      for (var i = 0; i < 70; i++) stroke('s$i'),
      stroke('end', y: 510),
    ]);
    final before = d.json(), original = d.strokes.toList();
    for (final cancel in [true, false]) {
      d.beginErase();
      expect(d.erase(const Offset(400, 330), const Offset(400, 370), 3), isTrue);
      final pieces = d.strokes.skip(63).toList();
      expect(pieces.take(4).map((s) => s.gesture), ['thin', 'thin', 'thick', 'thick']);
      expect(pieces[0].points.last.p.dx, greaterThan(pieces[2].points.last.p.dx));
      expect(pieces[4], same(original[65]));
      expect(pieces.skip(5).take(140).map((s) => s.gesture),
          [for (var i = 0; i < 70; i++) ...['s$i', 's$i']]);
      expect(d.strokeSlot('end'), 208);
      expect(d.json(), before);
      expect(d.eraseWhole(const Offset(320, 330), const Offset(320, 370), 3), isTrue);
      expect(d.strokes.skip(63), [original[65], original.last]);
      expect(d.json(), before);
      d.finishErase(cancel: cancel);
      if (!cancel) await d.undo();
      expect(d.strokes, original);
      expect(d.json(), before);
      expect(d.canUndo, isFalse);
    }
    d.redo();
    expect(d.strokeSlot('gap'), 63);
    expect(d.strokeSlot('end'), 64);
    expect(d.inkIn(const Rect.fromLTWH(290, 310, 220, 80)), isEmpty);
    expect(d.inkPointCount, original.first.points.length * 65);
  });

  test(
    'trimming one endpoint keeps the original slot across cancel and undo',
    () async {
      final doc = sheet();
      addTearDown(doc.dispose);
      doc.strokes.addAll([
        for (var i = 0; i < 130; i++) stroke('s$i', y: 10.0 * i),
      ]);
      final original = doc.strokes[63], next = doc.strokes[64];
      final before = doc.json();
      const tip = Offset(300, 630);
      for (final cancel in [true, false]) {
        doc.beginErase();
        expect(doc.erase(tip, const Offset(318, 630), 2), isTrue);
        final trimmed = doc.strokes[63];
        expect(trimmed.points.first.p.dx, greaterThan(318));
        expect(doc.strokes.length, 130);
        expect(doc.strokeSlot('s63'), -1);
        expect(doc.strokeSlot(trimmed.id), 63);
        expect(doc.strokes[64], same(next));
        expect(doc.inkIn(Rect.fromCircle(center: tip, radius: 2)), isEmpty);
        expect(doc.json(), before);
        doc.finishErase(cancel: cancel);
        if (!cancel) await doc.undo();
        expect(doc.strokes[63], same(original));
        expect(doc.json(), before);
      }
      doc.redo();
      expect(doc.strokes[63].points.first.p.dx, greaterThan(318));
      expect(doc.strokeSlot(next.id), 64);
    },
  );

  test('cuts are provisional, preserve redo on cancellation and never leak to disk', () async {
    final d = sheet()..strokes.add(stroke('a'));
    d.addStroke(stroke('b', y: 510));
    await d.undo();
    final before = d.json(), edit = d.edit;
    final original = d.strokes.single;
    for (final cancel in [true, false]) {
      d.beginErase(prefix: stroke('prefix', y: 560));
      for (final x in [350.0, 405.0, 460.0]) {
        expect(d.erase(Offset(x, 330), Offset(x, 370), 8), true);
        expect(d.json(), before);
        expect(d.edit, edit);
      }
      expect(d.strokes.length, 5);
      d.finishErase(cancel: cancel);
      if (cancel) {
        expect(d.canRedo, true);
        expect(d.strokes.single, same(original));
        expect(d.canUndo, false);
      }
    }
    final after = d.json();
    expect(d.edit, edit + 1);
    expect(d.canRedo, false);
    for (int i = 0; i < 10; i++) {
      await d.undo();
      expect(d.json(), before);
      expect(d.strokeSlot('a'), 0);
      expect(d.canUndo, false);
      d.redo();
      expect(d.json(), after);
      expect(d.strokeSlot('prefix'), 4);
    }
  });

  test(
    'misses add no history, whole gesture and lasso share one transaction',
    () async {
      final d = sheet()
        ..strokes.addAll([
          stroke('a', gesture: 'g'),
          stroke('b', y: 410),
          stroke('c', y: 450, gesture: 'g'),
        ]);
      d.beginErase();
      d.eraseWhole(Offset.zero, Offset.zero, 10);
      d.finishErase(cancel: false);
      expect(d.canUndo, false);
      final before = d.json();
      d.beginErase();
      d.eraseWhole(const Offset(350, 340), const Offset(350, 360), 8);
      expect(d.strokes.single.id, 'b');
      d.eraseLasso(const [
        Offset(300, 390),
        Offset(400, 390),
        Offset(350, 440),
      ]);
      expect(d.strokes, isEmpty);
      d.finishErase(cancel: false);
      expect(d.edit, 1);
      await d.undo();
      expect(d.json(), before);
      d.redo();
      expect(d.inkPointCount, 0);
    },
  );

  testWidgets('system cancellation restores an inverted pen cut without undo', (
    t,
  ) async {
    final api = fixture.FixtureApi((sheet()..strokes.add(stroke('a'))).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final old = d.strokes.single;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final g = await t.startGesture(
      origin + const Offset(400, 350),
      kind: PointerDeviceKind.invertedStylus,
    );
    await t.pump();
    expect(d.strokeSlot('a'), -1);
    await g.cancel();
    await t.pumpAndSettle();
    expect(d.strokes.single, same(old));
    expect(d.edit, 0);
    expect(d.canUndo, false);
    await fixture.close(t);
  });
}
