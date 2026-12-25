import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/components/plot.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';
import 'package:coursive/widgets/ui_fabric/math_eval.dart';

void main() {
  test('sampling budget, asymptote clipping and markers', () {
    final data = PlotSamples(
      [
        MathExpression.compile('1/x', variables: {'x'}),
      ],
      {},
      '0..1',
      ['0.5, 2'],
    );
    expect(data.curves.single, hasLength(240));
    expect(data.curves.single.first, isNull);
    expect(data.top, lessThan(100));
    expect(data.markers.single, const Offset(.5, 2));
  });
  test('extreme series keep a finite range and spaced marks parse', () {
    for (final values in [
      [1.7e308],
      [-1.7e308, 1.7e308],
    ]) {
      final data = PlotSamples.series(values);
      expect((data.top - data.bottom).isFinite, isTrue);
    }
    final marked = PlotSamples(
      [MathExpression.compile('x', variables: {'x'})],
      {},
      '-1..1',
      ['( 0.5, 2 )', '(0.25)'],
    );
    expect(marked.markers, [const Offset(.5, 2), const Offset(.25, .25)]);
  });
  testWidgets('an upper-case parameter keeps its name', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoursiveMarkdown(
            '```ui:formula\nexpr: A * 2\nparam A: 1 (0..2, 0.5) amp\n```',
            fabric: UiFabricContext(
              UiFabricSurface.reader,
              scopeId: 'f',
              store: UiFabricSessionStore(),
            ),
          ),
        ),
      ),
    );
    expect(find.text('= 2'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
  });
  test('ticks are round and labels are short', () {
    expect(plotTicks(-4, 4).values, [-4, -2, 0, 2, 4]);
    expect(plotTicks(0, 1, 4).values, [0, .25, .5, .75, 1]);
    expect(plotTicks(0, 1, 4).digits, 2);
  });
  for (final wide in [true, false]) {
    testWidgets('live formula, plot and restored sliders, wide=$wide', (
      t,
    ) async {
      final store = UiFabricSessionStore();
      const text =
          '```ui:formula\ntex: \$a^2\$\nexpr: a^2\nparam a: 2 (1..3, 1) side\n```\n```ui:plot\nexpr: x^2\nexpr: sin(x)\nmark: 0,0\n```';
      Widget build({double scale = 1}) => MaterialApp(
        theme: ThemeData(brightness: wide ? Brightness.dark : Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: wide ? 760 : 340,
              child: CoursiveMarkdown(
                text,
                fabric: UiFabricContext(
                  wide ? UiFabricSurface.reader : UiFabricSurface.canvas,
                  scopeId: 'a',
                  store: store,
                  lodScale: scale,
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpWidget(build());
      expect(find.text('= 4'), findsOneWidget);
      final slider = find.byType(Slider);
      await t.drag(slider, const Offset(200, 0));
      await t.pumpAndSettle();
      expect(find.text('= 9'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(build());
      expect(find.text('= 9'), findsOneWidget);
      await t.tap(find.text('重置').first);
      await t.pumpAndSettle();
      expect(find.text('= 4'), findsOneWidget);
      final plot = find.byType(FabricPlot);
      expect(plot, findsOneWidget);
      await t.ensureVisible(plot);
      await t.pumpAndSettle();
      await t.tap(plot);
      await t.pumpAndSettle();
      final p = t
          .widgetList<CustomPaint>(
            find.descendant(of: plot, matching: find.byType(CustomPaint)),
          )
          .map((w) => w.painter)
          .whereType<FabricPlotPainter>()
          .single;
      expect(p.probe!.value, isNotNull);
      expect(p.data.curves, hasLength(2));
      await t.pumpWidget(build(scale: .44));
      expect(plot, wide ? findsOneWidget : findsNothing);
      await t.pumpWidget(build(scale: .45));
      expect(plot, findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
