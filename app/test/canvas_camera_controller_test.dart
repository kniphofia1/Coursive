import 'package:coursive/features/study_canvas/canvas_camera_motion.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/transient_transform_layer.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

class _Frames extends ChangeNotifier {
  bool get listening => hasListeners;
  void publish() => notifyListeners();
}

void main() {
  testWidgets('coincident touches pan until the pinch has a usable span', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    const world = Offset(600, 480);
    final at = t.getTopLeft(find.byKey(const ValueKey('study-input'))) + world;
    final a = await t.startGesture(at, pointer: 21);
    final b = await t.startGesture(at, pointer: 22);
    for (final dx in [
      .25,
      .5,
      for (double step = 1; step <= 2 * kScaleSlop; step++) step,
      3 * kScaleSlop,
    ]) {
      await b.moveTo(at + Offset(dx, 0));
      expect(d.zoom, dx > 2 * kScaleSlop ? 1.5 : 1, reason: 'span $dx');
      expect(d.camera + world * d.zoom, world + Offset(dx / 2, 0));
    }
    await a.cancel();
    await b.up();
    expect(d.zoom, 1);
    expect(d.camera, Offset.zero);
    await fixture.close(t);
  });

  testWidgets('only the active trackpad can move or finish its camera', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final d = key.currentState!.document!;
    const at = Offset(700, 470);
    final first = await t.createGesture(kind: PointerDeviceKind.trackpad);
    final other = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await first.panZoomStart(at);
    await first.panZoomUpdate(at, pan: const Offset(13, 8));
    await other.panZoomStart(at);
    await other.panZoomUpdate(at, scale: 1.2);
    final afterForeignUpdate = (d.camera, d.zoom);
    await other.panZoomEnd();
    await first.panZoomUpdate(at, pan: const Offset(29, 16));
    await first.panZoomEnd();
    expect(afterForeignUpdate, (const Offset(13, 8), 1.0));
    expect(d.camera, const Offset(29, 16));
    expect(d.canUndo, isFalse);
    await fixture.close(t);
  });

  testWidgets('system cancel restores a trackpad view and releases the wheel', (
    t,
  ) async {
    final doc = sheet()
      ..camera = const Offset(-32, 6)
      ..zoom = .75;
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    final d = key.currentState!.document!;
    final original = (d.camera, d.zoom);
    const at = Offset(700, 470);
    final pad = TestPointer(81, PointerDeviceKind.trackpad);
    await t.sendEventToBinding(pad.panZoomStart(at));
    await t.sendEventToBinding(pad.panZoomUpdate(at, scale: 1.6));
    await t.pump();
    expect(d.zoom, closeTo(1.2, .001));
    await t.sendEventToBinding(const PointerCancelEvent(pointer: 81));
    await t.pump();
    final cancelled = (d.camera, d.zoom);
    await t.sendEventToBinding(
      const PointerScrollEvent(
        position: at,
        kind: PointerDeviceKind.mouse,
        scrollDelta: Offset(0, 15),
      ),
    );
    expect(cancelled, original);
    expect(d.camera, original.$1 - const Offset(0, 15));
    expect(d.canUndo, isFalse);
    await fixture.close(t);
  });

  testWidgets('world rebinds origin and document and detaches its clock', (
    t,
  ) async {
    final a = _Frames(), b = _Frames();
    final first = sheet(), second = sheet()..zoom = 2;
    const body = SizedBox(key: ValueKey('world'));
    final world = find.byKey(body.key!);
    Future<void> render(_Frames frames, StudyDocument doc, Offset at) =>
        t.pumpWidget(
          TransientTransformLayer.camera(
            camera: frames,
            document: doc,
            origin: at,
            child: body,
          ),
        );
    await render(a, first, Offset.zero);
    expect(a.listening, isTrue);
    const origin = Offset(-21, -15);
    await render(a, second, origin);
    expect(t.getTopLeft(world), origin * 2);
    second.camera = const Offset(12, 14);
    a.publish();
    await t.pump();
    expect(t.getTopLeft(world), origin * 2 + second.camera);
    await render(b, second, Offset.zero);
    expect(a.listening, isFalse);
    expect(b.listening, isTrue);
    expect(t.getTopLeft(world), second.camera);
    await t.pumpWidget(const SizedBox());
    expect(b.listening, isFalse);
    a.dispose();
    b.dispose();
    first.dispose();
    second.dispose();
  });
  testWidgets(
    'restored zoom stays mounted while the world pans at display precision',
    (t) async {
      final source = sheet()
        ..zoom = .75
        ..cards.add(
          StudyCard(
            id: 'a',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(240, 210, 420, 230),
            text: 'Camera',
          ),
        );
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      final card = find.byKey(const ValueKey('study-card/a'));
      final percent = find.text('75%');
      final label = t.widget(percent);
      final initial = t.getTopLeft(card);
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final trackpad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      final focus = origin + const Offset(740, 430);
      await trackpad.panZoomStart(focus);
      for (var i = 1; i <= 6; i++) {
        final delta = Offset(-2.25 * i, -1.5 * i);
        await trackpad.panZoomUpdate(focus, pan: delta);
        await t.pump();
        expect(t.getTopLeft(card), initial + delta);
        expect(t.widget(percent), same(label));
      }
      await trackpad.panZoomUpdate(focus, scale: 1.2);
      await t.pump();
      expect(find.text('90%'), findsOneWidget);
      final d = key.currentState!.document!;
      expect(
        (t.getTopLeft(card) -
                origin -
                d.camera -
                d.cards.single.rect.topLeft * d.zoom)
            .distance,
        lessThan(.001),
      );
      await trackpad.panZoomEnd();
      await fixture.close(t);
    },
  );

  testWidgets(
    'mixed wheel, modifier and trackpad input publishes once with a stable focus',
    (t) async {
      final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
      final d = key.currentState!.document!;
      var frames = 0;
      key.currentState!.cameraUpdates.addListener(() => frames++);
      const focus = Offset(740.25, 438.75);
      final position =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) + focus;
      Future<void> wheel(Offset delta) => t.sendEventToBinding(
        PointerScrollEvent(
          position: position,
          scrollDelta: delta,
          kind: PointerDeviceKind.mouse,
        ),
      );
      for (var i = 0; i < 24; i++) {
        await wheel(const Offset(.125, .25));
      }
      expect(d.camera, const Offset(-3, -6));
      final world = (focus - d.camera) / d.zoom;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      for (var i = 0; i < 100; i++) {
        await wheel(const Offset(0, -1.5));
      }
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(d.zoom, greaterThan(1.3));
      expect((world * d.zoom + d.camera - focus).distance, lessThan(.001));
      final trackpad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await trackpad.panZoomStart(position);
      for (var i = 1; i <= 10; i++) {
        await trackpad.panZoomUpdate(
          position,
          scale: 1 + i * .01,
          pan: Offset(i * .5, -i * .5),
        );
      }
      await trackpad.panZoomEnd();
      expect(frames, 0);
      await t.pump();
      expect(frames, 1);
      expect(
        (world * d.zoom + d.camera - focus - const Offset(5, -5)).distance,
        lessThan(.001),
      );
      final end = d.camera;
      await t.pump(const Duration(milliseconds: 200));
      expect(d.camera, end);
      await fixture.close(t);
    },
  );

  testWidgets(
    'only raw Android and iOS finger pans glide, any new input brakes and dispose cancels pending work',
    (t) async {
      for (final platform in [
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.android,
      ]) {
        final d = sheet();
        var frames = 0;
        final camera = CameraController(t, () => frames++);
        camera.beginPan(const PointerDownEvent(), platform);
        for (var i = 1; i < 9; i++) {
          camera.sample(
            PointerMoveEvent(
              position: Offset(i * 10.0, 0),
              timeStamp: Duration(milliseconds: i * 10),
            ),
          );
        }
        camera.endPan(
          d,
          const PointerUpEvent(timeStamp: Duration(milliseconds: 82)),
          reduceMotion: false,
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 16));
        if (platform == TargetPlatform.android || platform == TargetPlatform.iOS) {
          expect(d.camera.dx, greaterThan(10));
        } else {
          expect(d.camera, Offset.zero);
        }
        camera.zoomBy(d, const Offset(0, 0), 1.1);
        final stopped = d.camera;
        await t.pump(const Duration(milliseconds: 120));
        expect(d.camera, stopped);
        camera.position(d, Offset.zero);
        final before = frames;
        camera.dispose();
        await t.pump();
        expect(frames, before);
      }
    },
  );
}
