import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/components/plot.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';
import 'package:coursive/widgets/ui_fabric/math_eval.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bounded prefix and chunk replay preserves raw UTF-16 offsets', () {
    final cases = jsonDecode(
      File('../docs/specs/fixtures/ui-fabric/cases.json').readAsStringSync(),
    ) as List;
    final rng = Random(20261219);
    for (final text in <String>[
      for (final c in cases) c['markdown'] as String,
      '前😀\r\n~~~ui:ref\r\nkind: quiz id: 𝄞q\r\n~~~',
      '~~~ui:steps title="𝄞"\n1. a\\|b | 🧠e\u0301\n~~~',
      '~~~ui:flow\n${'[' * 256}x\nA -> B',
      '~~~ui:ref\nkind: plugin\nid: denied\n',
      '~~~ui:steps\n${'🌱' * 1025}\n~~~',
    ]) {
      final ends = <int>{
        text.length,
        for (var i = 0; i <= min(160, text.length); i++) i,
      };
      for (var i = 0; i < text.length;) {
        i += 1 + rng.nextInt(17);
        ends.add(min(i, text.length));
      }
      for (final end in ends) {
        final prefix = text.substring(0, end);
        var previous = 0;
        for (final b in fabricBlocks(prefix)) {
          expect(b.start, greaterThanOrEqualTo(previous));
          expect(prefix.substring(b.start, b.end), b.source);
          if (!b.closed || b.fallback) expect(b.reference, isNull);
          if (b.fallback) expect(b.fields, isEmpty);
          expect(b.hash, hasLength(16));
          previous = b.end;
        }
      }
    }
  });
  test('oversized fence attributes cannot bypass the streaming budget', () {
    final s = '~~~ui:steps title="${'🎓' * 2048}"\n1. Readable\n~~~';
    expect(fabricBlocks(s).single.fallback, isTrue);
  });
  test('plugin constant series cannot overflow the padded plot', () {
    for (final y in [1.7e308, -1.7e308]) {
      final data = PlotSamples.series([y]);
      expect((data.top - data.bottom).isFinite, isTrue);
      expect(data.top, greaterThan(data.bottom));
    }
    final marked = PlotSamples(
      [
        MathExpression.compile('x', variables: {'x'}),
      ],
      {},
      '-1..1',
      ['( 1, 2 )'],
    );
    expect(marked.markers, [const Offset(1, 2)]);
  });

  test('extreme finite domains and signed zero stay safe', () {
    expect(MathExpression.compile('clamp(1,0,-0)').evaluate(), 0);
    final fn = MathExpression.compile('exp(x)', variables: {'x'});
    final samples = PlotSamples(
      [fn],
      {},
      '1e307..1.1e307',
      ['NaN', 'Infinity'],
    );
    expect(samples.curves.single, hasLength(240));
    expect(samples.curves.single.every((e) => e == null), isTrue);
    expect(samples.markers, isEmpty);
  });
  testWidgets('links in streamed headers wait for a closed fence', (t) async {
    var calls = 0;
    final host = UiFabricContext(
      UiFabricSurface.sidebar,
      scopeId: 'a',
      store: UiFabricSessionStore(),
    );
    Future<void> show(String close) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoursiveMarkdown(
              '~~~ui:steps title="[Open](https://example.invalid)"\n1. Step\n$close',
              isStreaming: true,
              fabric: host,
              verifiedLinks: {'https://example.invalid': () => calls++},
            ),
          ),
        ),
      );
      await t.pump();
      await t.tap(find.text('Open', findRichText: true), warnIfMissed: false);
    }

    await show('');
    expect(calls, 0);
    await show('~~~');
    expect(calls, 1);
  });

  testWidgets(
    'unfinished actions never dispatch and a replacement starts clean',
    (t) async {
      final asked = <String>[];
      final host = UiFabricContext(
        UiFabricSurface.sidebar,
        scopeId: 'turn',
        store: UiFabricSessionStore(),
        onAskFollowup: asked.add,
      );
      Widget build(String md) => MaterialApp(
        home: Scaffold(
          body: CoursiveMarkdown(md, fabric: host, isStreaming: true),
        ),
      );
      await t.pumpWidget(build('~~~ui:actions\n- ask: partial\n'));
      expect(find.byType(ActionChip), findsNothing);
      await t.pumpWidget(build('~~~ui:actions\n- ask: complete\n~~~'));
      await t.pumpAndSettle();
      expect(asked, isEmpty);
      await t.tap(find.text('complete'));
      expect(asked, ['complete']);
    },
  );
}
