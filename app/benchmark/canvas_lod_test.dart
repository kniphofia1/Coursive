import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/study_canvas.dart' as fixture;

StudyDocument _markdownScene() {
  final d = StudyDocument()
    ..camera = Offset.zero
    ..zoom = .4;
  final body = List.generate(
    18,
    (i) =>
        '## Section $i\\n\\n'
        'A retained Markdown paragraph with a formula '
        r'$E=mc^2$'
        ' and a citation link. '
        '这是一段用于测量缩放切层尾延迟的文字。',
  ).join('\\n\\n');
  for (var i = 0; i < 16; i++) {
    d.cards.add(
      StudyCard(
        id: 'md-$i',
        type: 'text',
        layer: 'main',
        format: 'markdown',
        source: 'lecture-$i.md',
        title: 'Markdown $i',
        text: body,
        rect: Rect.fromLTWH(
          160 + (i % 4) * 620,
          120 + (i ~/ 4) * 520,
          500,
          390,
        ),
        rotation: (i % 7) * math.pi / 31,
      ),
    );
  }
  return d;
}

int _percentile(List<int> values, double fraction) {
  final sorted = [...values]..sort();
  return sorted[((sorted.length - 1) * fraction).round()];
}

void _printMetrics(String name, List<int> samples) {
  debugPrint(
    'LOD $name n=${samples.length} '
    'p50_us=${_percentile(samples, .50)} '
    'p95_us=${_percentile(samples, .95)} '
    'p99_us=${_percentile(samples, .99)} '
    'max_us=${samples.reduce((a, b) => a > b ? a : b)}',
  );
}

void main() {
  testWidgets('Markdown LOD reversal benchmark', (t) async {
    final d = _markdownScene();
    final rebuilds = <int>[];
    final lodBuilds = <int>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, built) {
      final widget = element.widget;
      if (widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('study-card/')) {
        rebuilds.add(1);
      }
      if (widget is RepaintBoundary || widget is SnapshotWidget) {
        lodBuilds.add(1);
      }
      previous?.call(element, built);
    };
    addTearDown(() {
      debugOnRebuildDirtyWidget = previous;
      d.dispose();
    });
    final key = await fixture.open(t, fixture.FixtureApi(d.json()));
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();

    final downSamples = <int>[];
    final midSamples = <int>[];
    final releaseSamples = <int>[];
    final phaseRebuilds = <int>[];
    final phaseLodBuilds = <int>[];
    for (var cycle = 0; cycle < 12; cycle++) {
      final left = await t.startGesture(
        const Offset(480, 500),
        pointer: 100 + cycle * 2,
        kind: ui.PointerDeviceKind.touch,
      );
      final right = await t.startGesture(
        const Offset(730, 500),
        pointer: 101 + cycle * 2,
        kind: ui.PointerDeviceKind.touch,
      );
      await t.pump();
      rebuilds.clear();
      lodBuilds.clear();
      final down = Stopwatch()..start();
      await left.moveBy(const Offset(37.5, 0));
      await right.moveBy(const Offset(-37.5, 0));
      await t.pump();
      down.stop();
      final downRebuilds = rebuilds.length;
      final downLodBuilds = lodBuilds.length;
      rebuilds.clear();
      lodBuilds.clear();
      final middle = Stopwatch()..start();
      await left.moveBy(const Offset(-37.5, 0));
      await right.moveBy(const Offset(37.5, 0));
      await t.pump();
      middle.stop();
      final middleRebuilds = rebuilds.length;
      final middleLodBuilds = lodBuilds.length;
      rebuilds.clear();
      lodBuilds.clear();
      final up = Stopwatch()..start();
      await left.up();
      await right.up();
      await t.pump();
      up.stop();
      if (cycle >= 2) {
        downSamples.add(down.elapsedMicroseconds);
        midSamples.add(middle.elapsedMicroseconds);
        releaseSamples.add(up.elapsedMicroseconds);
        phaseRebuilds.add(downRebuilds + middleRebuilds);
        phaseLodBuilds.add(downLodBuilds + middleLodBuilds);
      }
      if (cycle == 11) {
        _printMetrics('down', downSamples);
        _printMetrics('middle', midSamples);
        _printMetrics('release', releaseSamples);
        _printMetrics('active-rebuilds', phaseRebuilds);
        _printMetrics('active-lod-builds', phaseLodBuilds);
      }
      await t.pump(const Duration(milliseconds: 80));
    }
    expect(downSamples, hasLength(10));
    expect(midSamples, hasLength(10));
    expect(releaseSamples, hasLength(10));
    expect(key.currentState, isNotNull);
    await fixture.close(t);
  });
}
