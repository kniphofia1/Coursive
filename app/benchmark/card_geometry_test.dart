import 'dart:math' as math;
import 'dart:ui';

import 'package:coursive/features/study_canvas/study_card.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

int _percentile(List<int> values, double fraction) {
  final sorted = [...values]..sort();
  return sorted[((sorted.length - 1) * fraction).round()];
}

void main() {
  test('rotated card visual bounds benchmark', () {
    final cards = [
      for (var i = 0; i < 64; i++)
        StudyCard(
          id: 'card-$i',
          type: 'text',
          layer: 'main',
          rect: Rect.fromLTWH(i * 420.0, i * 270.0, 500, 320),
          rotation: (i % 7) * math.pi / 31,
        ),
    ];
    var checksum = 0.0;
    for (var warmup = 0; warmup < 4; warmup++) {
      for (var i = 0; i < 2000; i++) {
        for (final card in cards) {
          checksum += card.visualBounds.left;
        }
      }
    }
    final samples = <int>[];
    for (var round = 0; round < 12; round++) {
      final clock = Stopwatch()..start();
      for (var i = 0; i < 4000; i++) {
        for (final card in cards) {
          checksum += card.visualBounds.right;
        }
      }
      clock.stop();
      if (round >= 2) samples.add(clock.elapsedMicroseconds);
    }
    samples.sort();
    debugPrint(
      'GEOM visual_bounds n=${samples.length} '
      'p50_us=${_percentile(samples, .5)} '
      'p95_us=${_percentile(samples, .95)} '
      'p99_us=${_percentile(samples, .99)} '
      'max_us=${samples.last} checksum=${checksum.toStringAsFixed(1)}',
    );
    expect(checksum, isNot(0));
  });
}
