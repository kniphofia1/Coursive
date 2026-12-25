import 'dart:math';

import 'package:coursive/features/study_canvas/canvas_camera_motion.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets('two quick backs then forward restore the middle stop', (
    t,
  ) async {
    final camera = CameraController(t, () {}), d = sheet();
    addTearDown(camera.dispose);
    addTearDown(d.dispose);
    for (final x in [100.0, 200.0]) {
      camera.flyTo(
        d,
        Offset(x, 0),
        1,
        reduceMotion: true,
        isCurrent: () => true,
      );
    }
    for (final forward in [false, false, true]) {
      expect(
        camera.visit(
          d,
          forward: forward,
          reduceMotion: false,
          isCurrent: () => true,
        ),
        isTrue,
      );
    }
    await t.pumpAndSettle();
    expect(d.camera, const Offset(100, 0));
  });

  for (final kind in ['keys', 'wheel', 'notch']) {
    testWidgets('zoom limits keep forward history with $kind', (t) async {
      for (final z in [.05, 8.0]) {
        final camera = CameraController(t, () {}), d = sheet()..zoom = z;
        addTearDown(camera.dispose);
        addTearDown(d.dispose);
        camera.flyTo(
          d,
          const Offset(80, 0),
          1,
          reduceMotion: true,
          isCurrent: () => true,
        );
        bool visit(bool forward) => camera.visit(
          d,
          forward: forward,
          reduceMotion: true,
          isCurrent: () => true,
        );
        expect(visit(false), isTrue);
        const focus = Offset(700.5, 310.75);
        if (kind == 'keys') {
          camera.zoomBy(d, focus, z < 1 ? .8 : 1.2);
        } else {
          camera.wheel(
            d,
            focus,
            Offset(0, z < 1 ? 120 : -120),
            windows: kind == 'notch',
            zooming: true,
            reduceMotion: false,
            isCurrent: () => true,
          );
        }
        await t.pumpAndSettle();
        expect((d.camera, d.zoom), (Offset.zero, z));
        expect(visit(true), isTrue, reason: 'zoom $z');
        expect(d.camera, const Offset(80, 0));
      }
    });
  }

  testWidgets('cancelled pan and pinch do not erase a return journey', (
    t,
  ) async {
    final source = sheet();
    addTearDown(source.dispose);
    final key = await fixture.open(
      t,
      fixture.FixtureApi(source.json()),
      notebook: true,
    );
    final d = key.currentState!.document!;
    const p = Offset(730, 570);
    final move = await t.startGesture(
      p,
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await move.moveBy(const Offset(80, 30));
    await move.up();
    await t.pumpAndSettle();
    final target = (d.camera, d.zoom);
    expect(d.camera, isNot(Offset.zero));
    await t.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
    await t.pumpAndSettle();
    expect(d.camera, Offset.zero);
    final pad = TestPointer(81, PointerDeviceKind.trackpad);
    await t.sendEventToBinding(pad.panZoomStart(p));
    await t.sendEventToBinding(pad.panZoomUpdate(p, scale: 1.3));
    await t.sendEventToBinding(const PointerCancelEvent(pointer: 81));
    final finger = await t.startGesture(p);
    await finger.moveBy(const Offset(30, -10));
    await finger.cancel();
    await t.pumpAndSettle();
    expect((d.camera, d.zoom), (Offset.zero, 1.0));
    await t.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await t.pumpAndSettle();
    expect((d.camera, d.zoom), target);
    await fixture.close(t);
  });

  testWidgets('seeded rapid navigation follows the discrete list of visits', (
    t,
  ) async {
    const seed = int.fromEnvironment('CANVAS_SEED', defaultValue: 12019);
    final rng = Random(seed);
    final d = sheet(), camera = CameraController(t, () {});
    addTearDown(camera.dispose);
    addTearDown(d.dispose);
    final stops = [
      (Offset.zero, 1.0),
      for (int i = 1; i < 48; i++) (Offset(8.5 * i, -13.0 * i), .2 + i / 10),
    ];
    for (final stop in stops.skip(1)) {
      camera.flyTo(
        d,
        stop.$1,
        stop.$2,
        reduceMotion: true,
        isCurrent: () => true,
      );
    }
    var index = stops.length - 1;
    for (var i = 0; i < 1000; i++) {
      final forward = rng.nextBool();
      final proposed = index + (forward ? 1 : -1);
      final available =
          proposed >= stops.length - 33 && proposed < stops.length;
      final immediate = rng.nextInt(6) == 0;
      final moved = camera.visit(
        d,
        forward: forward,
        reduceMotion: immediate,
        isCurrent: () => true,
      );
      final trace = 'seed=$seed step=$i index=$index forward=$forward';
      expect(moved, available, reason: trace);
      if (moved) index = proposed;
      if (rng.nextInt(3) == 0) {
        await t.pump(Duration(milliseconds: rng.nextInt(70)));
      }
      if (moved && immediate || i == 999) {
        await t.pumpAndSettle();
        expect((d.camera, d.zoom), stops[index], reason: trace);
      }
    }
    expect(d.canUndo, isFalse);
  });
}
