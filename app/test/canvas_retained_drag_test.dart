import 'dart:collection';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

class _CountedPoints extends ListBase<InkPoint> {
  int reads = 0;
  @override
  int get length => 100000;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  InkPoint operator [](int index) {
    reads++;
    return InkPoint(
      Offset((index % 1200).toDouble(), (index ~/ 1200).toDouble()),
      .7,
    );
  }

  @override
  void operator []=(int index, InkPoint point) =>
      throw UnsupportedError('immutable');
}

StudyDocument scene(List<InkPoint> points) => sheet()
  ..cards.addAll([
    StudyCard(
      id: 'a',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(180, 180, 400, 260),
      text: 'Retained content',
    ),
    StudyCard(
      id: 'b',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(900, 330, 380, 260),
      text: 'Neighbor',
    ),
  ])
  ..connections.add(StudyConnection('link', 'a', 'b', ''))
  ..strokes.add(
    StudyStroke(
      id: 'ink',
      layer: 'main',
      anchor: 'a',
      points: points,
      color: 0xff333333,
      width: 3,
    ),
  );

void main() {
  testWidgets('card hits follow rotation, translation and cancel', (t) async {
    final source = sheet()
      ..zoom = .25
      ..cards.add(
        StudyCard(
          id: 'a',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(1320, 1450, 880, 340),
        ),
      );
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final card = d.cards.single;
    final face = find.byKey(const ValueKey('study-face/a'));
    RenderBox box() => t.renderObject<RenderBox>(face);
    bool hit(Offset p) {
      final target = box();
      return t.hitTestOnBinding(p).path.any((e) => e.target == target);
    }

    const tip = Offset(700, 132);
    final flat = box().localToGlobal(tip);
    expect(hit(flat), isTrue);
    card.rotation = .68;
    d.changed();
    await t.pumpAndSettle();
    final turned = box().localToGlobal(tip);
    expect(hit(turned), isTrue);
    expect(hit(flat), isFalse);
    final grip = box().localToGlobal(const Offset(330, 35));
    final drag = await t.startGesture(grip, kind: PointerDeviceKind.mouse);
    await t.pump();
    const delta = Offset(320, 60);
    await drag.moveBy(delta);
    await t.pump();
    expect(hit(turned + delta), isTrue);
    expect(hit(turned), isFalse);
    await drag.cancel();
    await t.pumpAndSettle();
    expect(hit(turned), isTrue);
    expect(hit(turned + delta), isFalse);
    await fixture.close(t);
  });

  testWidgets('untitled cards keep their hit area through renaming', (
    t,
  ) async {
    final source = sheet()
      ..zoom = .25
      ..cards.add(
        StudyCard(
          id: 'plain',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(1400, 1150, 700, 600),
        ),
      );
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final face = find.byKey(const ValueKey('study-face/plain'));
    final labels = find.descendant(of: face, matching: find.text('New title'));
    final rect = t.getRect(face);
    expect(rect.size, const Size(175, 150));
    expect(labels, findsNothing);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    await t.tapAt(rect.centerRight - const Offset(4, 0));
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('study-rotation-handle')), findsOneWidget);
    for (final title in ['New title', '']) {
      d.cards.single.headerTitle = title;
      d.changed();
      await t.pumpAndSettle();
      expect(t.getRect(face), rect);
      if (title.isEmpty) {
        expect(labels, findsNothing);
      } else {
        expect(labels, findsOneWidget);
      }
    }
    await fixture.close(t);
  });

  testWidgets(
    'repeated moves keep the selected menu and only change history availability',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi(
          scene([const InkPoint(Offset(200, 230), .8)]).json(),
        ),
      );
      final d = key.currentState!.document!;
      final card = find.byKey(const ValueKey('study-card/a'));
      final menu = find.byKey(const ValueKey('study-card-selection-bar'));
      Offset grip() => t.getTopLeft(card) + const Offset(85, 17);
      IconButton button(IconData icon) => t.widget<IconButton>(
        find
            .ancestor(of: find.byIcon(icon), matching: find.byType(IconButton))
            .first,
      );
      await t.tapAt(grip(), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      final actions = t.widget(menu);
      var undo = button(Icons.undo);
      final redo = button(Icons.redo);
      expect(undo.onPressed, isNull);
      expect(redo.onPressed, isNull);
      for (var i = 0; i < 3; i++) {
        final g = await t.startGesture(grip(), kind: PointerDeviceKind.mouse);
        await g.moveBy(const Offset(25, 5));
        await t.pump();
        expect(menu, findsNothing);
        expect(button(Icons.undo), same(undo));
        await g.up();
        await t.pumpAndSettle();
        expect(t.widget(menu), same(actions));
        expect(button(Icons.redo), same(redo));
        if (i > 0) expect(button(Icons.undo), same(undo));
        undo = button(Icons.undo);
        expect(undo.onPressed, isNotNull);
      }
      expect(d.edit, 3);
      await d.undo();
      await t.pumpAndSettle();
      expect(button(Icons.redo).onPressed, isNotNull);
      await t.tapAt(
        t.getTopLeft(find.byKey(const ValueKey('study-card/b'))) +
            const Offset(70, 15),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      expect(t.widget(menu), isNot(same(actions)));
      await fixture.close(t);
    },
  );

  testWidgets('a grouped drag brings an offstage card back before release', (
    t,
  ) async {
    final source = scene([const InkPoint(Offset(200, 230), .8)]);
    source.cards.last.rect = const Rect.fromLTWH(1230, 185, 315, 245);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final a = find.byKey(const ValueKey('study-card/a'));
    final b = find.byKey(const ValueKey('study-card/b'));
    const grip = Offset(72, 16);
    final start = t.getTopLeft(b);
    await t.tapAt(t.getTopLeft(a) + grip, kind: PointerDeviceKind.mouse);
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.tapAt(start + grip, kind: PointerDeviceKind.mouse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    const shift = Offset(850, 0);
    final pan = await t.startGesture(
      const Offset(300, 610),
      kind: PointerDeviceKind.mouse,
    );
    await pan.moveBy(shift);
    await pan.up();
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(d.camera, shift);
    const offscreen = Rect.fromLTWH(2000, 2000, 250, 250);
    expect(d.inkIn(offscreen), isEmpty);
    expect(d.inkIn(offscreen, include: {'ink'}).single, same(d.strokes.single));
    expect(b, findsNothing);
    final drag = await t.startGesture(
      t.getTopLeft(a) + grip,
      kind: PointerDeviceKind.mouse,
    );
    await t.pump();
    await drag.moveBy(-shift);
    await t.pump();
    expect(b, findsOneWidget);
    expect(t.getTopLeft(b), start);
    expect(d.cards.last.rect.left, 1230);
    await drag.cancel();
    await t.pump();
    expect(d.canUndo, isFalse);
    expect(b, findsNothing);
    await fixture.close(t);
  });
  test('combined transforms project geometry without reading any historical samples', () {
    final points = _CountedPoints(), d = scene(points);
    addTearDown(d.dispose);
    final session = StudyTransformSession(
      d,
      {'a', 'b'},
      {'ink'},
      pivot: const Offset(100, 100),
    );
    addTearDown(session.dispose);
    final before = d.cards.first.rect, original = d.strokes.single;
    points.reads = 0;
    for (int i = 1; i <= 500; i++) {
      session.preview(
        scale: 1 + i * .001,
        angle: i * .001,
        translation: Offset(i * .3, 12),
      );
      expect(
        (session.projectedCard(d.cards.first).rect.center -
                session.project(before.center))
            .distance,
        lessThan(1e-8),
      );
    }
    expect(points.reads, 0);
    expect(session.edgeIds, {'link'});
    expect(d.cards.first.rect, before);
    expect(d.strokes.single, same(original));
    expect(d.canUndo, false);
    final end = session.project(before.center);
    expect(session.commit(), true);
    expect(session.commit(), false);
    expect((d.cards.first.rect.center - end).distance, lessThan(1e-8));
    expect(d.strokes.single.points.length, 100000);
    expect(d.strokes.single.width, 4.5);
    d.undo();
    expect(d.strokes.single, same(original));
    expect(d.cards.first.rect, before);
    expect(d.canUndo, false);
    d.redo();
    expect((d.cards.first.rect.center - end).distance, lessThan(1e-8));
  });

  testWidgets(
    'drag paints the moving frame, retains both bodies and commits once on up',
    (t) async {
      final api = fixture.FixtureApi(
        scene([const InkPoint(Offset(200, 230), .8)]).json(),
      );
      final key = await fixture.open(t, api);
      final d = key.currentState!.document!;
      final card = find.byKey(const ValueKey('study-card/a'));
      final start = t.getTopLeft(card);
      final finder = find.text('Retained content', findRichText: true).first;
      final neighbor = find.text('Neighbor', findRichText: true).first;
      final body = t.widget(finder), other = t.widget(neighbor);
      final tools = find.byKey(const ValueKey('dock-pens'));
      final palette = t.widget(tools);
      final g = await t.startGesture(
        start + const Offset(80, 17),
        kind: PointerDeviceKind.mouse,
      );
      await t.pump();
      final stroke = d.strokes.single, rect = d.cards.first.rect;
      final rotate = find.byKey(const ValueKey('study-rotation-handle'));
      final port = find.byKey(const ValueKey('study-card-link-right'));
      late Widget rotateHit, portHit;
      late Offset rotateAt, portAt;
      for (int i = 1; i <= 48; i++) {
        await g.moveBy(const Offset(3, 2));
        await t.pump();
        final step = Offset(3.0 * i, 2.0 * i);
        expect(t.getTopLeft(card), start + step);
        if (i == 1) {
          rotateHit = t.widget(rotate);
          portHit = t.widget(port);
          rotateAt = t.getCenter(rotate) - step;
          portAt = t.getCenter(port) - step;
        }
        expect(t.widget(rotate), same(rotateHit));
        expect(t.widget(port), same(portHit));
        expect(t.getCenter(rotate), rotateAt + step);
        expect(t.getCenter(port), portAt + step);
        expect(t.widget(finder), same(body));
        expect(t.widget(neighbor), same(other));
        expect(d.strokes.single, same(stroke));
        expect(d.cards.first.rect, rect);
        expect(d.canUndo, false);
      }
      await g.up();
      await t.pump();
      expect(t.widget(finder), same(body));
      expect(t.widget(neighbor), same(other));
      expect(t.widget(tools), same(palette));
      expect(d.edit, 1);
      expect(d.cards.first.rect, rect.shift(const Offset(144, 96)));
      expect(d.strokes.single.points.first.p, const Offset(344, 326));
      expect(api.doc['revision'], 0);
      await d.undo();
      await t.pump();
      expect(d.cards.first.rect, rect);
      expect(d.strokes.single, same(stroke));
      expect(d.canUndo, false);
      await fixture.close(t);
    },
  );
}
