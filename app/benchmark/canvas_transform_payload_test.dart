import 'package:coursive/features/study_canvas/canvas_arrangement.dart';
import 'package:coursive/features/study_canvas/study_arrangement.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _LessonBlock extends StudyBlock {
  _LessonBlock(this.onCopy)
    : super(
        type: 'paragraph',
        text: 'A retained paragraph',
        items: const ['a', 'b', 'c'],
      );
  final VoidCallback onCopy;
  @override
  StudyBlock copy() {
    onCopy();
    return super.copy();
  }
}

void main() {
  test('rich group drags and geometry history do not copy reader data', () async {
    final d = StudyDocument();
    addTearDown(d.dispose);
    var copies = 0;
    for (var i = 0; i < 24; i++) {
      final page = i.isEven;
      d.cards.add(
        StudyCard(
          id: 'c$i',
          type: page ? 'pdfdoc' : 'note',
          layer: 'main',
          rect: Rect.fromLTWH(100 + i % 6 * 620, 200 + i ~/ 6 * 420, 550, 380),
          source: page ? 'fixture.pdf' : '',
          page: page ? i + 1 : 0,
          pageCount: page ? 24 : 0,
          rotation: i * .017,
          textBoxes: [
            if (page)
              for (var k = 0; k < 500; k++)
                {
                  'x': k % 10 * .09,
                  'y': k ~/ 10 * .018,
                  'w': .085,
                  'h': .016,
                  'text': 'box $k',
                },
          ],
          blocks: [
            if (!page)
              for (var k = 0; k < 40; k++) _LessonBlock(() => copies++),
          ],
        ),
      );
    }
    final ids = d.cards.map((c) => c.id).toSet();
    final samples = <int>[];
    for (var i = 0; i < 37; i++) {
      final watch = Stopwatch()..start();
      final drag = StudyTransformSession(
        d,
        ids,
        {},
        pivot: const Offset(480, 640),
      )..preview(translation: const Offset(1, 2));
      final committed = drag.commit();
      drag.dispose();
      watch.stop();
      expect(committed, isTrue);
      if (i >= 5) samples.add(watch.elapsedMicroseconds);
    }
    samples.sort();
    int p(double q) => samples[(q * samples.length).ceil() - 1];
    final before = d.cards.first.rect;
    final block = d.cards.last.blocks.first..text = 'New answer';
    expect(arrangeSelection(d, ids, Arrangement.top), isTrue);
    await d.undo();
    expect(d.cards.first.rect, before);
    await d.undo();
    expect(d.cards.first.rect, before.shift(const Offset(-1, -2)));
    d.redo();
    d.redo();
    expect(d.cards.last.blocks.first, same(block));
    expect(block.text, 'New answer');
    debugPrint(
      'FEEL S4.rich24 n=32 us=${p(.5)}/${p(.95)}/${p(.99)}/${samples.last} blockCopies=$copies',
    );
    expect(copies, 0);
  });
}
