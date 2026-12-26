import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

Future<Set<RenderObject>> _paintFrame(WidgetTester t) async {
  final painted = <RenderObject>{};
  final previous = debugOnProfilePaint;
  try {
    debugOnProfilePaint = painted.add;
    await t.pump();
  } finally {
    debugOnProfilePaint = previous;
  }
  expect(painted, isNotEmpty);
  return painted;
}

void main() {
  testWidgets('zoom updates its label without repainting the workspace', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final workspace = t.renderObject(find.byKey(key));
    final tools = t.renderObject(find.byKey(const ValueKey('study-top-tools')));
    final center = t.getCenter(find.byKey(const ValueKey('study-input')));
    final a = await t.startGesture(center);
    final b = await t.startGesture(center + const Offset(200, 0));
    await t.pump();
    await b.moveBy(const Offset(20, 0));
    final painted = await _paintFrame(t);
    expect(find.text('110%'), findsOneWidget);
    expect(painted, isNot(contains(tools)));
    expect(painted, isNot(contains(workspace)));
    await b.up();
    await a.up();
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('放大'));
    await t.pumpAndSettle();
    expect(key.currentState!.document!.zoom, closeTo(1.32, .001));
    await fixture.close(t);
  });

  testWidgets('a further stroke commits without repainting the workspace', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final surface = t.getCenter(find.byKey(const ValueKey('study-input')));
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final workspace = t.renderObject(find.byKey(key));
    for (var i = 0; i < 2; i++) {
      final pen = await t.startGesture(
        surface + Offset(0, 20.0 * i),
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(28, 4));
      await t.pump();
      await pen.up();
      final painted = await _paintFrame(t);
      expect(key.currentState!.document!.strokes, hasLength(i + 1));
      if (i > 0) expect(painted, isNot(contains(workspace)));
      await t.pumpAndSettle();
    }
    await fixture.close(t);
  });

  testWidgets('stylus respects arrow selection and retains explicit brush settings', (
    t,
  ) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    Finder control(String name) => find.byKey(ValueKey(name));
    final select = control('study-tool-select');
    final swatch = control('study-pen-color-4293284709');
    final tools = control('study-top-tools');
    final dock = control('dock-pens');
    final width = find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == '笔宽 3',
    );
    final mark = find.descendant(
      of: swatch,
      matching: find.byIcon(Icons.check),
    );
    await t.tap(swatch);
    await t.pumpAndSettle();
    await t.tap(select);
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(select).isSelected, isTrue);
    expect(t.widget<IconButton>(width).isSelected, isFalse);
    expect(mark, findsNothing);

    final arrow = await t.startGesture(t.getCenter(control('study-input')), kind: PointerDeviceKind.stylus);
    await arrow.moveBy(const Offset(28, 4));
    await arrow.up();
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(select).isSelected, isTrue);
    expect(key.currentState!.document!.strokes, isEmpty);
    await t.tap(control('study-tool-pen'));
    await t.pumpAndSettle();
    final workspace = t.renderObject(find.byKey(key));
    final top = t.widget(tools), palette = t.widget(dock);
    final pen = await t.startGesture(
      t.getCenter(control('study-input')),
      kind: PointerDeviceKind.stylus,
    );
    final painted = await _paintFrame(t);
    expect(t.widget<IconButton>(select).isSelected, isFalse);
    expect(t.widget<IconButton>(width).isSelected, isTrue);
    expect(mark, findsOneWidget);
    expect(t.widget(tools), same(top));
    expect(t.widget(dock), same(palette));
    expect(painted, isNot(contains(workspace)));
    await pen.moveBy(const Offset(28, 4));
    await pen.up();
    await t.pumpAndSettle();
    final stroke = key.currentState!.document!.strokes.single;
    expect(stroke.width, 3);
    expect(stroke.color, 4293284709);
    await t.tap(select);
    await t.pumpAndSettle();
    expect(t.widget<IconButton>(select).isSelected, isTrue);
    expect(t.widget<IconButton>(width).isSelected, isFalse);
    expect(mark, findsNothing);
    await fixture.close(t);
  });
}
