import 'dart:math' as math;

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyCard _card(String id, Rect bounds) => StudyCard(
  id: id,
  type: 'text',
  layer: 'main',
  text: 'Body $id',
  rect: bounds,
);

void main() {
  test('search stacking is local to a visible viewport and ignored in captures', () {
    const view = Rect.fromLTWH(0, 0, 1200, 840);
    final d = sheet()..cards.addAll([_card('first', view), _card('last', view)]);
    final next = StudyDocument.fromJson(d.json());
    final viewport = StudyViewportCulling();
    addTearDown(d.dispose);
    addTearDown(next.dispose);
    addTearDown(viewport.dispose);
    expect(viewport.layout(view, d), d.cards);
    viewport.revealSearchHit(d, d.cards.first);
    expect(viewport.layout(view, d).last, d.cards.first);
    expect(viewport.cardAt(d, view.center), d.cards.first);
    viewport.capture = view;
    expect(viewport.layout(view, d), d.cards);
    expect(viewport.cardAt(d, view.center), d.cards.last);
    viewport.capture = null;
    expect(viewport.layout(view, d).last, d.cards.first);
    // Hit testing can precede the next layout, including for identical IDs.
    expect(viewport.cardAt(next, view.center), next.cards.last);
    expect(viewport.layout(view, next), next.cards);
    expect(viewport.cardAt(next, view.center), next.cards.last);
  });

  testWidgets('crossing empty space waits for the next reader approach', (
    t,
  ) async {
    final doc = sheet()
      ..cards.add(_card('next', const Rect.fromLTWH(1952, 200, 400, 300)));
    addTearDown(doc.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    final next = find.byKey(const ValueKey('study-card/next'));
    final input = find.byKey(const ValueKey('study-input'));
    expect(t.getSize(input).width, 1600);
    expect(next, findsNothing);
    final finger = await t.startGesture(t.getCenter(input));
    await finger.moveBy(const Offset(-240, 0));
    await t.pump();
    expect(key.currentState!.document!.camera.dx, -240);
    expect(next, findsNothing);
    await finger.moveBy(const Offset(-24, 0));
    await t.pump();
    expect(next, findsOneWidget);
    expect(t.getTopLeft(next).dx - t.getTopRight(input).dx, closeTo(88, .01));
    final body = find.text('Body next', findRichText: true).first;
    final mounted = t.widget(body);
    await finger.moveBy(const Offset(-160, 0));
    await t.pump();
    expect(t.widget(body), same(mounted));
    await finger.up();
    await fixture.close(t);
  });

  for (final zoom in [.5, 1.0, 2.5]) {
    test('empty reader margins extend independently at $zoom', () {
      final doc = sheet()..zoom = zoom;
      addTearDown(doc.dispose);
      final culling = StudyViewportCulling();
      addTearDown(culling.dispose);
      final view = Rect.fromLTWH(0, 0, 1200 / zoom, 900 / zoom);
      Rect box(double x, double y) =>
          Rect.fromLTWH(x / zoom, y / zoom, 160 / zoom, 120 / zoom);
      doc.cards.addAll([
        _card('west', box(-460, 20)),
        _card('north', box(90, -440)),
        _card('east', box(1540, 700)),
        _card('south', box(600, 1260)),
        _card('extra', box(1900, 1300)),
        _card('visible', box(400, 150)),
      ]);
      final mounted = culling.layout(view, doc, retain: {'extra'});
      expect(mounted.map((c) => c.id), ['extra', 'visible']);
      final safe = culling.coverage;
      expect(-safe.left * zoom, closeTo(300 - 96, .001));
      expect(-safe.top * zoom, closeTo(320 - 96, .001));
      expect((safe.right - view.right) * zoom, closeTo(340 - 96, .001));
      expect((safe.bottom - view.bottom) * zoom, closeTo(360 - 96, .001));
      expect(culling.stage.contains(view.center), isTrue);
      final inside = view.shift(Offset(243 / zoom, 263 / zoom));
      culling.cameraMoved(inside, zoom);
      expect(culling.revision.value, 0);
      final next = view.shift(Offset(245 / zoom, 265 / zoom));
      culling.cameraMoved(next, zoom);
      expect(culling.revision.value, 1);
      expect(culling.layout(next, doc).map((c) => c.id), [
        'east',
        'south',
        'visible',
      ]);
    });
  }

  test(
    'rotated bounds, retained cards and replay update the reader margin',
    () async {
      const view = Rect.fromLTWH(0, 0, 1200, 800);
      final culling = StudyViewportCulling();
      addTearDown(culling.dispose);
      final doc = sheet();
      addTearDown(doc.dispose);
      final card = _card('reader', const Rect.fromLTWH(1640, 200, 100, 320));
      doc.cards.add(card);
      expect(culling.layout(view, doc), isEmpty);
      expect(culling.coverage.right, 1488);
      doc.checkpoint();
      card.rotation = math.pi / 2;
      doc.changed();
      expect(culling.layout(view, doc), isEmpty);
      expect(
        culling.coverage.right,
        closeTo(card.visualBounds.left - 96, .001),
      );
      expect(culling.layout(view, doc, retain: {'reader'}), [card]);
      expect(culling.coverage.right, 1488);
      await doc.undo();
      expect(culling.layout(view, doc), isEmpty);
      expect(culling.coverage.right, 1488);
      doc.redo();
      expect(culling.layout(view, doc), isEmpty);
      expect(culling.coverage.right, closeTo(1434, .001));
      doc.layers.firstWhere((layer) => layer.id == 'main').visible = false;
      expect(culling.layout(view, doc), isEmpty);
      expect(culling.coverage.right, 1488);
      culling.reset();
      expect(culling.coverage, Rect.zero);
      final fresh = sheet();
      addTearDown(fresh.dispose);
      expect(culling.layout(view, fresh), isEmpty);
      expect(culling.coverage, view.inflate(288));
    },
  );

  for (final zoom in [.5, 1.0, 2.5]) {
    test('a column arrives progressively and stays until it clears the buffer at $zoom', () {
      final doc = sheet()..zoom = zoom;
      final culling = StudyViewportCulling();
      addTearDown(doc.dispose);
      addTearDown(culling.dispose);
      final view = Rect.fromLTWH(0, 0, 1200 / zoom, 900 / zoom);
      Rect at(double x) => view.shift(Offset(x / zoom, 0));
      StudyCard edge(String id, double y) =>
          _card(id, Rect.fromLTWH(1720 / zoom, y / zoom, 160 / zoom, 120 / zoom));
      final upper = edge('upper', 0);
      final middle = edge('middle', 390);
      final lower = edge('lower', 780);
      doc.cards.addAll([upper, middle, lower]);

      expect(culling.layout(view, doc), isEmpty);
      final mounted = culling.layout(at(320), doc);
      expect(mounted, isNotEmpty);
      expect(mounted.length, lessThan(doc.cards.length));
      final revision = culling.revision.value;
      culling.cameraMoved(at(425), zoom);
      expect(culling.revision.value, greaterThan(revision));
      expect(culling.layout(at(425), doc), doc.cards);
      // Reversing before the first visible pixel must keep every new reader.
      expect(culling.layout(at(240), doc), doc.cards);
      culling.cameraMoved(at(220), zoom);
      expect(culling.layout(at(220), doc, retain: {lower.id}), [lower]);
    });
  }

  test('diagonal motion and jumps never expose an unmounted card', () {
    final doc = sheet();
    final culling = StudyViewportCulling();
    addTearDown(doc.dispose);
    addTearDown(culling.dispose);
    doc.cards.addAll([
      for (var i = 0; i < 120; i++)
        _card('grid$i', Rect.fromLTWH(373.0 * (i % 12), 266.0 * (i ~/ 12), 180, 110))
          ..rotation = (i % 7) * .19,
    ]);
    var mounted = <StudyCard>[];
    for (var i = 0; i <= 160; i++) {
      final zoom = doc.zoom = 1.2 + .65 * math.sin(i / 20);
      final view = Rect.fromLTWH(
        2000 + 2100 * math.sin(i / 23),
        900 + 1050 * math.sin(i / 17),
        900 / zoom,
        640 / zoom,
      );
      final revision = culling.revision.value;
      culling.cameraMoved(view, zoom);
      final area = view.inflate(288 / zoom);
      if (culling.revision.value != revision) {
        final previous = mounted;
        mounted = culling.layout(view, doc);
        for (final card in previous) {
          if (area.overlaps(card.visualBounds)) expect(mounted, contains(card));
        }
      }
      for (final card in doc.cards) {
        if (view.overlaps(card.visualBounds)) expect(mounted, contains(card));
      }
      expect(mounted.every((card) => area.overlaps(card.visualBounds)), isTrue);
    }
  });
}
