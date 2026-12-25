import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets(
    'unused player bindings pass through and holding zoom adds one stop',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi(sheet().json()),
        notebook: true,
      );
      final state = key.currentState!;
      final d = state.document!;
      bool press(LogicalKeyboardKey key, PhysicalKeyboardKey physical) =>
          state.handleKey(
            KeyDownEvent(
              logicalKey: key,
              physicalKey: physical,
              timeStamp: Duration.zero,
            ),
          );
      expect(press(LogicalKeyboardKey.keyF, PhysicalKeyboardKey.keyF), isFalse);
      expect(
        press(LogicalKeyboardKey.bracketLeft, PhysicalKeyboardKey.bracketLeft),
        isFalse,
      );
      expect(
        press(
          LogicalKeyboardKey.bracketRight,
          PhysicalKeyboardKey.bracketRight,
        ),
        isFalse,
      );
      final before = d.zoom;
      expect(
        press(LogicalKeyboardKey.equal, PhysicalKeyboardKey.equal),
        isTrue,
      );
      for (var i = 0; i < 40; i++) {
        state.handleKey(
          KeyRepeatEvent(
            logicalKey: LogicalKeyboardKey.equal,
            physicalKey: PhysicalKeyboardKey.equal,
            timeStamp: Duration(milliseconds: i * 20),
          ),
        );
      }
      await t.pumpAndSettle();
      expect(d.zoom, closeTo(before * 1.2, .00001));
      expect(
        press(LogicalKeyboardKey.bracketLeft, PhysicalKeyboardKey.bracketLeft),
        isTrue,
      );
      await t.pumpAndSettle();
      expect(d.zoom, before);
      expect(
        press(LogicalKeyboardKey.bracketLeft, PhysicalKeyboardKey.bracketLeft),
        isFalse,
      );
      await fixture.close(t);
    },
  );

  testWidgets('fit keeps an unpinned drawer open on a narrow viewport', (
    t,
  ) async {
    final drawerKey = await fixture.open(
      t,
      fixture.FixtureApi(sheet().json()),
      notebook: true,
    );
    t.view.physicalSize = const Size(680, 900);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('drawer-capsule')));
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('canvas-drawer'));
    expect(t.getSize(drawer).width, greaterThan(340));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    expect(
      drawerKey.currentState!.handleKey(
        const KeyDownEvent(
          logicalKey: LogicalKeyboardKey.digit1,
          physicalKey: PhysicalKeyboardKey.digit1,
          timeStamp: Duration.zero,
        ),
      ),
      isTrue,
    );
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(drawer, findsOneWidget);
    await fixture.close(t);
  });

  testWidgets(
    'pan and pinch commit one view each, cancellation keeps forward history',
    (t) async {
      final key = await fixture.open(
        t,
        fixture.FixtureApi(sheet().json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      final at = t.getCenter(find.byKey(const ValueKey('study-input')));
      final start = (d.camera, d.zoom);
      final pan = await t.startGesture(at);
      await pan.moveBy(const Offset(71, 21));
      await pan.up();
      await t.pumpAndSettle();
      final moved = (d.camera, d.zoom);
      expect(moved, isNot(start));
      final first = await t.startGesture(at);
      final second = await t.startGesture(at + const Offset(130, 0));
      await second.moveBy(const Offset(68, 0));
      await second.up();
      await first.up();
      await t.pumpAndSettle();
      final zoom = d.zoom;
      expect(zoom, greaterThan(start.$2));
      Future<void> visit(LogicalKeyboardKey k) async {
        await t.sendKeyEvent(k);
        await t.pumpAndSettle();
      }

      await visit(LogicalKeyboardKey.bracketLeft);
      expect((d.camera, d.zoom), moved);
      final cancelled = await t.startGesture(at);
      await cancelled.moveBy(const Offset(55, 0));
      await cancelled.cancel();
      await t.pumpAndSettle();
      expect((d.camera, d.zoom), moved);
      await visit(LogicalKeyboardKey.bracketRight);
      expect(d.zoom, zoom);
      await visit(LogicalKeyboardKey.bracketLeft);
      await visit(LogicalKeyboardKey.bracketLeft);
      expect((d.camera, d.zoom), start);
      await fixture.close(t);
    },
  );
}
