import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets('tablet pinch rolls back on focus loss and ignores late events', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    final at =
        t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
        const Offset(600, 480);
    Future<void> finger(int pointer, Offset position) => t.sendEventToBinding(
      PointerDownEvent(
        pointer: pointer,
        position: position,
        radiusMajor: 80,
        radiusMinor: 48,
        size: .55,
      ),
    );
    final origin = (d.camera, d.zoom);
    await finger(71, at);
    await finger(72, at + const Offset(200, 0));
    await t.sendEventToBinding(
      PointerMoveEvent(pointer: 72, position: at + const Offset(250, 0)),
    );
    await t.pump();
    expect(d.zoom, closeTo(1.25, .00001));

    // Neither finger has delivered its up event when the app loses focus.
    key.currentState!.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await t.pump();
    expect((d.camera, d.zoom), origin);
    key.currentState!.didChangeAppLifecycleState(AppLifecycleState.resumed);
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(at);
    await pad.panZoomUpdate(at, pan: const Offset(35, 12));
    await t.sendEventToBinding(PointerCancelEvent(pointer: 71, position: at));
    await t.sendEventToBinding(
      PointerUpEvent(pointer: 72, position: at + const Offset(250, 0)),
    );
    await pad.panZoomUpdate(at, pan: const Offset(40, 20));
    await pad.panZoomEnd();
    await t.pump();
    expect(d.camera, origin.$1 + const Offset(40, 20));
    expect(d.zoom, origin.$2);
    expect(d.canUndo, isFalse);
    await fixture.close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('pinch handoff flings from only the remaining finger, then pen stops it', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    final at = t.getCenter(find.byKey(const ValueKey('study-input')));
    final left = await t.startGesture(at, pointer: 7);
    final right = await t.startGesture(at + const Offset(160, 0), pointer: 8);
    await right.moveBy(const Offset(80, 0));
    await right.up(timeStamp: const Duration(milliseconds: 10));
    final start = d.camera;
    for (var i = 1; i <= 6; i++) {
      await left.moveBy(const Offset(3, 0), timeStamp: Duration(milliseconds: 10 + 10 * i));
      await t.pump(const Duration(milliseconds: 10));
    }
    await left.up(timeStamp: const Duration(milliseconds: 71));
    expect(d.camera, start + const Offset(18, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(d.camera.dx, greaterThan(start.dx + 32));
    expect(d.camera.dy, closeTo(start.dy, 1e-8));
    expect(d.zoom, 1.5);
    final seen = d.camera;
    final pen = await t.startGesture(at, kind: PointerDeviceKind.stylus);
    await t.pump(const Duration(milliseconds: 125));
    expect(d.camera, seen);
    await pen.up();
    await fixture.close(t);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));

  testWidgets('after pen lift a distant touch pans immediately and a near touch passes slop', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    final at = t.getCenter(find.byKey(const ValueKey('study-input')));
    for (final far in [true, false]) {
      final pen = await t.startGesture(at, kind: PointerDeviceKind.stylus);
      await pen.up();
      final start = d.camera;
      final finger = await t.startGesture(at + Offset(far ? 230 : 20, 0));
      await finger.moveBy(const Offset(5, 0));
      expect(d.camera, far ? start + const Offset(5, 0) : start);
      await finger.moveBy(const Offset(25, 0));
      expect(d.camera, start + const Offset(30, 0));
      await finger.up();
    }
    await fixture.close(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
