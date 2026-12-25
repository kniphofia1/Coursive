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
}
