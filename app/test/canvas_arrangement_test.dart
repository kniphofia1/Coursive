import 'package:coursive/features/study_canvas/canvas_arrangement.dart';
import 'package:coursive/features/study_canvas/canvas_camera_motion.dart';
import 'package:coursive/features/study_canvas/study_arrangement.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyDocument scene({bool rotated = false}) {
  final d = sheet();
  for (final (i, r) in const [
    Rect.fromLTWH(190, 190, 280, 170),
    Rect.fromLTWH(680, 245, 325, 185),
    Rect.fromLTWH(1080, 510, 310, 218),
    Rect.fromLTWH(101, 640, 260, 150),
  ].indexed) {
    d.cards.add(
      StudyCard(
        id: 'c$i',
        type: 'text',
        layer: 'main',
        rect: r,
        positionLocked: i == 3,
        rotation: rotated ? .21 * i : 0,
        quarterTurns: rotated ? i : 0,
        text: 'Face $i',
      ),
    );
  }
  return d
    ..connections.add(StudyConnection('path', 'c0', 'c1', ''))
    ..strokes.add(
      StudyStroke(
        id: 'ink',
        layer: 'main',
        anchor: 'c1',
        width: 3,
        color: 0xff113355,
        points: const [InkPoint(Offset(730, 330), .7)],
      ),
    );
}

class _GridApi extends fixture.FixtureApi {
  _GridApi(super.doc);
  @override
  Future<Map> layoutCanvas(String id, Map<String,dynamic> body) async {
    expect(body['mode'],'grid');
    expect((body['items'] as List).map((c)=>c['id']),['c0','c1']);
    expect((body['obstacles'] as List).length,2);
    return {'c0':{'x':190,'y':190},'c1':{'x':502,'y':190}};
  }
}

