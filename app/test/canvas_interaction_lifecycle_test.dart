import 'package:coursive/features/study_canvas/canvas_pointer_contacts.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  test('overview only remounts at its shared card and ink boundary', () {
    final v = StudyViewportCulling();
    addTearDown(v.dispose);
    const view = Rect.fromLTWH(0, 0, 6400, 4400);
    const zoom = .25;
    final doc = sheet()..zoom = zoom;
    addTearDown(doc.dispose);
    v.layout(view, doc);
    var cards = v.coverage;
    Rect stage(Rect window) =>
        v.stageFor(window, zoom, dense: true, pinching: false);
    var ink = stage(view);
    // A new window must be ready in the very frame the view leaves an edge.
    for (final delta in const [
      Offset(1, 1),
      Offset(-1, -1),
      Offset(1, -1),
      Offset(-1, 1),
    ]) {
      final start = cards.center;
      final tick = v.revision.value;
      for (final pixels in [80.0, 192.0, 240.0, 287.99, 288.01]) {
        final next = view.shift(start - view.center + delta * (pixels / zoom));
        v.cameraMoved(next, zoom);
        if (pixels < 288) {
          expect(v.revision.value, tick);
        } else {
          expect(v.revision.value, tick + 1);
          v.layout(next, doc);
          cards = v.coverage;
          ink = stage(next);
        }
        expect(ink, cards);
        expect(cards.contains(next.topLeft), isTrue);
        expect(cards.contains(next.bottomRight), isTrue);
      }
    }
  });
  testWidgets('overview covers the screen without an idle pan rebuild', (
    t,
  ) async {
    final v = StudyViewportCulling();
    addTearDown(v.dispose);
    const view = Rect.fromLTWH(0, 0, 6400, 4400);
    const zoom = .25;
    final doc = sheet()..zoom = zoom;
    addTearDown(doc.dispose);
    v.layout(view, doc);
    final cards = v.coverage;
    final stage = v.stageFor(view, zoom, dense: true, pinching: false);
    expect(stage, cards);
    final next = view.shift(const Offset(80, 20));
    expect(stage.contains(next.topLeft), isTrue);
    expect(stage.contains(next.bottomRight), isTrue);
    final before = v.revision.value;
    v.cameraMoved(next, zoom);
    await t.pump(const Duration(milliseconds: 301));
    expect(v.revision.value, before);
    v.cameraMoved(next, .26);
    await t.pump(const Duration(milliseconds: 301));
    expect(v.revision.value, before + 1);
    v.cameraMoved(view.shift(const Offset(1200, 0)), zoom);
    expect(v.revision.value, before + 2);
  });
  testWidgets(
    'a thousand handoffs release arenas and pending callbacks',
    (t) async {
      final a = CanvasGestureArbiter(editing: () => false);
      final arena = GestureBinding.instance.gestureArena;
      const p = Offset(10, 20);
      for (var i = 0; i < 1000; i++) {
        final x = 4 * i + 1, y = x + 1, z = x + 2;
        expect(
          a.begin(PointerDownEvent(pointer: x, position: p), Offset.zero, 1),
          ContactDecision.route,
        );
        arena.close(x);
        a.claim(CanvasGesture.cameraPan);
        expect(
          a.begin(
            PointerDownEvent(pointer: y, position: p * 2),
            Offset.zero,
            1,
          ),
          ContactDecision.pinch,
        );
        arena.close(y);
        expect(
          a.begin(
            PointerDownEvent(pointer: z, position: p * 3),
            Offset.zero,
            1,
          ),
          ContactDecision.blocked,
        );
        arena.close(z);
        expect(a.lift(PointerUpEvent(pointer: y), Offset.zero), true);
        expect(a.role, CanvasGesture.cameraPan);
        a.reset(rollback: true);
        for (final id in [x, y, z]) {
          arena.sweep(id);
        }
        expect(
          a.active || a.pinching.value,
          false,
        );
        expect(a.role, CanvasGesture.idle);
        expect(a.touching, false);
        expect(a.pointerIds, isEmpty);
        expect(a.initialView, isNull);
      }
      a.dispose();
      await t.pump(const Duration(seconds: 1));
    },
  );
  testWidgets('pen motion in the hand tool never freezes the document', (
    t,
  ) async {
    final a = CanvasGestureArbiter(editing: () => false);
    const down = PointerDownEvent(pointer: 101, kind: PointerDeviceKind.stylus);
    a.begin(down, Offset.zero, 1);
    a.claimInk(down, CanvasGesture.inkDrawing);
    GestureBinding.instance.gestureArena.close(101);
    expect(
      a.move(
        const PointerMoveEvent(
          pointer: 101,
          kind: PointerDeviceKind.stylus,
          position: Offset(99, 40),
        ),
      ),
      true,
    );
    a.dispose();
    GestureBinding.instance.gestureArena.sweep(101);
    await t.pump(const Duration(seconds: 1));
  });
  testWidgets(
    'viewport resets discard old layout and deferred resolution work',
    (t) async {
      final v = StudyViewportCulling();
      final doc = sheet();
      addTearDown(doc.dispose);
      var changes = 0;
      v.revision.addListener(() => changes++);
      const view = Rect.fromLTWH(0, 0, 1400, 800);
      for (var i = 0; i < 300; i++) {
        v.reset();
        v.layout(view, doc..zoom = 1);
        final old = v.stageFor(view, 1, dense: true, pinching: false);
        final next = view.shift(const Offset(10, 20));
        expect(v.stageFor(next, 1.1, dense: true, pinching: true), old);
        v.cameraMoved(next, 1.1);
        v.reset();
        v.layout(next, doc..zoom = 1.1);
        expect(v.stageFor(next, 1.1, dense: true, pinching: false), isNot(old));
      }
      await t.pump(const Duration(seconds: 1));
      expect(changes, 0);
      v.cameraMoved(view, 1.4);
      await t.pump(const Duration(milliseconds: 301));
      expect(changes, 1);
      v.cameraMoved(view, 1.6);
      v.dispose();
      await t.pump(const Duration(seconds: 1));
      expect(changes, 1);
    },
  );
  testWidgets(
    'disposing under pen, header preview or pinch leaves no late route writes',
    (t) async {
      for (var i = 0; i < 9; i++) {
        final d = sheet()
          ..cards.add(
            StudyCard(
              id: 'card',
              type: 'text',
              text: 'body',
              layer: 'main',
              rect: const Rect.fromLTWH(200, 200, 340, 240),
            ),
          );
        final api = fixture.FixtureApi(d.json());
        final key = await fixture.open(t, api);
        final at = t.getTopLeft(find.byKey(const ValueKey('study-input')));
        final first = await t.startGesture(
          at + (i % 3 == 1 ? const Offset(270, 218) : const Offset(760, 430)),
          kind: i % 3 == 0 ? PointerDeviceKind.stylus : PointerDeviceKind.touch,
        );
        final second = i % 3 == 2
            ? await t.startGesture(at + const Offset(900, 490))
            : null;
        for (var n = 0; n < 18; n++) {
          await first.moveBy(const Offset(2, 1));
        }
        await t.pump();
        expect(key.currentState!.document!.edit, 0);
        await fixture.close(t);
        await first.cancel();
        await second?.cancel();
        await t.pump(const Duration(seconds: 2));
        expect(key.currentState, isNull);
        expect(api.doc['revision'], 0);
        expect(t.takeException(), isNull);
        d.dispose();
      }
    },
  );
}
