import 'package:coursive/features/study_canvas/canvas_camera_motion.dart';
import 'package:coursive/features/study_canvas/canvas_dynamics.dart';
import 'package:coursive/features/study_canvas/canvas_pointer_contacts.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart' show sheet;

void main() {
  test('a duplicate stop leaves the forward path intact', () {
    const a = (Offset.zero, 1.0), b = (Offset.zero, 2.0), c = (Offset.zero, 3.0);
    final trail = ViewTrail()..remember(a)..remember(b);
    expect(trail.visit(c, forward: false), b);
    trail.remember(a);
    expect(trail.visit(b, forward: true), c);
  });
  testWidgets('continuous wheel, rapid notch reversal and 120 Hz cursor lock', (
    t,
  ) async {
    final camera = CameraController(t, () {});
    final d = sheet();
    addTearDown(camera.dispose);
    addTearDown(d.dispose);
    const focus = Offset(711.125, 400.875);
    void wheel(double dy) => camera.wheel(
      d,
      focus,
      Offset(0, dy),
      windows: true,
      zooming: true,
      reduceMotion: false,
      isCurrent: () => true,
    );
    wheel(-2.5);
    expect(camera.fly.isAnimating, false);
    expect(d.zoom, closeTo(1.0050125, .00001));
    wheel(-120);
    await t.pump();
    await t.pump(const Duration(milliseconds: 16));
    final high = d.zoom;
    wheel(120);
    expect(d.zoom, lessThan(high));
    var drift = 0.0;
    for (var i = 0; i < 34; i++) {
      await t.pump(const Duration(microseconds: 8333));
      final error = (focus * d.zoom + d.camera - focus).distance;
      if (error > drift) drift = error;
    }
    expect(drift, lessThan(.00001));
    expect(camera.fly.isAnimating, false);
    expect(d.canUndo, false);
  });
  testWidgets(
    'flight lands exactly after a retarget, interrupt and reduced motion',
    (t) async {
      final d = sheet(), camera = CameraController(t, () {});
      addTearDown(camera.dispose);
      addTearDown(d.dispose);
      void go(double x, double z, {bool reduce = false}) => camera.flyTo(
        d,
        Offset(x, 20),
        z,
        reduceMotion: reduce,
        isCurrent: () => true,
      );
      go(800, 4);
      await t.pump();
      await t.pump(const Duration(milliseconds: 48));
      final mid = d.zoom;
      expect(mid, inExclusiveRange(1, 4));
      go(-600, .25);
      expect(d.zoom, closeTo(mid, 1e-8));
      await t.pumpAndSettle();
      expect((d.camera, d.zoom), (const Offset(-600, 20), .25));
      go(0, 1);
      await t.pump();
      await t.pump(const Duration(milliseconds: 32));
      camera.interrupt();
      final stopped = (d.camera, d.zoom);
      await t.pumpAndSettle();
      expect((d.camera, d.zoom), stopped);
      go(430, 2, reduce: true);
      expect((d.camera, d.zoom), (const Offset(430, 20), 2.0));
      expect(camera.fly.isAnimating, false);
      expect(
        camera.visit(
          d,
          forward: false,
          reduceMotion: true,
          isCurrent: () => true,
        ),
        true,
      );
      expect((d.camera, d.zoom), stopped);
      camera.visit(d, forward: true, reduceMotion: true, isCurrent: () => true);
      expect(d.zoom, 2);
      expect(d.canUndo, false);
    },
  );
  test('reader pan already consumed never replays into a pinch', () {
    final a = CanvasGestureArbiter(editing: () => false);
    addTearDown(a.dispose);
    const focus = Offset(400, 500);
    a.beginTrackpad(
      const PointerPanZoomStartEvent(position: focus),
      Offset.zero,
      1,
      reading: true,
    );
    expect(
      a.updateTrackpad(
        const PointerPanZoomUpdateEvent(position: focus, pan: Offset(0, 85)),
      ),
      isNull,
    );
    final target = a.updateTrackpad(
      const PointerPanZoomUpdateEvent(
        position: focus,
        pan: Offset(2, 87),
        scale: 1.2,
      ),
    );
    expect(target, (focus, focus + const Offset(2, 2), 1.2));
  });
  test('view trail is bounded, branches and ignores coalesced samples', () {
    final trail = ViewTrail();
    for (var i = 0; i < 120; i++) {
      trail.remember((Offset(i.toDouble(), 0), 1));
    }
    for (var i = 0; i < 32; i++) {
      expect(
        trail.visit((const Offset(200, 0), 1), forward: false)?.$1.dx,
        119 - i,
      );
    }
    expect(trail.visit((Offset.zero, 1), forward: false), isNull);
    trail.remember((Offset.zero, 1), continuous: Duration.zero);
    trail.remember((
      const Offset(10, 0),
      1,
    ), continuous: const Duration(milliseconds: 20));
    expect(trail.visit((Offset.zero, 2), forward: true), isNull);
    expect(trail.visit((Offset.zero, 2), forward: false)?.$1, Offset.zero);
  });
}
