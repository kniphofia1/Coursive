import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:coursive/features/study_canvas/ink_review_request.dart';
import 'package:coursive/features/study_canvas/handwriting_fonts.dart';
import 'package:coursive/features/study_canvas/rendered_ink.dart';
import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/export/canvas_scene_renderer.dart';
import 'package:coursive/features/export/markdown_paper.dart';

StudyStroke pen(String id, double x) => StudyStroke(
  id: id,
  layer: 'main',
  color: 0xffa91b1b,
  width: 2,
  points: [InkPoint(Offset(x, 40), .6), InkPoint(Offset(x + 8, 60), .8)],
);
Map<String, dynamic> block(List<String> ids) => {
  'sourceStrokeIds': ids,
  'kind': 'text',
  'text': 'swtch PCB fork() μs',
  'uncertainSpans': ['PCB'],
};
void preview(StudyDocument d, List<StudyStroke> ink) {
  final request = InkReviewRequest(ink, ink.map(d.worldStroke).toList());
  d.review.snapshot = request.sources;
  d.review.preview = request.parse([block(ink.map((s) => s.id).toList())]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('concurrent append, reversible local edits, full-group erasure and redo', () async {
    final d = StudyDocument()..strokes = [pen('a', 10), pen('b', 25)];
    final raw = jsonEncode(d.json());
    preview(d, d.strokes.toList());
    expect(jsonEncode(d.json()), raw);
    d.addStroke(pen('new', 240));
    expect(d.applyInkReview(), true);
    final g = d.review.saved.single;
    expect(g.item.text, 'swtch PCB fork() μs');
    expect(d.review.expand(['a']), {'a', 'b'});
    expect(d.strokes.length, 3);
    d.review.original = true;
    expect(d.review.visible, isEmpty);
    d.review.original = false;
    expect(d.review.visible.single, g);
    final restored = StudyDocument.fromJson(jsonDecode(jsonEncode(d.saveSnapshot())));
    expect(restored.review.saved.single.item.text, g.item.text);
    await d.undo();
    expect(d.review.saved, isEmpty);
    expect(d.strokes.last.id, 'new');
    d.redo();
    d.beginErase();
    d.erase(const Offset(10, 40), const Offset(12, 42), 2);
    expect((d.json()['strokes'] as List).length, 3);
    d.finishErase(cancel: false);
    expect(d.strokes.single.id, 'new');
    expect(d.review.saved, isEmpty);
    await d.undo();
    expect(d.strokes.length, 3);
    expect(d.review.saved.single.id, g.id);
    d.redo();
    expect(d.review.saved, isEmpty);
  });
  test('cancel, changed source and unknown or distant IDs cannot hide handwriting', () {
    final d = StudyDocument()..strokes = [pen('a', 0), pen('b', 800)];
    final q = InkReviewRequest(d.strokes, d.strokes);
    expect(
      () => q.parse([
        block(['a', 'b']),
      ]),
      throwsFormatException,
    );
    expect(
      () => q.parse([
        block(['extra']),
      ]),
      throwsFormatException,
    );
    expect(
      () => q.parse([
        block(['a']),
        block(['a']),
      ]),
      throwsFormatException,
    );
    final raw = jsonEncode(d.json());
    preview(d, [d.strokes.first]);
    d.review.reset();
    expect(jsonEncode(d.json()), raw);
    preview(d, [d.strokes.first]);
    d.strokes[0] = pen('a', 100);
    expect(d.applyInkReview(), false);
    expect(d.review.saved, isEmpty);
  });
  for (final space in InkSpace.values) {
    test('source bounds survive movement, scale and reopening ${space.wire}', () async {
      final d = StudyDocument();
      final card = StudyCard(
        id: 'card',
        type: space == InkSpace.pdf ? 'pdfdoc' : 'text',
        format: 'markdown',
        layer: 'main',
        rect: const Rect.fromLTWH(100, 100, 600, 700),
        page: 1,
      );
      d.cards.add(card);
      final source = switch (space) {
        InkSpace.world => pen('a', 100),
        InkSpace.pdf => StudyStroke.pdf(
          1,
          [const Offset(.1, .3), const Offset(.2, .34)],
          id: 'a',
          documentId: 'card',
        ),
        InkSpace.markdown => pen('a', 100).withPoints(pen('a', 100).points, space: space, anchor: 'card'),
      };
      d.strokes = [source];
      preview(d, [source]);
      expect(d.applyInkReview(), true);
      final raw = jsonEncode(source.json());
      final from = d.worldStroke(source).bounds.center;
      final session = StudyTransformSession(d, {}, {'a'}, pivot: from);
      session.preview(translation: const Offset(14, -7));
      expect(session.commit(), isTrue);
      expect(
        (d.worldStroke(d.strokes.single).bounds.center - from - const Offset(14, -7)).distance,
        lessThan(.00001),
      );
      expect(d.strokes.single.space, space);
      session.dispose();
      await d.undo();
      Rect label(StudyDocument doc) => RenderedInkLayer(
        doc.review.visible,
        (id) => doc.worldStroke(doc.strokeById(id)!),
      ).labels.single.bounds;
      if (space == InkSpace.world) {
        final before = label(d);
        d.checkpointTransform([], d.strokes.toList());
        d.transformInk({'a'}, before, before.shift(const Offset(20, -10)));
        expect(label(d), before.shift(const Offset(20, -10)));
        await d.undo();
      } else {
        final before = label(d);
        card.rect = card.rect.shift(const Offset(20, 30));
        d.zoom = 2;
        expect((label(d).center - before.center).distance, closeTo(const Offset(20, 30).distance, 1e-6));
        card.contentScale = 1.2;
        if (space == InkSpace.pdf) {
          card.page = 2;
          expect(d.strokeVisible(source), false);
          card.page = 1;
        } else {
          final y = label(d).top;
          d.paperScroll['card'] = 15;
          expect(label(d).top, lessThan(y));
          d.paperScroll.clear();
        }
      }
      final next = StudyDocument.fromJson(jsonDecode(jsonEncode(d.json())));
      expect(label(next), label(d));
      expect(jsonEncode(next.strokes.single.json()), raw);
      expect(next.review.saved.single.space, space);
    });
  }
  test(
    'font cache rejects poisoned bytes atomically, stays usable offline and verifies both bundled fonts',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      var downloads = 0;
      final registered = <String>[];
      final manager = HandwritingFontManager(
        directory: () async => dir,
        download: (f) async {
          downloads++;
          await f.writeAsString('invalid');
        },
        register: (id, bytes) async {
          registered.add(id);
        },
      );
      expect(await Future.wait([manager.ensure('lxgw'), manager.ensure('lxgw')]), [false, false]);
      expect(downloads, 1);
      expect(manager.family('lxgw'), isNull);
      expect(registered, isEmpty);
      expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
      expect(await manager.ensure('lxgw', remote: false), isFalse);
      expect(downloads, 1);
      expect(await manager.ensure('caveat'), isTrue);
      expect(await manager.ensure('excalifont'), isTrue);
      expect(registered.length, 2);
    },
  );
  test('geometric and sketched arrows retain the same tip and raw highlighter', () {
    final points = [
      const Offset(100, 200),
      const Offset(400, 200),
      const Offset(330, 145),
      const Offset(400, 200),
      const Offset(330, 255),
    ];
    final source = pen('a', 10).withPoints([
      for (var i = 1; i < points.length; i++)
        for (var j = 0; j < 30; j++) InkPoint(Offset.lerp(points[i - 1], points[i], j / 30)!, 1),
      InkPoint(points.last, 1),
    ]);
    final item = InkBeautifyItem('shape', source.bounds, source.color, shape: 'arrow');
    final clean = RenderedInkLayer.fitShape([source], item)!;
    final sketch = RenderedInkLayer.fitShape([source], item.copy(sketch: true))!;
    expect(sketch.points.length, greaterThan(clean.points.length));
    for (final p in clean.points) {
      expect(sketch.points.any((v) => v.p == p.p), true);
    }
    final marker = StudyStroke(
      id: 'highlight',
      layer: 'main',
      points: source.points,
      color: 0xffffce00,
      width: 9,
      tool: 'highlighter',
    );
    expect(() => InkBeautifyGroup.parse(block(['highlight']), {'highlight': marker}), throwsFormatException);
    final raw = InkReviewRequest([source], [source]).parse([
      {
        'kind': 'keep_raw',
        'sourceStrokeIds': ['a'],
      },
    ]);
    expect(RenderedInkLayer(raw, (_) => source).strokes([source, marker]), [source, marker]);
  });

  final localFont = Platform.environment['COURSIVE_TEST_WENKAI'];
  if (localFont != null) {
    test('verified WenKai cache survives a fresh offline manager', () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      var installs = 0, downloads = 0;
      HandwritingFontManager manager() => HandwritingFontManager(
        directory: () async => dir,
        download: (f) async {
          downloads++;
          await File(localFont).copy(f.path);
        },
        register: (id, data) async {
          expect(id, 'CoursiveInk-lxgw');
          installs++;
        },
      );
      expect(await manager().ensure('lxgw'), true);
      final offline = manager();
      expect(await offline.ensure('lxgw', remote: false), true);
      expect(downloads, 1);
      expect(installs, 2);
      await offline.clear();
      expect(await manager().ensure('lxgw', remote: false), false);
    });
  }
  testWidgets('reviewed math exports and source view never loses samples', (t) async {
    final d = StudyDocument()..strokes = [pen('a', 20)];
    preview(d, d.strokes);
    final g = d.review.preview!.single;
    d.review.preview = [g.copy(item: InkBeautifyItem('math', g.item.bounds, g.item.color, text: '-x_i^2'))];
    d.applyInkReview();
    late BuildContext context;
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) {
            context = ctx;
            return const Scaffold();
          },
        ),
      ),
    );
    Future<ExportSnapshot> snapshot() => ExportSnapshot.capture(
      d,
      canvasId: 'a',
      title: 'test',
      asset: (_) async => Uint8List(0),
      conversation: (_) async => {},
      renderLabel: (label) => captureInkLabel(context, label),
    );
    final pending = snapshot();
    await t.pump();
    await t.pump();
    await t.runAsync(() async {
      final result = await pending;
      expect(result.labels.single.region, d.strokes.single.bounds);
      expect(result.strokes, isEmpty);
      expect(result.originalInk.single.id, 'a');
      final dir = await Directory.systemTemp.createTemp();
      try {
        final renderer = CanvasSceneRenderer(result);
        final pdf = File('${dir.path}/review.pdf'), png = File('${dir.path}/review.png');
        await renderer.pdf(pdf);
        await renderer.png(png);
        expect(await pdf.length(), greaterThan(300));
        expect(await png.length(), greaterThan(100));
      } finally {
        await dir.delete(recursive: true);
      }
    });
    d.review.original = true;
    expect((await snapshot()).strokes.single.id, 'a');
  });
}
