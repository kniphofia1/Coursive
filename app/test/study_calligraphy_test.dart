import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_ink_alignment.dart';
import 'package:coursive/features/study_canvas/canvas_pen_motion.dart';

void main() {
  test('saved calligraphy presets use the current locale and preserve custom names', () {
    final previous = l10n;
    addTearDown(() => l10n = previous);
    l10n = lookupAppLocalizations(const Locale('zh'));
    final pens = StudyPenPreset.calligraphy();
    expect(pens.map((p) => p.displayName), ['秀丽笔', '练字钢笔']);
    final saved = pens.map((p) => p.json()).toList();
    l10n = lookupAppLocalizations(const Locale('en'));
    final restored = saved.map(StudyPenPreset.fromJson).toList();
    expect(restored.map((p) => p.displayName), ['Calligraphy pen', 'Practice fountain pen']);
    restored.first.name = 'My pen';
    expect(restored.first.displayName, 'My pen');
  });

  final pen = StudyPenPreset.calligraphy().first.brush;
  StudyStroke stroke(String id, double x, double y, {double height = 20, double width = 8}) => StudyStroke(
    id: id,
    layer: 'main',
    brush: pen,
    color: 0xff000000,
    width: 2,
    points: [
      InkPoint(Offset(x, y), .17),
      InkPoint(Offset(x + width * .45, y + height * .8), 1),
      InkPoint(Offset(x + width, y + height), .39),
    ],
  );
  test('Flutter matches the Go brush fixture through save and re-open', () {
    final row =
        jsonDecode(File('../daemon/internal/library/testdata/brush-v5.json').readAsStringSync()) as Map;
    final s = StudyStroke.fromJson(row);
    expect(s.brush!.json(), pen.json());
    final d = StudyDocument()..addStroke(s);
    expect(StudyDocument.fromJson(d.json()).strokes.single.json(), row);
    expect(const StudyBrush().json().containsKey('taper_start'), isFalse);
    expect(StudyBrush.fromJson({'taper_start': 3.0}).taperStart, 1);
  });
  test('speed compensation survives flat pressure without modifying old pens', () {
    final motion = PenMotion()..reset(Offset.zero, Duration.zero);
    motion.response(const Offset(1, 0), const Duration(milliseconds: 10), 1, .2);
    final slow = motion.pressure(.5, .75);
    motion.response(const Offset(41, 0), const Duration(milliseconds: 20), 1, .2);
    expect(motion.pressure(.5, .75), lessThan(slow));
    expect(motion.pressure(.5, 0), .5);
  });
  test('arc taper is continuous across storage chunks and protects dots, primes and minus', () async {
    final points = [for (int i = 0; i < 180; i++) InkPoint(Offset(i.toDouble(), 0), .5)];
    final s = stroke('long', 0, 0).withPoints(points);
    final chunks = StudyDocument.chunks(s);
    expect(chunks.first.brush!.taperEnd, 0);
    expect(chunks[1].brush!.tapered, isFalse);
    expect(chunks.last.brush!.taperStart, 0);
    final profile = taperProfile(points, 3, pen)!;
    expect(profile[1], lessThan(profile[60]));
    expect(profile.last, lessThan(profile[60]));
    for (final n in [1, 2, 7, 11]) {
      expect(taperProfile(points.take(n).toList(), 3, pen), isNull);
    }
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    paintInk(canvas, [const InkPoint(Offset(6, 6), .1)], 0xff000000, 4, 'pen', brush: pen);
    final pic = recorder.endRecording(), image = await pic.toImage(12, 12);
    expect((await image.toByteData())!.getUint8((6 * 12 + 6) * 4 + 3), 255);
    image.dispose();
    pic.dispose();
  });
  test('one line levels without resampling or changing IDs, undo restores geometry', () async {
    final d = StudyDocument();
    for (int i = 0; i < 5; i++) {
      d.addStroke(stroke('s$i', 20.0 * i, 10 + 2.0 * i, height: i == 2 ? 21 : 20));
    }
    final before = d.strokes.map((s) => s.json()).toList();
    final after = alignedInk(d, d.strokes.map((s) => s.id).toSet())!;
    applyAlignedInk(d, after);
    for (final (i, s) in d.strokes.indexed) {
      expect(s.id, before[i]['id']);
      expect(s.anchor, before[i]['anchor']);
      expect(s.layer, 'main');
      expect(s.points.map((p) => p.pressure), [.17, 1, .39]);
      expect(s.bounds.bottom, closeTo(d.strokes.first.bounds.bottom, .6));
    }
    await d.undo();
    expect(d.strokes.map((s) => s.json()).toList(), before);
  });
  test('rejects fraction, radical and matrix layouts', () {
    for (final extra in [
      [stroke('bar', 0, 26, width: 86, height: 0), stroke('den', 15, 36)],
      [stroke('root', 0, 0, width: 80, height: 38)],
      [stroke('a2', 0, 41), stroke('b2', 30, 41)],
    ]) {
      final d = StudyDocument();
      for (final s in [stroke('a', 0, 0), stroke('b', 30, 1), ...extra]) {
        d.addStroke(s);
      }
      expect(alignedInk(d, d.strokes.map((s) => s.id).toSet()), isNull);
    }
  });
}
