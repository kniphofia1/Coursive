import 'dart:math' as math;

import 'package:coursive/core/stylus_contact.dart';
import 'package:coursive/features/player/pdf_dock.dart';
import 'package:coursive/features/study_canvas/canvas_ink_gesture.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/pdf_dock.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

void main() {
  test(
    '20,000 samples retain identity in bounded tails, predictions never commit',
    () {
      final g = CanvasInkGesture(), d = sheet();
      addTearDown(g.dispose);
      g.begin(
        d,
        const InkPoint(Offset.zero, .5),
        surface: '',
        preset: const StudyBrush(smoothing: 0),
        size: 3,
        argb: 0xff111111,
        highlighter: false,
      );
      const tip = InkPoint(Offset(30000, 40000), .9);
      for (var i = 1; i < 20000; i++) {
        g.append(d, Offset(i.toDouble(), 0), .7);
        final tail = g.tail([tip]);
        if (tail.length > 66 || !identical(tail.last, tip)) fail('tail at $i');
      }
      expect(g.points.length, 20000);
      final stroke = g.stroke(d);
      expect(stroke.points, same(g.points));
      for (var i = 0; i < g.prefix.length; i++) {
        expect(g.prefix[i].points.first, same(stroke.points[64 * i]));
        expect(g.prefix[i].points.last, same(stroke.points[64 * i + 64]));
      }
      g.clear();
      expect(stroke.points.last.p, const Offset(19999, 0));
      expect(g.prefix, isEmpty);
      expect(g.tail([]), isEmpty);
    },
  );

  test('highlighter appends one continuous path with no stale prediction', () {
    final g = CanvasInkGesture(), d = sheet();
    addTearDown(g.dispose);
    g.begin(
      d,
      const InkPoint(Offset.zero, .5),
      surface: '',
      preset: const StudyBrush(family: 'highlighter', smoothing: 0),
      size: 12,
      argb: 0xff111111,
      highlighter: true,
    );
    final path = g.markerPath([])!;
    for (var i = 1; i <= 4096; i++) {
      g.append(d, Offset(i.toDouble(), i.isEven ? 2 : 3), .5);
      expect(g.markerPath([]), same(path));
    }
    expect(
      g.markerPath([const InkPoint(Offset(5000, 0), .4)])!.getBounds().right,
      5000,
    );
    expect(g.markerPath([])!.getBounds().right, 4096);
    expect(g.prefix, isEmpty);
    expect(g.stroke(d).points.length, 4097);
    g.clear();
    expect(g.markerPath([]), isNull);
  });

  testWidgets(
    'blank, note and page strokes retain the input surface and card bodies',
    (t) async {
      final seed = sheet()
        ..cards.addAll([
          StudyCard(
            id: 'note',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(200, 200, 350, 320),
            text: 'A retained note',
          ),
          StudyCard(
            id: 'page',
            type: 'pdfdoc',
            layer: 'main',
            rect: const Rect.fromLTWH(650, 200, 350, 320),
            page: 2,
            pageCount: 4,
          ),
        ]);
      final key = await fixture.open(t, fixture.FixtureApi(seed.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final surface = find.byKey(const ValueKey('study-input'));
      final listener = t.widget(surface);
      final at = t.getTopLeft(surface);
      final note = find.text('A retained note', findRichText: true).first;
      final body = t.widget(note);
      final d = key.currentState!.document!;
      for (int i = 0; i < 18; i++) {
        final x = [1150.0, 320.0, 780.0][i % 3];
        final pen = await t.startGesture(
          at + Offset(x, 320.0 + i * 2),
          kind: PointerDeviceKind.stylus,
        );
        await t.pump();
        await pen.moveBy(const Offset(42, 8));
        await pen.up();
        await t.pump();
        expect(t.widget(surface), same(listener));
        expect(t.widget(note), same(body));
        expect(d.strokes.last.anchor, ['', 'note', 'page'][i % 3]);
      }
      expect(d.strokes.length, 18);
      await fixture.close(t);
    },
  );

  testWidgets(
    'PDF pen uses pencil response, side button erases and a stationary default sample stays ink',
    (t) async {
      final pdf = TestPDF();
      addTearDown(pdf.close);
      const brush = StudyBrush(family: 'pencil');
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PDFDock(
              pdf: pdf,
              singlePage: 1,
              penWidth: 3,
              brush: brush,
              pressureThreshold: .8,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final surface = find.byKey(const ValueKey('pdf-committed-ink'));
      final start = t.getCenter(surface);
      Future<void> contact(
        int id, {
        int buttons = 0,
        double pressure = 1.0,
      }) async {
        await t.sendEventToBinding(
          PointerDownEvent(
            pointer: id,
            kind: PointerDeviceKind.stylus,
            position: start,
            pressure: pressure,
            pressureMin: pressure == 1 ? 1 : 0,
            tilt: math.pi / 2,
            buttons: buttons,
          ),
        );
        await t.pump(const Duration(milliseconds: 420));
        await t.sendEventToBinding(
          PointerUpEvent(
            pointer: id,
            kind: PointerDeviceKind.stylus,
            position: start,
          ),
        );
        await t.pump();
      }

      await contact(50, pressure: .4);
      expect(
        pdf.strokes.single.sampleWidth(0) * t.getSize(surface).width,
        closeTo(3 * brush.radiusScale(.7), .0001),
      );
      await contact(51, buttons: kPrimaryStylusButton);
      expect(pdf.strokes, isEmpty);
      await contact(52);
      expect(pdf.strokes, hasLength(1));
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a rising force can saturate, leaving the start disarms the hold',
    (t) async {
      final press = PenPress();
      var fired = 0;
      void observe(PointerEvent e) => press.observe(e, .8, () => fired++);
      for (final dx in [0.0, 10.0]) {
        observe(
          const PointerDownEvent(
            kind: PointerDeviceKind.stylus,
            pressure: .4,
            pressureMin: 0,
          ),
        );
        observe(
          PointerMoveEvent(
            kind: PointerDeviceKind.stylus,
            pressure: 1,
            pressureMin: 0,
            position: Offset(dx, 0),
          ),
        );
        await t.pump(const Duration(milliseconds: 390));
        expect(fired, 1);
      }
      press.reset();
    },
  );
}
