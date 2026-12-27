import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_pdf.dart';

void main() {
  test('one cut across interleaved paper and world ink preserves slots through cancel, undo and redo', () async {
    final d = StudyDocument()
      ..cards.add(StudyCard(
        id: 'paper',
        type: 'text',
        format: 'markdown',
        layer: 'main',
        rect: const Rect.fromLTWH(10, 20, 380, 320),
      ));
    addTearDown(d.dispose);
    const center = Offset(100, 120);
    StudyStroke dot(String id, Offset p, {String anchor = ''}) => StudyStroke(
      id: id,
      layer: 'main',
      anchor: anchor,
      color: 0xff112233,
      width: 3,
      points: [InkPoint(p, .6)],
    );
    d.addStroke(dot('local', center, anchor: 'paper'));
    d.addStroke(dot('world', center));
    d.addStroke(dot('untouched', const Offset(280, 220)));
    final original = d.strokes.toList();
    expect(original.first.space, InkSpace.markdown);
    final area = Rect.fromCircle(center: center, radius: 8);
    for (final cancel in [true, false]) {
      d.beginErase();
      expect(d.erase(center, center, 8), isTrue);
      expect(d.strokes, [original.last]);
      d.finishErase(cancel: cancel);
      if (!cancel) await d.undo();
      expect(d.strokes, original);
      expect(d.inkIn(area).map((s) => s.id), unorderedEquals(['local', 'world']));
    }
    d.redo();
    expect(d.strokes, [original.last]);
    expect(d.inkIn(area), isEmpty);
  });

  test('historic ink retains pressure and ambiguous Markdown stays in the world', () {
    final original = StudyDocument();
    original.cards.addAll([
      pdf()..rotation = .35,
      StudyCard(id: 'm', type: 'text', format: 'markdown', layer: 'main', rect: const Rect.fromLTWH(0, 30, 360, 260)),
    ]);
    for (final card in original.cards) {
      original.strokes.add(
        StudyStroke(
          id: 's-${card.id}',
          anchor: card.id,
          page: card.page,
          layer: 'main',
          color: 0xffaabbcc,
          width: 2,
          points: [const InkPoint(Offset(320, 440), .37)],
        ),
      );
    }
    for (int i = 1; i < 10; i++) {
      final d = StudyDocument.fromJson({...original.json(), 'version': i});
      final s = d.strokes.first;
      expect(s.space, InkSpace.pdf);
      expect(d.strokes.last.space, InkSpace.world);
      expect(d.strokes.last.points.first.p, const Offset(320, 440));
      expect((d.worldStroke(s).points.first.p - const Offset(320, 440)).distance, lessThan(1e-7));
      expect(s.points.first.pressure, .37);
      expect(d.json()['version'], 10);
      expect(StudyDocument.fromJson(d.json()).strokes.first.json(), s.json());
      d.dispose();
    }
  });
  test('scroll and zoom project one local sample without rewriting it', () {
    final card = StudyCard(
      id: 'm',
      type: 'text',
      format: 'markdown',
      layer: 'main',
      rect: const Rect.fromLTWH(10, 20, 380, 320),
    );
    final d = StudyDocument()..cards.add(card);
    d.paperScroll['m'] = 100;
    d.addStroke(
      StudyStroke(
        id: 's',
        anchor: 'm',
        layer: 'main',
        color: 0xff112233,
        width: 2,
        points: [const InkPoint(Offset(40, 100), .5)],
      ),
    );
    final s = d.strokes.first;
    expect(s.points.single.p, const Offset(60, 288));
    d.paperScroll['m'] = 120;
    expect(d.worldStroke(s).points.first.p, const Offset(40, 80));
    card.rect = const Rect.fromLTWH(10, 20, 760, 640);
    expect(d.worldStroke(s).points.first.p, const Offset(70, 224));
    expect(s.width, 4);
    expect(d.inkIn(const Rect.fromLTWH(50, 200, 50, 50)).single.id, 's');
    d.beginErase();
    expect(d.erase(const Offset(68, 222), const Offset(72, 226), 6), isTrue);
    d.finishErase(cancel: false);
    d.undo();
    expect(d.strokes.single.json(), s.json());
    const region = Rect.fromLTWH(50, 200, 50, 50);
    expect(d.inkIn(region).single.id, 's');
    expect(d.inkIn(region, markdown: false), isEmpty);
    d.redo();
    expect(d.inkIn(region), isEmpty);
  });
}
