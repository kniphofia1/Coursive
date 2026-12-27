import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/dense_canvas.dart';
import '../test/support/study_canvas.dart' as fixture;

// Run with flutter test benchmark/dense_canvas_test.dart --reporter expanded.
// The widget driver measures input and framework work, not display latency.
int reportTiming(String name, List<int> samples) {
  samples.sort();
  final p50 = samples[samples.length ~/ 2];
  final p95 = samples[(samples.length * .95).ceil() - 1];
  debugPrint(
    'PERF $name p50_us=$p50 p95_us=$p95 max_us=${samples.last} '
    'n=${samples.length}',
  );
  return p95;
}

void expectWithinBudget(String name, List<int> samples, Duration budget) {
  expect(
    reportTiming(name, samples),
    lessThanOrEqualTo(budget.inMicroseconds),
    reason: '$name p95 exceeded its widget benchmark budget in microseconds',
  );
}

void main() {
  test('document eraser mixed media', () {
    final d = dense();
    for (final s in d.strokes) {
      s.bounds;
    }
    for (final name in ['miss', 'hit']) {
      final t = <int>[];
      for (int i = 0; i < 60; i++) {
        final x = name == 'miss' ? 1400.0 : 65.0,
            y = name == 'miss' ? 1400.0 : 140.0;
        if (name == 'hit') d.checkpoint();
        final w = Stopwatch()..start();
        final hit = d.erase(Offset(x, y), Offset(x + 1, y + 1), 2);
        w.stop();
        expect(hit, name == 'hit');
        if (name == 'hit') d.undo();
        if (i >= 10) t.add(w.elapsedMicroseconds);
      }
      expectWithinBudget(
        name,
        t,
        Duration(milliseconds: name == 'miss' ? 2 : 6),
      );
    }
  });
  testWidgets('retained card pan frame time', (t) async {
    final doc = dense()..zoom = .25;
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    final live = key.currentState!.document!;
    final start = live.camera;
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();
    final gesture = await t.createGesture(kind: ui.PointerDeviceKind.trackpad);
    const focus = Offset(800, 440);
    await gesture.panZoomStart(focus);
    // Keep the original 80 × 28 step and 37-step traverse. Measure the
    // first pass separately, including the first encounter with every column.
    final first = <int>[], repeated = <int>[];
    for (var pass = 0; pass < 4; pass++) {
      final samples = pass == 0 ? first : repeated;
      for (var i = pass == 0 ? 0 : 1; i <= 37; i++) {
        final step = pass.isEven ? i : 37 - i;
        final delta = Offset(-80.0 * step, -28.0 * step);
        final clock = Stopwatch()..start();
        await gesture.panZoomUpdate(focus, pan: delta);
        await t.pump(const Duration(microseconds: 8333));
        samples.add(clock.elapsedMicroseconds);
      }
      expect(live.camera, start + (pass.isEven ? const Offset(-2960, -1036) : Offset.zero));
      expect(
        find.byKey(const ValueKey('study-frame/c0')),
        pass.isEven ? findsNothing : findsOneWidget,
      );
      expect(live.zoom, .25);
    }
    await gesture.panZoomEnd();
    const budget = Duration(milliseconds: 45);
    // Distinguish cold arrivals from warm interaction, and keep every
    // arrival in the end-to-end budget as well. No slow frames are trimmed.
    expect(first, hasLength(38));
    expect(repeated, hasLength(111));
    reportTiming('25% first traversal', first);
    expectWithinBudget('25% retained pan all traversals', [...first, ...repeated], budget);
    expectWithinBudget('25% retained pan warm', repeated, budget);
    await fixture.close(t);
  });
  testWidgets('mixed media draw / camera', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(dense().json()));
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    const writes = 37;
    final document = key.currentState!.document!;
    final strokesBefore = document.strokes.length;
    final written = <int>[];
    for (int i = 0; i < writes; i++) {
      final w = Stopwatch()..start();
      final g = await t.startGesture(
        Offset(700, 440.0 + i * 2),
        kind: ui.PointerDeviceKind.stylus,
      );
      await g.moveBy(const Offset(36, 2));
      await g.up();
      await t.pump();
      w.stop();
      if (i >= 5) written.add(w.elapsedMicroseconds);
    }
    expect(document.strokes.length, strokesBefore + writes);
    expectWithinBudget('write', written, const Duration(milliseconds: 45));
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    await t.tapAt(origin + const Offset(145, 96));
    await t.pumpAndSettle();
    final frame = find.byKey(const ValueKey('study-rotation-handle'));
    expect(frame, findsOneWidget);
    final gripBefore = t.getCenter(frame);
    await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    final pan = await t.startGesture(
      const Offset(730, 530),
      kind: ui.PointerDeviceKind.mouse,
    );
    final pans = <int>[];
    for (int i = 0; i < 32; i++) {
      final w = Stopwatch()..start();
      await pan.moveBy(const Offset(5, 3));
      await t.pump();
      w.stop();
      if (i >= 5) pans.add(w.elapsedMicroseconds);
    }
    await pan.up();
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    await t.pump();
    expect(t.getCenter(frame), gripBefore + const Offset(160, 96));
    expectWithinBudget(
      'pan with card selected',
      pans,
      const Duration(milliseconds: 45),
    );

    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();
    final a = await t.startGesture(const Offset(450, 470), pointer: 31),
        b = await t.startGesture(const Offset(650, 470), pointer: 32);
    final zooms = <int>[];
    for (int i = 0; i < 32; i++) {
      final w = Stopwatch()..start();
      await a.moveBy(const Offset(-2, 0));
      await b.moveBy(const Offset(2, 0));
      await t.pump();
      w.stop();
      if (i >= 5) zooms.add(w.elapsedMicroseconds);
    }
    await a.up();
    await b.up();
    expect(key.currentState!.document!.zoom, greaterThan(1));
    expectWithinBudget('zoom', zooms, const Duration(milliseconds: 35));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
}
