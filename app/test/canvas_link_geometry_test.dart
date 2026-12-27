import 'dart:math' as math;

import 'package:coursive/features/study_canvas/anchor_graph.dart';
import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/canvas_link_geometry.dart';
import 'package:coursive/features/study_canvas/canvas_snap.dart';
import 'package:coursive/features/study_canvas/study_agent_ui.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

StudyDocument scene() => sheet()
  ..cards.addAll([
    for (final (id, x) in [('a', 180.0), ('b', 900.0)])
      StudyCard(
        id: id,
        layer: 'main',
        type: 'text',
        rect: Rect.fromLTWH(x, 200, 300, 250),
        text: id,
      ),
  ])
  ..connections.add(
    StudyConnection(
      'ab',
      'a',
      'b',
      '',
      fromEdge: StudyCardEdge.right,
      toEdge: StudyCardEdge.left,
    ),
  );

void main() {
  test('only an exact axis-aligned link without overshoot can use a line stroke', () {
    const start = Offset.zero, right = Offset(60, 0);
    LinkCurve route(Offset a, Offset b) => LinkCurve(start, a, b, right);
    expect(route(const Offset(24, 0), const Offset(36, 0)).straight, isTrue);
    expect(linkCurve(right, start, null, null, fixed: false).straight, isTrue);
    expect(linkCurve(start, const Offset(0, 60), null, null, fixed: false).straight, isTrue);
    expect(route(const Offset(24, .00001), const Offset(36, 0)).straight, isFalse);
    expect(route(const Offset(-10, 0), const Offset(36, 0)).straight, isFalse);
    expect(route(const Offset(24, 0), const Offset(70, 0)).straight, isFalse);
    expect(linkCurve(start, start, null, null).straight, isFalse);
  });

  test('a paper link remains hittable after scrolling beyond the old endpoint', () {
    final d = scene();
    addTearDown(d.dispose);
    final card = d.cards.first
      ..format = 'markdown'
      ..rect = const Rect.fromLTWH(180, 100, 400, 850);
    d.cards.last.rect = const Rect.fromLTWH(900, 700, 300, 250);
    d.strokes.add(d.surfaceFor(card)!.encode(stroke('mark', y: 810)));
    d.connections.add(StudyConnection('from-ink', 'mark', 'b', ''));
    d.paperScroll['a'] = 550;
    d.passageMoved(card);
    final start = connectionPaths(
      d, CanvasConnectionEndpoints(d), const Rect.fromLTWH(0, 0, 1600, 1200),
    ).singleWhere((path) => path.link.id == 'from-ink').geometry.start;
    expect(start.dy, lessThan(300));
    expect(connectionAt(d, start)?.id, 'from-ink');
  });

  testWidgets('scrolling Markdown repaints only links attached to that passage', (t) async {
    final doc = scene();
    addTearDown(doc.dispose);
    for (final card in doc.cards) {
      card.format = 'markdown';
      card.text = List.filled(30, 'A paragraph on a scrollable page.').join('\n\n');
    }
    for (final id in ['a', 'b']) {
      final other = id == 'a' ? 'b' : 'a';
      doc.connections.add(StudyConnection('passage-$id', id, other, '',
        anchorLink: AnchorLink('edge-$id',
          Locator.read({'kind': 'text', 'card': id, 'start': 0, 'end': 11})!,
          Locator.cardRef(other), AnchorRelation.expand, 'A paragraph')));
    }
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    final d = key.currentState!.document!;
    final painted = <String>[];
    CanvasConnectionPainter.debugOnPaintLink = painted.add;
    addTearDown(() => CanvasConnectionPainter.debugOnPaintLink = null);
    for (final id in ['a', 'b']) {
      final reader = find.byKey(PageStorageKey('study-reader/$id'));
      final scroll = t.state<ScrollableState>(
        find.descendant(of: reader, matching: find.byType(Scrollable)).first,
      ).position;
      painted.clear();
      scroll.jumpTo(65);
      await t.pump();
      expect(d.paperScroll[id], 65);
      expect(painted, ['passage-$id']);
    }
    await fixture.close(t);
  });


  testWidgets(
    'a relationship label respects byte limits without losing the edit',
    (t) async {
      final doc = scene();
      addTearDown(doc.dispose);
      final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.tapAt(
        origin + const Offset(665, 325),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('关系说明'));
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('edit-edge-ab'));
      const family = '👨‍👩‍👧‍👦';
      Future<void> submit(String value) async {
        await t.enterText(field, value);
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pumpAndSettle();
      }

      await submit(family * 39);
      expect(d.connections.single.label, isEmpty);
      expect(d.debugUndoDepth, 0);
      expect(find.textContaining('请缩短后再保存'), findsOneWidget);
      expect(field, findsOneWidget);
      expect(find.text(family * 39), findsOneWidget);
      await submit(family * 38);
      expect(d.connections.single.label, family * 38);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.connections.single.label, isEmpty);
      d.redo();
      expect(d.connections.single.label, family * 38);
      await fixture.close(t);
    },
  );

  test('narrow hits on very long S curves at 800% keep subpixel precision', () {
    final curve = linkCurve(
      const Offset(-46000, 2000),
      const Offset(86000, 39000),
      null,
      null,
      fixed: false,
    );
    for (var i = 0; i <= 161; i++) {
      final t = i / 161, u = 1 - t;
      final point =
          curve.start * (u * u * u) +
          curve.a * (3 * u * u * t) +
          curve.b * (3 * u * t * t) +
          curve.end * (t * t * t);
      expect(curve.hit(point, .5 / 8, zoom: 8), isNotNull);
      expect(curve.hit(point + const Offset(-2, 2), 10 / 8, zoom: 8), isNull);
    }
  });

  test(
    'ports prefer the facing direction, then z order and keep a 30px lock',
    () {
      final d = scene();
      addTearDown(d.dispose);
      final a = d.cards.first;
      StudyCard place(String id, double x) => StudyCard(
        id: id,
        type: 'text',
        layer: 'main',
        rect: Rect.fromLTWH(x, 200, 300, 250),
      );
      d.cards.add(place('reverse', 600));
      final ports = PortSnap();
      Port? pick(double x) =>
          ports.resolve(d, a, StudyCardEdge.right, Offset(x, 325));
      expect(pick(900)?.card.id, 'b');
      d.cards.add(place('top', 901));
      expect(pick(917)?.card.id, 'b');
      expect(pick(775)?.card.id, 'reverse');
      expect(pick(1300), isNull);
      expect(pick(901)?.card.id, 'top');
      d.cards.removeLast();
      expect(pick(900)?.card.id, 'b');
      expect(pick(1290), isNull);
    },
  );

  test('cache survives zoom and rejects stale pose and undo, transient curves never poison static hits', () async {
    final d = scene();
    addTearDown(d.dispose);
    LinkCurve path([StudyTransformSession? session]) => connectionPaths(
      d,
      CanvasConnectionEndpoints(d, session),
      const Rect.fromLTWH(-2000, -2000, 8000, 8000),
    ).single.geometry;
    final first = path();
    expect(path(), same(first));
    expect(connectionAt(d, const Offset(690, 330))?.id, 'ab');
    d.zoom = 8;
    final zoomed = path();
    expect(zoomed, same(first));
    expect(zoomed.path, same(first.path));
    final s = StudyTransformSession(d, {'b'}, {}, pivot: Offset.zero)
      ..preview(translation: const Offset(0, 470));
    addTearDown(s.dispose);
    expect(path(s).end, zoomed.end + const Offset(0, 470));
    expect(path(), same(zoomed));
    expect(s.commit(), true);
    expect(connectionAt(d, const Offset(690, 330)), isNull);
    await d.undo();
    expect(path().end, zoomed.end);
    d.cards.last.rotation = math.pi;
    expect(path().end.dx, closeTo(1200, .0001));
    d.connections.clear();
    expect(d.linkGeometry.length, 0);
  });

  test('bounded link geometry and curved body hit at every zoom', () {
    final cache = LinkGeometryCache(capacity: 32);
    for (int i = 0; i < 1000; i++) {
      cache.resolve(
        'edge$i',
        Offset(i.toDouble(), 0),
        const Offset(1400, 1500),
        null,
        null,
        fixed: false,
      );
    }
    expect(cache.length, 32);
    for (final scale in [.05, .3, 1.0, 4.0, 8.0]) {
      final curve = linkCurve(
        const Offset(50, 100),
        const Offset(1200, 800),
        const Offset(95, 80),
        const Offset(1100, 970),
      );
      final metric = curve.metric!;
      for (int i = 0; i <= 20; i++) {
        final p = metric.getTangentForOffset(metric.length * i / 20)!.position;
        expect(curve.hit(p, 10 / scale, zoom: scale), isNotNull);
      }
      expect(curve.hit(const Offset(-2000, -2000), 10 / scale, zoom: scale), isNull);
    }
  });

  testWidgets(
    'moving a selected endpoint records no static ink and Esc restores the old link',
    (t) async {
      final doc = scene()..strokes.add(stroke('ink', y: 640));
      final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.tapAt(
        origin + const Offset(665, 325),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      final grip = find.byKey(const ValueKey('canvas-reconnect-to'));
      expect(grip, findsOneWidget);
      int recorded = 0;
      CanvasInkPictures.debugOnRecord = (_, _) => recorded++;
      addTearDown(() => CanvasInkPictures.debugOnRecord = null);
      final g = await t.startGesture(
        t.getCenter(grip),
        kind: PointerDeviceKind.mouse,
      );
      final preview = find.byKey(const ValueKey('study-card-link-preview'));
      Widget? mounted;
      for (int i = 0; i < 35; i++) {
        await g.moveBy(const Offset(-5, 4));
        await t.pump(const Duration(milliseconds: 8));
        if (i == 16) mounted = t.widget(preview);
        if (i > 16) expect(t.widget(preview), same(mounted));
      }
      expect(
        find.byKey(const ValueKey('study-card-link-preview')),
        findsOneWidget,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await g.up();
      await t.pumpAndSettle();
      expect(recorded, 0);
      expect(d.canUndo, false);
      expect(d.connections.single.to, 'b');
      expect(
        find.byKey(const ValueKey('study-card-link-preview')),
        findsNothing,
      );
      await fixture.close(t);
      doc.dispose();
    },
  );
}
