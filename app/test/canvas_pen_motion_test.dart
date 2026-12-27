import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/canvas_ink_gesture.dart';
import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/canvas_pen_motion.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

void main() {
  test('screen speed controls smoothing, an abrupt stop and right turn reject extrapolation', () {
    final motion = PenMotion()..reset(Offset.zero, Duration.zero);
    final slow = motion.response(
      const Offset(1, 0),
      const Duration(milliseconds: 24),
      1,
      .7,
    );
    expect(motion.accepts(const Offset(5, 0), Offset.zero), false);
    final fast = motion.response(
      const Offset(21, 0),
      const Duration(milliseconds: 32),
      1,
      .7,
    );
    expect(fast, greaterThan(slow));
    expect(fast, greaterThan(.95));
    expect(motion.accepts(const Offset(10, 0), Offset.zero), true);
    expect(motion.accepts(const Offset(9, 0), const Offset(10, 0)), false);
    expect(motion.accepts(const Offset(-4, 0), Offset.zero), false);
    motion.response(
      const Offset(21, 20),
      const Duration(milliseconds: 40),
      1,
      .7,
    );
    expect(motion.accepts(const Offset(0, 5), Offset.zero), false);
    motion.response(
      const Offset(21, 20),
      const Duration(milliseconds: 50),
      1,
      .7,
    );
    expect(motion.accepts(const Offset(0, 1), Offset.zero), false);
  });
  test('a forecast never crosses the save, undo and redo boundaries', () async {
    final d = sheet(), g = CanvasInkGesture();
    addTearDown(d.dispose);
    addTearDown(g.dispose);
    g.begin(
      d,
      const InkPoint(Offset.zero, .7),
      surface: '',
      preset: const StudyBrush(),
      size: 2,
      argb: 0xff111111,
      highlighter: false,
    );
    g.append(
      d,
      const Offset(25, 5),
      .6,
      time: const Duration(milliseconds: 10),
    );
    const forecast = InkPoint(Offset(48, 5), .7);
    expect(g.tail([forecast]).last, same(forecast));
    g.append(d, const Offset(25, 5), .6, lift: true);
    d.addStroke(g.stroke(d));
    g.clear();
    final decoded = StudyDocument.fromJson(d.json());
    expect(decoded.strokes.single.points.last.p, const Offset(25, 5));
    decoded.dispose();
    await d.undo();
    expect(d.strokes, isEmpty);
    d.redo();
    expect(
      d.strokes.single.points.map((v) => v.p),
      isNot(contains(forecast.p)),
    );
  });

  testWidgets(
    '128 erase hits publish once, cancel and disposal stop future refreshes',
    (t) async {
      final pictures = CanvasInkPictures();
      for (int i = 0; i < 128; i++) {
        pictures.scheduleErase();
      }
      expect(pictures.eraseRevision.value, 0);
      await t.pump();
      expect(pictures.eraseRevision.value, 1);
      pictures.scheduleErase();
      pictures.endErase();
      await t.pump();
      expect(pictures.eraseRevision.value, 1);
      pictures.scheduleErase();
      pictures.dispose();
      await t.pump();
      expect(t.takeException(), isNull);
    },
  );

  test('first-stroke deletion releases its batch, reuses both neighbors and resets across documents', () async {
    final c = StudyViewportCulling(), d = sheet(), other = sheet();
    addTearDown(c.dispose);
    addTearDown(d.dispose);
    addTearDown(other.dispose);
    for (int i = 0; i < 192; i++) {
      d.strokes.add(
        StudyStroke(
          id: 's$i',
          layer: 'main',
          width: 2,
          color: 0xff000000,
          points: [InkPoint(Offset(i.toDouble(), 12), .5)],
        ),
      );
    }
    const view = Rect.fromLTWH(0, 0, 600, 440);
    c.layout(view, d);
    int count = 0;
    CanvasInkPictures.debugOnRecord = (_, _) => count++;
    addTearDown(() => CanvasInkPictures.debugOnRecord = null);
    void paint() {
      final recorder = ui.PictureRecorder();
      c.pictures.paint(Canvas(recorder), [
        for (final s in d.strokes) (s, false),
      ]);
      recorder.endRecording().dispose();
    }

    paint();
    expect(count, 3);
    d.checkpoint();
    d.strokes.removeAt(64);
    expect(c.pictures.length, 2);
    paint();
    expect(count, 4);
    expect(c.pictures.points, 191);
    await d.undo();
    expect(c.pictures.length, 0);
    paint();
    expect(c.pictures.length, 3);
    c.layout(view, other);
    expect(c.pictures.points, 0);
  });

  // Android reports the tool diameter, iOS the radius. The original
  // 72-pixel Android sample is a valid finger, even with a large size.
  for (final (platform, radius, pans) in [
    (TargetPlatform.android, 72.0, true),
    (TargetPlatform.android, 149.0, true),
    (TargetPlatform.iOS, 74.0, true),
    (TargetPlatform.iOS, 75.0, false),
  ]) {
    testWidgets('$platform contact at $radius respects palm boundaries', (
      t,
    ) async {
      final source = sheet();
      addTearDown(source.dispose);
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      final d = key.currentState!.document!;
      final at =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
          const Offset(630, 420);
      const delta = Offset(80, 20);
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 91,
          position: at,
          radiusMajor: radius,
          radiusMinor: 35,
        ),
      );
      await t.sendEventToBinding(
        PointerMoveEvent(pointer: 91, position: at + delta),
      );
      await t.sendEventToBinding(
        PointerUpEvent(pointer: 91, position: at + delta),
      );
      await t.pumpAndSettle();
      expect(d.camera, pans ? delta : Offset.zero);
      expect(d.zoom, 1);
      expect(d.strokes, isEmpty);
      expect(d.debugUndoDepth, 0);
      await fixture.close(t);
    }, variant: TargetPlatformVariant.only(platform));
  }

  for (final scenario in [
    'palm first',
    'pen first',
    'broad palm',
    'hover',
    'two fingers after lift',
    'tail',
    'button',
    'cancel',
    'focus loss',
    'third contact',
  ]) {
    testWidgets('Android contact sequence • $scenario', (t) async {
      final source = sheet();
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      final at =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
          const Offset(630, 420);
      const penKind = PointerDeviceKind.stylus;
      var strokes = 0;
      Future<TestGesture> finger(int id) =>
          t.startGesture(at + Offset(id * 60, 80), pointer: id);
      Future<TestGesture> write() =>
          t.startGesture(at, kind: penKind, pointer: 24);
      switch (scenario) {
        case 'palm first':
        case 'pen first':
          final first = scenario == 'palm first';
          final a = first ? await finger(1) : await write();
          if (first) await a.moveBy(const Offset(20, 16));
          final b = first ? await write() : await finger(2);
          await (first ? a : b).moveBy(const Offset(60, 0));
          await (first ? b : a).moveBy(const Offset(20, 8));
          await b.up();
          await a.up();
          strokes = 1;
        case 'broad palm':
          await t.sendEventToBinding(
            PointerDownEvent(
              pointer: 91,
              position: at,
              // Android reports a diameter. The first rejected span is 150.
              radiusMajor: 150,
              radiusMinor: 35,
            ),
          );
          await t.sendEventToBinding(
            PointerMoveEvent(pointer: 91, position: at + const Offset(80, 20)),
          );
          await t.sendEventToBinding(PointerUpEvent(pointer: 91, position: at));
          expect(d.zoom, 1);
        case 'hover':
          await t.sendEventToBinding(
            PointerHoverEvent(kind: penKind, position: at),
          );
          final palm = await finger(1);
          await palm.moveBy(const Offset(50, 8));
          await t.pump(const Duration(milliseconds: 180));
          await palm.moveBy(const Offset(20, 20));
          await palm.up();
        case 'two fingers after lift':
        case 'third contact':
          final pen = await write();
          await pen.up();
          strokes = 1;
          final a = await finger(1), b = await finger(4);
          final third = scenario == 'third contact' ? await finger(3) : null;
          await b.moveBy(const Offset(90, 0));
          expect(d.zoom, closeTo(1.5, 1e-6));
          await third?.up();
          await b.up();
          await a.up();
        case 'tail':
        case 'button':
          final eraser = await t.startGesture(
            at,
            kind: scenario == 'tail'
                ? PointerDeviceKind.invertedStylus
                : penKind,
            buttons: scenario == 'tail' ? kPrimaryButton : kPrimaryStylusButton,
          );
          await eraser.moveBy(const Offset(33, 0));
          await eraser.up();
          final pen = await write();
          await pen.up();
          strokes = 1;
        case 'cancel':
        case 'focus loss':
          final pen = await write();
          await pen.moveBy(const Offset(100, 20));
          if (scenario == 'cancel') {
            await pen.cancel();
          } else {
            t.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await pen.up();
            t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          }
      }
      await t.pumpAndSettle();
      expect(d.strokes.length, strokes);
      expect(d.debugUndoDepth, strokes);
      if (d.zoom == 1) {
        expect(d.camera, scenario == 'palm first' ? const Offset(20, 16) : Offset.zero);
      }
      if (strokes == 1) {
        expect(d.strokes.first.points.first.p, scenario == 'palm first' ? const Offset(610, 404) : const Offset(630, 420));
      }
      await fixture.close(t);
      source.dispose();
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
