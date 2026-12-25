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
    for (var i = 0; i < 2; i++)
      StudyCard(
        id: 'c$i',
        type: 'text',
        rect: Rect.fromLTWH(180 + 500.0 * i, 180, 340, 220),
        layer: 'main',
        text: 'hello',
      ),
  ]);

class _NudgeWatch extends Stopwatch {
  @override
  int elapsedMilliseconds = 0;
  @override
  void reset() => elapsedMilliseconds = 0;
}

void main() {
  testWidgets(
    'Space ends a held drag immediately and middle pan does not draw',
    (t) async {
      final source = scene();
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final start =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
          const Offset(760, 620);
      for (final name in ['pen', 'region', 'select']) {
        await t.tap(find.byKey(ValueKey('study-tool-$name')));
        await t.pumpAndSettle();
        final before = d.camera;
        await t.sendKeyDownEvent(LogicalKeyboardKey.space);
        final m = await t.startGesture(start, kind: PointerDeviceKind.mouse);
        await m.moveBy(const Offset(24, 10));
        await t.pump();
        expect(d.camera, before + const Offset(24, 10));
        await t.sendKeyUpEvent(LogicalKeyboardKey.space);
        await m.moveBy(const Offset(100, 50));
        await m.up();
        await t.pumpAndSettle();
        expect(d.camera, before + const Offset(24, 10));
        final middle = await t.startGesture(
          start,
          kind: PointerDeviceKind.mouse,
          buttons: kMiddleMouseButton,
        );
        await middle.moveBy(const Offset(-24, -10));
        await middle.up();
        await t.pumpAndSettle();
        expect(d.camera, before);
        expect(d.strokes, isEmpty);
        expect(d.canUndo, isFalse);
      }
      await fixture.close(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'Shift+1 frames rotated material and Shift+2 fits only the selection',
    (t) async {
      final source = scene();
      source.cards.last.rotation = .67;
      source.cards.last.rect = source.cards.last.rect.shift(
        const Offset(1940, 400),
      );
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final viewport =
          Offset.zero & t.getSize(find.byKey(const ValueKey('study-input')));
      await t.tapAt(
        t.getTopLeft(find.byKey(const ValueKey('study-card/c0'))) +
            const Offset(100, 15),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      Future<void> shortcut(LogicalKeyboardKey digit) async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await t.sendKeyEvent(digit);
        await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await t.pumpAndSettle();
      }

      await shortcut(LogicalKeyboardKey.digit1);
      final full = d.zoom;
      for (final card in d.cards) {
        for (final p in card.corners) {
          expect(viewport.contains(p * d.zoom + d.camera), true);
        }
      }
      await shortcut(LogicalKeyboardKey.digit2);
      expect(d.zoom, greaterThan(full));
      expect(d.canUndo, isFalse);
      await fixture.close(t);
    },
  );

  test('nudge never crosses a selection, receipt, undo, plugin or document boundary', () async {
    final d = scene();
    addTearDown(d.dispose);
    void shift(StudyDocument document, String id) {
      final s = StudyTransformSession(
        document,
        {id},
        {},
        pivot: Offset.zero,
        nudge: true,
      )..preview(translation: const Offset(1, 0));
      expect(s.commit(), true);
      s.dispose();
    }

    final timed = scene();
    addTearDown(timed.dispose);
    final watch = _NudgeWatch();
    timed.nudgeStopwatch = () => watch;
    shift(timed, 'c0');
    watch.elapsedMilliseconds = 800;
    shift(timed, 'c0');
    expect(timed.debugUndoDepth, 1);
    watch.elapsedMilliseconds = 801;
    shift(timed, 'c0');
    expect(timed.debugUndoDepth, 2);
    await timed.undo();
    expect(timed.cards.first.rect.left, 182);

    for (var i = 0; i < 90; i++) {
      shift(d, 'c0');
    }
    expect(d.debugUndoDepth, 1);
    await d.undo();
    expect(d.cards.first.rect.left, 180);
    d.redo();
    expect(d.cards.first.rect.left, 270);
    shift(d, 'c0');
    shift(d, 'c1');
    expect(d.debugUndoDepth, 3);
    d.addReceiptUndo('agent', 1, () async {});
    shift(d, 'c1');
    expect(d.debugUndoDepth, 5);
    d.pluginRevision++;
    shift(d, 'c1');
    expect(d.debugUndoDepth, 6);
    final fresh = scene();
    addTearDown(fresh.dispose);
    fresh.inheritUndo(d, keepSnapshots: true);
    shift(fresh, 'c1');
    expect(fresh.debugUndoDepth, 7);
  });

  testWidgets(
    'a repeated arrow moves anchored ink, fit and history leave one Undo',
    (t) async {
      final doc = scene()
        ..strokes.add(
          StudyStroke(
            id: 'ink',
            layer: 'main',
            anchor: 'c0',
            width: 2,
            color: 0xff334455,
            points: const [InkPoint(Offset(273, 250), .5)],
          ),
        );
      final key = await fixture.open(
        t,
        fixture.FixtureApi(doc.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final card = find.byKey(const ValueKey('study-card/c0'));
      await t.tapAt(
        t.getTopLeft(card) + const Offset(80, 14),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      for (int i = 0; i < 60; i++) {
        expect(
          key.currentState!.handleKey(
            KeyRepeatEvent(
              logicalKey: LogicalKeyboardKey.arrowRight,
              physicalKey: PhysicalKeyboardKey.arrowRight,
              timeStamp: Duration(milliseconds: i * 18),
            ),
          ),
          true,
        );
      }
      await t.pumpAndSettle();
      expect(d.cards.first.rect.left, 240);
      expect(d.strokes.single.points.first.p.dx, 333);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.pumpAndSettle();
      expect(d.zoom, 1.5);
      await t.sendKeyEvent(LogicalKeyboardKey.digit0);
      await t.pumpAndSettle();
      expect(d.zoom, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await t.pumpAndSettle();
      expect(d.zoom, 1.5);
      await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await t.pumpAndSettle();
      expect(d.zoom, 1);
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.strokes.single.points.first.p.dx, 273);
      await fixture.close(t);
      doc.dispose();
    },
  );
}
