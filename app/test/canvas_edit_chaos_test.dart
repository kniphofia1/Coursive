import 'dart:math';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet, stroke;

const _card = Rect.fromLTWH(280, 260, 320, 190);

Future<void> _history(WidgetTester t, {bool redo = false}) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (redo) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
  if (redo) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pump();
}

void main() {
  final desktop = TargetPlatformVariant.only(TargetPlatform.windows);
  testWidgets(
    'Shift held during a touch drag does not turn its release into a toggle',
    (t) async {
      final source = sheet()
        ..cards.add(
          StudyCard(id: 'c', type: 'text', layer: 'main', rect: _card),
        );
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final at =
          t.getTopLeft(find.byKey(const ValueKey('study-card/c'))) +
          const Offset(80, 13);
      await t.tapAt(at, kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      final g = await t.startGesture(at);
      await t.pump(const Duration(milliseconds: 650));
      await g.moveBy(const Offset(40, 1));
      await t.pump();
      await g.up();
      await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await t.pumpAndSettle();
      expect(d.cards.single.rect, _card.shift(const Offset(40, 0)));
      expect(d.debugUndoDepth, 1);
      await fixture.close(t);
    },
    variant: desktop,
  );

  for (final action in ['escape', 'undo', 'nearby']) {
    testWidgets('box-selected ink follows $action at the visible stroke', (
      t,
    ) async {
      final source = sheet()..strokes.add(stroke('ink'));
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      Future<void> drag(Offset from, Offset delta) async {
        final g = await t.startGesture(
          origin + from,
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(delta);
        await g.up();
        await t.pumpAndSettle();
      }

      await drag(const Offset(272, 320), const Offset(250, 86));

      if (action == 'escape') {
        await t.sendKeyEvent(LogicalKeyboardKey.escape);
        await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await t.pumpAndSettle();
        expect(d.strokes.single.points.first.p, const Offset(300, 350));
        expect(d.debugUndoDepth, 0);
        await fixture.close(t);
        return;
      }
      if (action == 'undo') {
        await drag(const Offset(410, 350), const Offset(0, 80));
        expect(d.strokes.single.points.first.p, const Offset(300, 430));
        await _history(t);
        expect(d.strokes.single.points.first.p, const Offset(300, 350));
      }
      await drag(
        Offset(410, action == 'nearby' ? 354 : 350),
        const Offset(88, 41),
      );
      expect(d.strokes.single.points.first.p, const Offset(388, 391));
      expect(d.debugUndoDepth, 1);
      await fixture.close(t);
    }, variant: desktop);
  }

  testWidgets(
    'Alt click tolerates hand jitter but a real drag can return to its origin',
    (t) async {
      final source = sheet()
        ..cards.add(
          StudyCard(id: 'c', type: 'text', layer: 'main', rect: _card),
        );
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final start =
          t.getTopLeft(find.byKey(const ValueKey('study-card/c'))) +
          const Offset(77, 15);
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      final g = await t.startGesture(start, kind: PointerDeviceKind.mouse);
      await g.moveBy(const Offset(1, -1));
      await t.pump();
      await g.up();
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await t.pumpAndSettle();
      expect(d.cards, hasLength(1));
      expect(d.debugUndoDepth, 0);
      final real = await t.startGesture(start, kind: PointerDeviceKind.mouse);
      await real.moveBy(const Offset(40, 30));
      await real.moveTo(start + const Offset(1, 1));
      await real.up();
      await t.pumpAndSettle();
      expect(d.cards.single.rect, _card.shift(const Offset(1, 1)));
      expect(d.debugUndoDepth, 1);
      await fixture.close(t);
    },
    variant: desktop,
  );

  testWidgets(
    'seeded drag, jitter, pointer cancel, focus loss, Escape, undo and redo preserve anchored ink',
    (t) async {
      const seed = int.fromEnvironment('CANVAS_SEED', defaultValue: 28371);
      final random = Random(seed);
      final source = sheet()
        ..cards.add(
          StudyCard(id: 'c', type: 'text', layer: 'main', rect: _card),
        )
        ..strokes.add(
          StudyStroke(
            id: 'attached',
            anchor: 'c',
            layer: 'main',
            width: 2,
            color: 0xff333333,
            points: const [InkPoint(Offset(330, 380), .8)],
          ),
        );
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final back = <Offset>[], forward = <Offset>[];
      var at = Offset.zero;
      for (var i = 0; i < 120; i++) {
        final action = random.nextInt(8);
        final trace = 'seed=$seed step=$i action=$action';
        if (action == 0 || action == 1) {
          final from = action == 0 ? back : forward;
          final to = action == 0 ? forward : back;
          if (from.isNotEmpty) {
            to.add(at);
            at = from.removeLast();
          }
          await _history(t, redo: action == 1);
        } else {
          final start = origin + _card.topLeft + at + const Offset(80, 13);
          final g = await t.startGesture(start, kind: PointerDeviceKind.mouse);
          final delta = action == 2
              ? const Offset(1, 0)
              : Offset(
                  random.nextBool() ? 16 : -16,
                  random.nextBool() ? 9 : -9,
                );
          await g.moveBy(delta);
          await t.pump(const Duration(milliseconds: 16));
          expect(d.cards.single.rect, _card.shift(at), reason: trace);
          if (action == 3) {
            await g.cancel();
          } else {
            if (action == 4) await t.sendKeyEvent(LogicalKeyboardKey.escape);
            if (action == 5) {
              t.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.inactive,
              );
              await t.pump();
              t.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
            }
            await g.up();
            if (action > 5) {
              back.add(at);
              if (back.length > 40) back.removeAt(0);
              forward.clear();
              at += delta;
            }
          }
        }
        await t.pump();
        expect(d.cards.single.rect, _card.shift(at), reason: trace);
        expect(
          d.strokes.single.points.single.p,
          const Offset(330, 380) + at,
          reason: trace,
        );
        expect(d.debugUndoDepth, back.length, reason: trace);
        expect(d.canRedo, forward.isNotEmpty, reason: trace);
      }
      await fixture.close(t);
    },
    variant: desktop,
  );
}
