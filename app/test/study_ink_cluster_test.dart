import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_ink_cluster.dart';
import 'package:coursive/features/study_canvas/study_snapshot_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final origin = DateTime.utc(2026);
  late StudyDocument d;
  late InkJournal journal;
  setUp(() {
    d = StudyDocument();
    journal = InkJournal.of(d);
  });
  void write(
    String id,
    double x,
    double y,
    int seconds, {
    int color = 0xff000000,
    String anchor = '',
    int page = 0,
  }) {
    final s = StudyStroke(
      id: id,
      layer: 'main',
      anchor: anchor,
      page: page,
      points: [InkPoint(Offset(x, y), .5), InkPoint(Offset(x + 9, y + 20), .7)],
      color: color,
      width: 2,
    );
    d.addStroke(s);
    journal.commit([s], at: origin.add(Duration(seconds: seconds)));
  }

  InkCluster? recent(int seconds) =>
      journal.recent(d, at: origin.add(Duration(seconds: seconds)));
  test('45s pause and newline stay connected, columns and time gaps split', () {
    write('column', 420, 30, 0);
    write('a', 10, 30, 1);
    write('b', 32, 30, 46);
    write('c', 12, 62, 47);
    expect(recent(47)!.ids, {'a', 'b', 'c'});
    write('elsewhere', 420, 62, 48);
    expect(recent(48)!.ids, {'elsewhere'});
    write('new', 421, 64, 349);
    expect(recent(349)!.ids, {'new'});
    expect(recent(650), isNull);
  });
  test('page, hidden layer, deletion and undo use live IDs', () async {
    final pdf = StudyCard(
      id: 'page',
      type: 'pdfdoc',
      page: 1,
      layer: 'main',
      rect: const Rect.fromLTWH(0, 0, 200, 250),
    );
    d.cards.add(pdf);
    write('a', 10, 30, 1, anchor: pdf.id, page: 1);
    pdf.page = 2;
    expect(recent(3), isNull);
    pdf.page = 1;
    write('b', 30, 30, 240, anchor: pdf.id, page: 1);
    expect(recent(240)!.ids, {'a', 'b'});
    d.layers.first.visible = false;
    expect(recent(240), isNull);
    d.layers.first.visible = true;
    await d.undo();
    expect(recent(240)!.ids, {'a'});
    d.strokes.clear();
    expect(recent(240), isNull);
  });
  test(
    'snapshot redraws selected IDs and no old red pixels inside the crop',
    () async {
      write('red', 23, 22, 0, color: 0xffff0000);
      write('a', 10, 20, 310);
      write('b', 39, 20, 355);
      final shot = await captureInk(d, recent(355)!);
      expect(shot.selection['sources'].single['stroke_ids'], ['a', 'b']);
      final codec = await ui.instantiateImageCodec(shot.bytes);
      final frame = await codec.getNextFrame();
      final rgba = (await frame.image.toByteData())!.buffer.asUint8List();
      int colored = 0, black = 0;
      for (int i = 0; i < rgba.length; i += 4) {
        if (rgba[i] > rgba[i + 1]) colored++;
        if (rgba[i] < 100) black++;
      }
      expect(black, greaterThan(100));
      expect(colored, 0);
      frame.image.dispose();
      codec.dispose();
    },
  );
  test('similar PDFs produce alternatives, ink proximity breaks ties', () {
    const view = Rect.fromLTWH(0, 0, 1000, 500);
    for (final x in [0.0, 600.0, 1200.0]) {
      d.cards.add(
        StudyCard(
          id: 'p$x',
          type: 'pdfdoc',
          layer: 'main',
          rect: Rect.fromLTWH(x, 0, 400, 500),
        ),
      );
    }
    expect(nearbyMaterial(d, view, null), hasLength(2));
    expect(nearbyMaterial(d, view, const Offset(100, 40)).single.id, 'p0.0');
  });
}
