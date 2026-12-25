import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';

void main() {
  test(
    'whole eraser follows physical gesture across render chunks after reopen',
    () {
      final d = StudyDocument();
      d.addStroke(
        StudyStroke(
          id: 'long',
          layer: 'main',
          points: [
            for (var i = 0; i <= 200; i++)
              InkPoint(Offset(i.toDouble(), 50), .7),
          ],
          color: 0xff111111,
          width: 3,
          brush: const StudyBrush(family: 'pencil', opacity: .6, pressure: .8),
        ),
      );
      final reopened = StudyDocument.fromJson(d.json());
      expect(reopened.strokes.length, 4);
      expect(reopened.strokes.map((s) => s.gesture).toSet(), {'long'});
      reopened.checkpoint();
      expect(
        reopened.eraseWhole(const Offset(100, 0), const Offset(100, 100), 5),
        true,
      );
      expect(reopened.strokes, isEmpty);
      reopened.undo();
      expect(reopened.strokes.length, 4);
      expect(reopened.strokes.first.brush!.opacity, .6);
    },
  );
  test('brush opacity affects actual raster output and uniform pens ignore pressure', () async {
    final recorder = PictureRecorder();
    paintInk(
      Canvas(recorder),
      [const InkPoint(Offset(10, 50), .9), const InkPoint(Offset(90, 50), .9)],
      0xff000000,
      10,
      'pen',
      brush: const StudyBrush(family: 'ballpoint', opacity: .25),
    );
    final picture = recorder.endRecording(),
        image = await recorderImage(picture);
    final data = await image.toByteData(format: ImageByteFormat.rawRgba);
    expect(data!.getUint8((50 * 100 + 50) * 4 + 3), closeTo(64, 2));
    image.dispose();
    picture.dispose();
    const pen = StudyBrush(family: 'ballpoint', pressure: 1);
    expect(pen.radiusScale(.1), pen.radiusScale(1));
    const fountain = StudyBrush(pressure: 1);
    expect(fountain.radiusScale(.1), lessThan(fountain.radiusScale(1)));
  });
}

Future<Image> recorderImage(Picture p) => p.toImage(100, 100);
