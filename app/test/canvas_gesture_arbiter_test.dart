import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/canvas_pointer_policy.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

StudyCard reader() => StudyCard(
  id: 'md',
  type: 'text',
  layer: 'main',
  source: 'assets/source.md',
  rect: const Rect.fromLTWH(240, 200, 530, 400),
  text: List.filled(36, 'Reading a retained paragraph').join('\n\n'),
);

Offset origin(WidgetTester t) =>
    t.getTopLeft(find.byKey(const ValueKey('study-input')));
ScrollPosition scroll(WidgetTester t) => t
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byKey(const PageStorageKey('study-reader/md')),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

void main() {
  for (final tool in ['pan', 'select', 'pen', 'eraser']) {
    testWidgets('$tool routes short reader drags to the canvas', (t) async {
      final card = reader()..text = 'short';
      final key = await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(card)).json()));
      await t.tap(find.byKey(ValueKey('study-tool-$tool')));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      final at = origin(t) + card.rect.center;
      await t.dragFrom(at, const Offset(0, -68));
      await t.pumpAndSettle();
      expect(d.camera.dy, lessThan(-40));
      expect(d.cards.single.rect, card.rect);
      expect(d.strokes, isEmpty);
      await fixture.close(t);
    });
  }

  testWidgets('pan lets fingers scroll a long reader and moves the canvas horizontally', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(reader())).json()));
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    final at = origin(t) + reader().rect.center;
    await t.dragFrom(at, const Offset(0, -108));
    await t.pumpAndSettle();
    expect(scroll(t).pixels, greaterThan(0));
    expect(d.camera, Offset.zero);
    await t.dragFrom(at, const Offset(90, 0));
    await t.pumpAndSettle();
    expect(d.camera.dx, greaterThan(60));
    await fixture.close(t);
  });

  testWidgets('pinch restores the visible selection after a blank touch', (
    t,
  ) async {
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(reader())).json()),
    );
    final d = key.currentState!.document!;
    final base = origin(t), card = d.cards.single;
    final grip = find.byKey(const ValueKey('study-rotation-handle'));
    await t.tapAt(base + card.rect.topLeft + const Offset(120, 18));
    await t.pumpAndSettle();
    expect(grip, findsOneWidget);
    final before = card.rect;
    final a = await t.startGesture(base + const Offset(900, 420), pointer: 61);
    await t.pump(const Duration(milliseconds: 30));
    final b = await t.startGesture(base + const Offset(1100, 420), pointer: 62);
    await b.moveBy(const Offset(20, 0));
    await t.pump();
    expect(d.zoom, closeTo(1.1, .00001));
    await a.up();
    await b.up();
    await t.pumpAndSettle();
    expect(grip, findsOneWidget);
    expect(d.canUndo, isFalse);
    final moved = key.currentState!.handleKey(
      const KeyDownEvent(
        physicalKey: PhysicalKeyboardKey.arrowRight,
        logicalKey: LogicalKeyboardKey.arrowRight,
        timeStamp: Duration.zero,
      ),
    );
    expect(moved, isTrue);
    await t.pumpAndSettle();
    expect(card.rect.left - before.left, closeTo(1 / d.zoom, .00001));
    await fixture.close(t);
  });

  testWidgets('reader takes a fresh finger from a superseded trackpad', (
    t,
  ) async {
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(reader())).json()),
    );
    final d = key.currentState!.document!, base = origin(t);
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    final at = base + const Offset(900, 500);
    await pad.panZoomStart(at);
    await pad.panZoomUpdate(at, pan: const Offset(10, 5));
    await t.pump();
    final finger = await t.startGesture(base + const Offset(520, 450));
    await finger.moveBy(const Offset(0, -50));
    await pad.panZoomUpdate(at, scale: 2);
    await pad.panZoomEnd();
    await finger.moveBy(const Offset(0, -60));
    await t.pump();
    expect(scroll(t).pixels, greaterThan(0));
    expect(d.camera, const Offset(10, 5));
    expect(d.zoom, 1);
    await finger.up();
    await fixture.close(t);
  });

  test('screen-space header leaves room for the body at every zoom', () {
    for (final scale in [.2, .5, 1.0, 2.5]) {
      expect(studyHeaderHit(22 / scale, 400, scale), true);
      expect(studyHeaderHit(50 / scale, 400, scale), false);
      expect(studyHeaderHit(180, 300, scale), false);
    }
  });

  testWidgets(
    'hover guards paper and reader, controls and the other hand remain live',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(reader())).json()),
      );
      final d = key.currentState!.document!, base = origin(t);
      final at = base + const Offset(620, 460);
      await t.sendEventToBinding(
        PointerHoverEvent(kind: PointerDeviceKind.stylus, position: at),
      );
      await t.dragFrom(at, const Offset(0, -75));
      expect(scroll(t).pixels, 0);
      await t.dragFrom(at + const Offset(190, 0), const Offset(48, 11));
      expect(d.camera, Offset.zero);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      await t.dragFrom(
        at + const Offset(210, 0),
        const Offset(35, 10),
        kind: PointerDeviceKind.mouse,
      );
      expect(d.strokes, isNotEmpty);
      await fixture.close(t);
    },
  );

  for (final surface in ['blank', 'header', 'reader']) {
    testWidgets(
      'pen keeps navigation but cancels provisional edits on $surface',
      (t) async {
        final key = await fixture.open(
          t,
          fixture.FixtureApi((sheet()..cards.add(reader())).json()),
        );
        final d = key.currentState!.document!, base = origin(t);
        await t.tap(find.byKey(const ValueKey('study-tool-pen')));
        await t.pumpAndSettle();
        final old = d.cards.single.rect;
        final start = switch (surface) {
          'header' => old.topLeft + const Offset(120, 18),
          'reader' => old.center,
          _ => const Offset(920, 380),
        };
        final finger = await t.startGesture(base + start, pointer: 11);
        await finger.moveBy(const Offset(0, -32));
        await finger.moveBy(const Offset(0, -34));
        await t.pump(const Duration(milliseconds: 200));
        if (surface == 'blank') expect(d.camera.dy, -66);
        if (surface == 'reader') expect(scroll(t).pixels, greaterThan(0));
        if (surface == 'header') {
          expect(
            t.getTopLeft(find.byKey(const ValueKey('study-card/md'))),
            base + old.topLeft - const Offset(0, 66),
          );
        }
        final committed = d.camera;
        final pen = await t.startGesture(
          base + const Offset(900, 650),
          kind: PointerDeviceKind.stylus,
          pointer: 12,
        );
        await t.pump();
        expect(d.camera, committed);
        expect(d.canUndo, false);
        expect(d.cards.single.rect, old);
        expect(scroll(t).pixels, 0);
        await finger.moveBy(const Offset(70, -40));
        await pen.moveBy(const Offset(55, 10));
        await pen.up();
        await finger.up();
        await t.pumpAndSettle();
        expect(scroll(t).pixels, 0);
        expect(d.strokes.single.points.first.p, const Offset(900, 650) - committed);
        await d.undo();
        expect(d.canUndo, false);
        expect(d.camera, committed);
        await fixture.close(t);
      },
    );
  }

  testWidgets('pen cancels a held header drag and its provisional selection', (
    t,
  ) async {
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(reader())).json()),
    );
    final d = key.currentState!.document!, base = origin(t);
    final rect = d.cards.single.rect;
    final grip = find.byKey(const ValueKey('study-rotation-handle'));
    expect(grip, findsNothing);
    final finger = await t.startGesture(
      base + rect.topLeft + const Offset(120, 18),
    );
    await finger.moveBy(const Offset(40, 18));
    await t.pump(const Duration(milliseconds: 200));
    final pen = await t.startGesture(
      base + const Offset(900, 650),
      kind: PointerDeviceKind.stylus,
    );
    await pen.cancel();
    await finger.up();
    await t.pumpAndSettle();
    expect(d.cards.single.rect, rect);
    expect(d.canUndo, isFalse);
    expect(grip, findsNothing);
    await fixture.close(t);
  });

  testWidgets('pen preserves the view after promoting a reader scroll to a pinch', (t) async {
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(reader())).json()),
    );
    final d = key.currentState!.document!, base = origin(t);
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final at = base + reader().rect.center;
    scroll(t).jumpTo(18);
    final a = await t.startGesture(at);
    await a.moveBy(const Offset(0, -39));
    await a.moveBy(const Offset(0, -45));
    expect(scroll(t).pixels, greaterThan(18));
    final b = await t.startGesture(at + const Offset(160, -84));
    await b.moveBy(const Offset(32, 0));
    await t.pump(const Duration(milliseconds: 200));
    expect(d.zoom, closeTo(1.2, .001));
    final view = (d.camera, d.zoom);
    final position = scroll(t).pixels;
    final pen = await t.startGesture(
      base + const Offset(900, 650),
      kind: PointerDeviceKind.stylus,
    );
    await b.up();
    await a.up();
    await pen.up();
    await t.pumpAndSettle();
    expect((d.camera, d.zoom), view);
    expect(scroll(t).pixels, position);
    expect(d.strokes.single.points.first.p, (const Offset(900, 650) - view.$1) / view.$2);
    await fixture.close(t);
  });

  testWidgets('post-lift hover cannot swallow a deliberate first push', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final at = origin(t) + const Offset(500, 500);
    final pen = await t.startGesture(at, kind: PointerDeviceKind.stylus, pointer: 91);
    await pen.up();
    await t.sendEventToBinding(PointerHoverEvent(kind: PointerDeviceKind.stylus, position: at));
    final finger = await t.startGesture(at, pointer: 92);
    await finger.moveBy(const Offset(30, 4));
    expect(key.currentState!.document!.camera, const Offset(30, 4));
    await finger.up();
    await fixture.close(t);
  });

  testWidgets('cooldown motion never leaks into the next pan sample', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    final at = origin(t) + const Offset(500, 500);
    final pen = await t.startGesture(
      at,
      kind: PointerDeviceKind.stylus,
      pointer: 91,
    );
    await pen.up();
    final finger = await t.startGesture(at, pointer: 92);
    await finger.moveBy(const Offset(10, 4));
    await t.pump(const Duration(milliseconds: 141));
    expect(d.camera, Offset.zero);
    await finger.moveBy(const Offset(1, 2));
    expect(d.camera, const Offset(1, 2));
    await finger.up();
    await fixture.close(t);
  });

  testWidgets(
    'pen cooldown admits two fingers immediately and downgrades without a jump',
    (t) async {
      final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
      final d = key.currentState!.document!,
          at = origin(t) + const Offset(500, 500);
      final pen = await t.startGesture(
        at,
        kind: PointerDeviceKind.stylus,
        pointer: 31,
      );
      await pen.up();
      final a = await t.startGesture(at, pointer: 32);
      await a.moveBy(const Offset(16, 8));
      expect(d.camera, Offset.zero);
      final b = await t.startGesture(at + const Offset(216, 8), pointer: 33);
      await b.moveBy(const Offset(100, 0));
      expect(d.zoom, closeTo(1.5, 1e-7));
      final c = await t.startGesture(at + const Offset(300, 120), pointer: 34);
      await a.up();
      final before = d.camera;
      await b.moveBy(const Offset(18, -10));
      expect(d.camera, before + const Offset(18, -10));
      await c.up();
      await b.up();
      await t.pumpAndSettle();
      expect(d.camera, before + const Offset(18, -10));
      await fixture.close(t);
    },
  );

  testWidgets(
    'scroll stops at pinch takeover and does not restart on downgrade',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(reader())).json()),
      );
      final d = key.currentState!.document!,
          at = origin(t) + reader().rect.center;
      final a = await t.startGesture(at, pointer: 41);
      await a.moveBy(const Offset(0, -39));
      await a.moveBy(const Offset(0, -45));
      final before = scroll(t).pixels;
      expect(before, greaterThan(0));
      final b = await t.startGesture(at + const Offset(160, -84), pointer: 42);
      await a.moveBy(const Offset(0, -30));
      await t.pump();
      expect(scroll(t).pixels, before);
      await b.up();
      final camera = d.camera;
      await a.moveBy(const Offset(20, -30));
      await t.pump();
      expect(d.camera, camera + const Offset(20, -30));
      expect(scroll(t).pixels, before);
      await a.up();
      await t.pumpAndSettle();
      expect(scroll(t).pixels, before);
      await fixture.close(t);
    },
  );

  testWidgets(
    'broad palm stays rejected, escape and cancel drain every contact',
    (t) async {
      final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
      final d = key.currentState!.document!,
          at = origin(t) + const Offset(700, 540);
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 51,
          position: at,
          radiusMajor: 190,
          radiusMinor: 120,
        ),
      );
      await t.sendEventToBinding(
        PointerMoveEvent(pointer: 51, position: at + const Offset(90, 40)),
      );
      await t.sendEventToBinding(PointerUpEvent(pointer: 51, position: at));
      expect(d.camera, Offset.zero);
      for (final esc in [true, false]) {
        final a = await t.startGesture(at, pointer: 52);
        final b = await t.startGesture(at + const Offset(100, 0), pointer: 53);
        await a.moveBy(const Offset(-70, 0));
        expect(d.zoom, greaterThan(1));
        if (esc) {
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await a.up();
        } else {
          await a.cancel();
        }
        await b.moveBy(const Offset(-27, 20));
        await b.up();
        expect((d.camera, d.zoom), (Offset.zero, 1.0));
      }
      await t.dragFrom(at, const Offset(30, 20));
      expect(d.camera, const Offset(30, 20));
      await fixture.close(t);
    },
  );

  // Android tablets report a fingertip's diameter (getToolMajor) as its
  // radius: about 60 logical pixels with a large normalised size. Such a
  // touch must still pan and pinch the canvas.
  testWidgets('an Android fingertip with tablet-sized contact data pans', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!, at = origin(t) + const Offset(700, 540);
    Future<void> finger(int pointer, Offset from, Offset by) async {
      await t.sendEventToBinding(
        PointerDownEvent(pointer: pointer, position: from, radiusMajor: 62, radiusMinor: 48, size: .55),
      );
      for (var i = 1; i <= 4; i++) {
        await t.sendEventToBinding(PointerMoveEvent(pointer: pointer, position: from + by * (i / 4)));
        await t.pump(const Duration(milliseconds: 16));
      }
      await t.sendEventToBinding(PointerUpEvent(pointer: pointer, position: from + by));
      await t.pump();
    }

    await finger(61, at, const Offset(60, 40));
    expect(d.camera, isNot(Offset.zero));
    await fixture.close(t);
  });

  for (final scale in [.2, .5, 1.0, 2.5]) {
    testWidgets('reader and header remain distinct at $scale', (t) async {
      final seed = sheet()
        ..cards.add(reader())
        ..zoom = scale;
      seed.camera =
          const Offset(300, 280) - seed.cards.single.rect.topLeft * scale;
      final key = await fixture.open(t, fixture.FixtureApi(seed.json()));
      final d = key.currentState!.document!;
      final old = d.cards.single.rect, camera = d.camera;
      final at = origin(t) + old.topLeft * scale + camera;
      final title = at + Offset(160 * scale, 18);
      await t.dragFrom(title, const Offset(36, 14));
      await t.pumpAndSettle();
      expect(
        (d.cards.single.rect.topLeft -
                old.topLeft -
                const Offset(36, 14) / scale)
            .distance,
        lessThan(.00001),
      );
      expect(d.camera, camera);
      await t.dragFrom(
        at + Offset(36 + 180 * scale, 14 + 170 * scale),
        const Offset(0, -52),
      );
      await t.pumpAndSettle();
      expect(d.camera, camera);
      expect(scroll(t).pixels, greaterThan(0));
      expect(
        (d.cards.single.rect.topLeft -
                old.topLeft -
                const Offset(36, 14) / scale)
            .distance,
        lessThan(.00001),
      );
      await fixture.close(t);
    });
  }
  testWidgets(
    'explicit tool change after pen allows immediate header selection',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(reader())).json()),
      );
      final at = origin(t);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final g = await t.startGesture(
        at + const Offset(850, 540),
        kind: PointerDeviceKind.stylus,
      );
      await g.up();
      await t.pump();
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      final before = key.currentState!.document!.cards.single.rect;
      await t.dragFrom(
        at + before.topLeft + const Offset(120, 18),
        const Offset(24, 20),
      );
      expect(
        key.currentState!.document!.cards.single.rect,
        before.shift(const Offset(24, 20)),
      );
      await fixture.close(t);
    },
  );
}
