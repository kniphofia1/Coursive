import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/canvas_ink_gesture.dart';
import 'package:coursive/features/study_canvas/study_canvas_paint.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_interaction_widgets.dart';
import 'package:coursive/features/study_canvas/study_shape.dart';
import 'package:coursive/features/study_canvas/study_shape_hold.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shape_traces.dart';
import 'support/study_canvas.dart' as fixture;

Future<CanvasInteractionFeedback> _open(
  WidgetTester t, {
  List<StudyCard> cards = const [],
}) async {
  final doc = StudyDocument()
    ..zoom = 1
    ..camera = Offset.zero
    ..cards.addAll(cards);
  addTearDown(doc.dispose);
  await fixture.open(t, fixture.FixtureApi(doc.json()));
  await t.tap(find.byKey(const ValueKey('study-tool-pen')));
  await t.pumpAndSettle();
  return t
          .widget<CustomPaint>(find.byKey(const ValueKey('study-feedback')))
          .painter!
      as CanvasInteractionFeedback;
}

Future<TestGesture> _drawLine(WidgetTester t) async {
  final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  final pen = await t.startGesture(
    origin + const Offset(240, 330),
    kind: ui.PointerDeviceKind.stylus,
  );
  for (var i = 1; i <= 40; i++) {
    await pen.moveTo(origin + Offset(240 + 5.0 * i, 330 + math.sin(i)));
  }
  return pen;
}