void main() {
  test(
    'free stroke chunks share one transform and one reversible history step',
    () async {
      final d = scene();
      addTearDown(d.dispose);
      for (var i = 0; i < 2; i++) {
        d.strokes.add(
          StudyStroke(
            id: 'chunk$i',
            gesture: 'gesture',
            layer: 'main',
            color: 0xff222222,
            width: 2,
            points: [
              InkPoint(Offset(500 + i * 80, 700), .8),
              InkPoint(Offset(580 + i * 80, 720), .5),
            ],
          ),
        );
      }
      final before = d.strokes.toList();
      const ids = {'chunk0', 'chunk1', 'ink'};
      expect(
        arrangeSelection(d, {'c0'}, Arrangement.equalWidth, strokeIds: ids),
        true,
      );
      final a = d.strokeById('chunk0')!, b = d.strokeById('chunk1')!;
      expect(
        a.bounds.expandToInclude(b.bounds).width,
        closeTo(d.cards.first.rect.width, .0001),
      );
      expect(b.points.first.p.dx, a.points.last.p.dx);
      expect(b.width, a.width);
      expect(d.strokeById('ink'), same(before.first));
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.strokes, before);
      d.redo();
      expect(d.strokeById('chunk0'), same(a));
      expect(d.inkIn(a.bounds), contains(a));
    },
  );

  testWidgets('Region has the same alignment menu alongside study actions', (
    t,
  ) async {
    final source = scene();
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    await t.tap(find.byKey(const ValueKey('study-tool-region')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('矩形框选'));
    await t.pumpAndSettle();
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final region = await t.startGesture(
      origin + const Offset(150, 150),
      kind: PointerDeviceKind.stylus,
    );
    await region.moveTo(origin + const Offset(1040, 450));
    await t.pump();
    await region.up();
    await t.pumpAndSettle();
    final menu = find.byKey(const ValueKey('study-selection-actions'));
    await t.tap(menu);
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('顶对齐'));
    await t.pumpAndSettle();
    await t.tap(find.text('顶对齐'));
    await t.pumpAndSettle();
    expect(d.debugUndoDepth, 1);
    expect(d.cards[1].rect.top, d.cards[0].rect.top);
    expect(menu, findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('a box of free ink and cards moves together from header or ink', (
    t,
  ) async {
    final source = scene()
      ..strokes.add(
        StudyStroke(
          id: 'free',
          layer: 'main',
          color: 0xff222222,
          width: 3,
          points: const [
            InkPoint(Offset(540, 325), .7),
            InkPoint(Offset(640, 325), .8),
          ],
        ),
      );
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final box = await t.startGesture(
      origin + const Offset(152, 140),
      kind: PointerDeviceKind.mouse,
    );
    await box.moveTo(origin + const Offset(660, 420));
    await box.up();
    await t.pumpAndSettle();
    for (final grab in [const Offset(262, 204), const Offset(620, 365)]) {
      final drag = await t.startGesture(
        origin + grab,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(30, 40));
      await t.pump();
      await drag.up();
      await t.pumpAndSettle();
    }
    expect(d.strokeById('free')!.points.first.p, const Offset(600, 405));
    expect(d.cards.first.rect.topLeft, const Offset(250, 270));
    expect(d.debugUndoDepth, 2);
    await d.undo();
    await d.undo();
    expect(d.strokeById('free')!.points.first.p, const Offset(540, 325));
    await fixture.close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  for (final action in Arrangement.values) {
    test(
      'rotated ${action.name} excludes locked frames and retains anchored ink, adjacency and one Undo',
      () async {
        final d = scene(rotated: true);
        addTearDown(d.dispose);
        final original = d.cards.map((c) => c.rect).toList();
        final ink = d.strokes.single;
        Offset uv() =>
            StudyCardTransform(d.cards[1])
                .toLocal(d.strokes.single.points.single.p);
        final before = uv();
        expect(
          arrangeSelection(d, {for (final c in d.cards) c.id}, action),
          true,
        );
        expect(d.cards.last.rect, original.last);
        expect((uv() - before).distance, lessThan(1e-6));
        final frames = d.cards.take(3).map((c) => c.visualBounds).toList();
        for (final c in d.cards.take(3)) {
          expect(
            d.cardsIn(Rect.fromCircle(center: c.rect.center, radius: 1)),
            contains(c),
          );
        }
        expect(
          d.connectionsIn(d.cards[1].rect),
          contains(d.connections.single),
        );
        final values = frames
            .map(
              (r) => switch (action) {
                Arrangement.left => r.left,
                Arrangement.right => r.right,
                Arrangement.top => r.top,
                Arrangement.bottom => r.bottom,
                Arrangement.centerX => r.center.dx,
                Arrangement.centerY => r.center.dy,
                Arrangement.equalWidth => r.width,
                Arrangement.equalHeight => r.height,
                _ => 0.0,
              },
            )
            .toList();
        for (final v in values) {
          expect(v, closeTo(values.first, 1e-6));
        }
        if (action == Arrangement.distributeX) {
          expect(
            frames[1].left - frames[0].right,
            closeTo(frames[2].left - frames[1].right, 1e-6),
          );
        }
        if (action == Arrangement.distributeY) {
          expect(
            frames[1].top - frames[0].bottom,
            closeTo(frames[2].top - frames[1].bottom, 1e-6),
          );
        }
        expect(d.debugUndoDepth, 1);
        await d.undo();
        expect(d.cards.map((c) => c.rect), original);
        expect(d.strokes.single, same(ink));
        expect(d.canUndo, false);
        d.redo();
        expect(d.cards.take(3).map((c) => c.visualBounds), frames);
      },
    );
  }
  testWidgets(
    'desktop box preview is local, Shift toggles, grid tap commits once',
    (t) async {
      final source = scene();
      final key = await fixture.open(t, _GridApi(source.json()));
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      Future<void> box(Offset start, Offset end, {bool toggle = false}) async {
        if (toggle) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        final g = await t.startGesture(
          origin + start,
          kind: PointerDeviceKind.mouse,
        );
        final before = t.widget(find.byKey(const ValueKey('study-card/c2')));
        await g.moveTo(origin + end);
        await t.pump();
        expect(
          t.widget(find.byKey(const ValueKey('study-card/c2'))),
          same(before),
        );
        await g.up();
        if (toggle) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pumpAndSettle();
      }

      const a = Offset(150, 150), b = Offset(1040, 450);
      final grid = find.byKey(const ValueKey('canvas-arrange-grid'));
      await box(a, b);
      expect(grid, findsOneWidget);
      expect(d.camera, Offset.zero);
      await box(a, const Offset(500, 430), toggle: true);
      expect(grid, findsNothing);
      await box(a, const Offset(500, 430), toggle: true);
      expect(grid, findsOneWidget);
      await t.tap(grid);
      await t.pumpAndSettle();
      expect(d.cards[1].rect.top, 190);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.cards[1].rect.top, 245);
      await fixture.close(t);
      source.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'edge pushing is independent of refresh rate and stops with no idle frame',
    (t) async {
      Future<double> travel(int hz) async {
        final camera = CameraController(t, () {});
        final d = sheet();
        camera.trackEdge(
          d,
          const Offset(999, 350),
          active: () => true,
          reproject: () {},
        );
        await t.pump();
        for (var i = 0; i < hz; i++) {
          await t.pump(Duration(microseconds: (1e6 / hz).round()));
        }
        final distance = d.camera.dx;
        camera.stopEdge();
        await t.pump();
        expect(t.binding.hasScheduledFrame, false);
        expect(d.camera.dx, distance);
        camera.dispose();
        d.dispose();
        return distance;
      }

      final sixty = await travel(60);
      expect(sixty, lessThan(-850));
      expect(await travel(120), closeTo(sixty, .1));
    },
  );

  for (final kind in ['card', 'box', 'link']) {
    testWidgets('stationary $kind at the edge reprojects until Escape', (
      t,
    ) async {
      final doc = scene();
      final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final handle = origin + const Offset(235, 205);
      var start = kind == 'box' ? origin + const Offset(150, 150) : handle;
      if (kind == 'link') {
        await t.tapAt(handle, kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
        start = t.getCenter(
          find.byKey(const ValueKey('study-card-link-right')),
        );
      }
      final g = await t.startGesture(start, kind: PointerDeviceKind.mouse);
      await g.moveTo(origin + const Offset(1596, 480));
      await t.pump();
      for (int i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 16));
      }
      expect(d.camera.dx, lessThan(-80));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pump(const Duration(milliseconds: 40));
      expect(d.camera, Offset.zero);
      await g.up();
      await t.pumpAndSettle();
      expect(d.canUndo, false);
      expect(d.connections.length, 1);
      await fixture.close(t);
      doc.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
  }
}