void main() {
  test('a new stroke beside a handle stays ink at any camera scale', () {
    const line = StudyShape('line', [Offset.zero, Offset(800, 0)]);
    for (final zoom in [.11, 1.0, 3.0]) {
      expect(line.handleAt(Offset.zero, zoom), 0);
      expect(line.handleAt(Offset(800, 5 / zoom), zoom), 1);
      expect(line.handleAt(Offset(0, 7 / zoom), zoom), isNull);
    }
  });

  test('robust line, arc, small arrow, thin box and rotated flat ellipse', () {
    final line = [
      for (var i = 0; i < 80; i++) Offset(i * 2.0, i == 22 ? 4 : 0),
    ];
    expect(recognizeStudyShape(line)?.kind, 'line');
    final arc = [
      for (var i = 0; i <= 80; i++)
        Offset(100 + 2.5 * i, 300 - 220 * (i / 80) * (1 - i / 80)),
    ];
    final curve = recognizeStudyShape(arc)!;
    expect(curve.kind, 'arc');
    expect(curve.handles.length, 3);
    expect(
      curve.moveHandle(2, const Offset(200, 240)).handles[2],
      const Offset(200, 240),
    );
    final arrow = recognizeStudyShape(const [
      Offset(10, 150),
      Offset(510, 150),
      Offset(496, 142),
      Offset(509, 150),
      Offset(496, 158),
    ]);
    expect(arrow?.kind, 'arrow');
    final box = recognizeStudyShape(const [
      Offset(0, 0),
      Offset(300, 0),
      Offset(300, 20),
      Offset(0, 20),
      Offset(0, 0),
    ]);
    expect(box?.kind, 'rectangle');
    final tilted = recognizeStudyShape([
      for (var i = 0; i <= 128; i++)
        Offset.fromDirection(.52, 120 * math.sin(i * math.pi / 64)) +
            Offset.fromDirection(
              .52 + math.pi / 2,
              13 * math.cos(i * math.pi / 64),
            ) +
            (i == 70 ? const Offset(35, -30) : Offset.zero),
    ]);
    expect(tilted?.kind, 'ellipse');
    final edited = tilted!.moveHandle(0, tilted.handles[0] * 1.2);
    expect((edited.handles[0] - tilted.handles[0]).distance, greaterThan(2));
    expect((edited.handles[1] - tilted.handles[1]).distance, lessThan(.01));
    expect(edited.points.first, edited.points.last);
  });

  test('curved arrows can bend and retain an aligned symmetric head', () {
    final arrow = recognizeStudyShape(shapeTraces(samples: 4)[3].trace)!;
    expect(arrow.kind, 'curvedArrow');
    final next = arrow.moveHandle(2, arrow.handles[2] + const Offset(0, -18));
    final start = next.handles[0], tip = next.handles[1], mid = next.handles[2];
    final tangent = tip - (mid * 2 - (start + tip) / 2);
    final wing = next.points.last - next.points[next.points.length - 3];
    expect((wing.dx * tangent.dx + wing.dy * tangent.dy).abs(), lessThan(.01));
    expect(
      arrow
          .adjust(arrow.points.last, arrow.points.last + const Offset(46, -20))
          .first,
      start,
    );
  });

  for (final hz in [120, 240]) {
    testWidgets('$hz Hz dwell preserves a short handwritten hook', (t) async {
      final scope = (await _open(t)).state;
      final start = t.getCenter(find.byKey(const ValueKey('study-input')));
      final pen = await t.startGesture(
        start,
        kind: ui.PointerDeviceKind.stylus,
      );
      // A slowing return stroke can enter the dwell radius before it ends.
      const down = Offset(0, 40), hook = Offset(-7, -4);
      var previous = Duration.zero;
      for (var i = 1; i <= 20 + hz * .56; i++) {
        final j = i - 20;
        final point = i <= 10
            ? down * (i / 10)
            : j <= 0
            ? down + hook * ((i - 10) / 10)
            : down +
                  hook +
                  Offset(1.6 * math.sin(.3 * j), 1.3 * math.cos(.31 * j));
        final time = Duration(milliseconds: i * 1000 ~/ hz);
        await t.pump(time - previous);
        await pen.moveTo(start + point, timeStamp: time);
        previous = time;
      }
      expect(scope.input.pendingShape, isNull);
      await pen.up(timeStamp: previous);
      await t.pump();
      final points = scope.document!.strokes.single.points;
      expect(points.length, greaterThan(2));
      expect(points.first.p.dx - points.last.p.dx, greaterThan(5));
      await fixture.close(t);
    });

    testWidgets('$hz Hz tremor freezes the tail and ignores a single spike', (
      t,
    ) async {
      final hold = StudyShapeHold();
      var fits = 0;
      var accepted = 20;
      bool fit() {
        fits++;
        return true;
      }

      final period = Duration(microseconds: (1e6 / hz).round());
      hold.observe(Offset.zero, Duration.zero, accepted, fit);
      for (var i = 1; i <= hz * .42; i++) {
        final p = i == hz ~/ 5
            ? const Offset(45, 70)
            : Offset(math.sin(i) * 1.6, math.cos(i) * 1.5);
        if (!hold.suppress(p)) accepted++;
        hold.observe(p, period * i, accepted, fit);
        await t.pump(period);
      }
      expect(fits, 1);
      expect(hold.fitCount(accepted), 20);
      expect(accepted, lessThan(20 + hz * .09));
      hold.reset();
    });
  }

  testWidgets(
    'a failed hold retries once, and reset cancels all outstanding work',
    (t) async {
      final hold = StudyShapeHold();
      var attempts = 0;
      hold.observe(Offset.zero, Duration.zero, 12, () => ++attempts > 1);
      await t.pump(const Duration(milliseconds: 399));
      expect(attempts, 0);
      await t.pump(const Duration(milliseconds: 1));
      expect(attempts, 1);
      await t.pump(const Duration(seconds: 1));
      expect(attempts, 2);
      hold.reset();
      hold.observe(Offset.zero, Duration.zero, 12, () => ++attempts > 1);
      hold.reset();
      await t.pump(const Duration(seconds: 1));
      expect(attempts, 2);
    },
  );

  test(
    'synthetic intent matrix after pressure filtering at both sampling rates',
    () {
      final d = StudyDocument()..zoom = 1;
      final pen = CanvasInkGesture();
      for (final hz in [120, 240]) {
        final outcomes = <String, int>{};
        var correct = 0, falsePositives = 0;
        final traces = shapeTraces();
        for (final entry in traces) {
          final points = entry.trace;
          final period = Duration(microseconds: (1e6 / hz).round());
          pen.begin(
            d,
            InkPoint(points.first, .45),
            surface: '',
            preset: const StudyBrush(),
            size: 3,
            argb: 0xff232323,
            highlighter: false,
          );
          for (var i = 0; i < points.length + hz * .4; i++) {
            final p = i < points.length
                ? points[i]
                : points.last + Offset(math.sin(i) * 1.2, math.cos(i) * 1.2);
            if (i != 0 && !pen.hold.suppress(p)) {
              pen.append(d, p, .45, time: period * i);
            }
            pen.hold.observe(p, period * i, pen.points.length, () => true);
          }
          final raw = [
            for (final sample in pen.points.take(
              pen.hold.fitCount(pen.points.length),
            ))
              sample.p,
          ];
          if (pen.hold.settledTip case final tip?) raw.last = tip;
          final shape = recognizeStudyShape(raw);
          if (entry.kind == null) {
            if (shape != null) falsePositives++;
          } else if (shape?.kind == entry.kind) {
            correct++;
          }
          final result = '${entry.kind} -> ${shape?.kind}';
          outcomes[result] = (outcomes[result] ?? 0) + 1;
          pen.clear();
        }
        expect(correct, greaterThanOrEqualTo(95), reason: '$hz Hz $outcomes');
        expect(
          falsePositives,
          lessThanOrEqualTo(1),
          reason: '$hz Hz $outcomes',
        );
      }
      pen.dispose();
      d.dispose();
    },
  );

  testWidgets(
    'preview takes 90 ms, committing in flight saves exact geometry; handles coalesce with fit',
    (t) async {
      final scope = (await _open(t)).state;
      final d = scope.document!, input = scope.input;
      final first = await _drawLine(t);
      await t.pump(const Duration(milliseconds: 405));
      expect(input.pendingShape?.kind, 'line');
      expect(input.shapePreview!.length, greaterThan(2));
      await t.pump(const Duration(milliseconds: 91));
      expect(input.shapePreview!.length, 2);
      await first.up();
      await t.pump();
      final handles = input.handleShape!.handles;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final pen = await t.startGesture(
        origin + handles.last,
        kind: ui.PointerDeviceKind.stylus,
      );
      final target = handles.last + const Offset(45, 35);
      await pen.moveTo(origin + target);
      await pen.up();
      await t.pump();
      expect(d.strokes.single.points.last.p, target);
      await d.undo();
      expect(d.strokes.first.points.length, greaterThan(2));
      expect(input.handleShape, isNull);
      await d.undo();
      expect(d.strokes, isEmpty);
      final next = await _drawLine(t);
      await t.pump(const Duration(milliseconds: 405));
      await next.up();
      await t.pump();
      expect(d.strokes.single.points.length, 2);
      final other = await t.startGesture(
        origin + const Offset(310, 270),
        kind: ui.PointerDeviceKind.stylus,
      );
      expect(input.handleShape, isNull);
      await other.up();
      await fixture.close(t);
    },
  );

  testWidgets('moving a fitted handle replaces only its Markdown annotation', (
    t,
  ) async {
    final scope = (await _open(
      t,
      cards: [
        for (final (id, x) in [('a', 200.0), ('b', 640.0)])
          StudyCard(
            id: id,
            type: 'text',
            format: 'markdown',
            layer: 'main',
            rect: Rect.fromLTWH(x, 200, 350, 360),
            text: List.filled(15, 'Lecture $id').join('\n\n'),
          ),
      ],
    )).state;
    final d = scope.document!;
    final line = await _drawLine(t);
    await t.pump(const Duration(milliseconds: 410));
    await line.up();
    await t.pump();
    final old = d.strokes.single;
    expect(old.space, InkSpace.markdown);
    final tip = scope.input.handleShape!.handles.last;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final pen = await t.startGesture(
      origin + tip,
      kind: ui.PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(40, 30));
    await t.pump();
    final painted = <String>[];
    CanvasInkScene.onPaperPaint = painted.add;
    addTearDown(() => CanvasInkScene.onPaperPaint = null);
    final passage = d.passageRevision(d.cardById('a')!);
    final previous = passage.value;
    final edit = d.edit;
    var fullRefreshes = 0;
    d.addListener(() => fullRefreshes++);
    await pen.up();
    await t.pump();
    expect(d.edit, edit + 1);
    expect(fullRefreshes, 0);
    expect(d.strokes.single.id, old.id);
    expect(d.strokes.single.points.last.p, isNot(old.points.last.p));
    expect(passage.value, greaterThan(previous));
    expect(painted, contains('a'));
    expect(painted, isNot(contains('b')));
    final marks = t
        .widgetList<CustomPaint>(
          find.descendant(
            of: find.byKey(const ValueKey('study-paper-ink/a')),
            matching: find.byType(CustomPaint),
          ),
        )
        .map((widget) => widget.painter)
        .whereType<CanvasInkScene>()
        .expand((scene) => scene.ink);
    expect(marks.single.$1, same(d.strokes.single));
    await d.undo();
    expect(d.strokes.single.points.length, greaterThan(2));
    await d.undo();
    expect(d.strokes, isEmpty);
    await fixture.close(t);
  });

  testWidgets('switching documents permanently discards the fitted handles', (
    t,
  ) async {
    final scope = (await _open(t)).state;
    final current = scope.document!, other = StudyDocument();
    addTearDown(other.dispose);
    final pen = await _drawLine(t);
    await t.pump(const Duration(milliseconds: 410));
    await pen.up();
    await t.pump();
    expect(scope.input.handleShape, isNotNull);
    scope.edits.attach(other);
    expect(scope.input.handleShape, isNull);
    scope.edits.attach(current);
    expect(scope.input.handleShape, isNull);
    await fixture.close(t);
  });

  for (final action in ['wiggle', 'escape', 'undo']) {
    testWidgets(
      '$action restores exactly the freehand stroke with no cancellation tail',
      (t) async {
        final scope = (await _open(t)).state;
        final pen = await _drawLine(t);
        await t.pump(const Duration(milliseconds: 425));
        expect(scope.input.pendingShape?.kind, 'line');
        final raw = scope.input.inkGesture.points.map((p) => p.json()).toList();
        if (action == 'wiggle') {
          for (final x in [16.0, -30.0, 30.0, -30.0]) {
            await pen.moveBy(Offset(x, 0));
            await t.pump(const Duration(milliseconds: 40));
          }
        } else if (action == 'escape') {
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
          await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        }
        expect(scope.input.pendingShape, isNull);
        await pen.moveBy(const Offset(18, 19));
        await pen.up();
        await t.pumpAndSettle();
        final d = scope.document!;
        final restored = [
          for (final (i, stroke) in d.strokes.indexed)
            for (final point in stroke.points.skip(i == 0 ? 0 : 1))
              point.json(),
        ];
        expect(restored, raw);
        await d.undo();
        expect(d.strokes, isEmpty);
        await fixture.close(t);
      },
    );
  }
}
