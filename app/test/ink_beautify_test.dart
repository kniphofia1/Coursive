import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/ink_centerlines.dart';
import 'package:coursive/features/study_canvas/ink_fit.dart';
import 'package:coursive/features/study_canvas/ink_review_request.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/export/canvas_scene_renderer.dart';

StudyStroke pen(String id, List<Offset> points) => StudyStroke(
  id: id,
  layer: 'main',
  color: 0xff243b92,
  width: 2,
  brush: const StudyBrush(family: 'fountain'),
  points: [
    for (final (i, p) in points.indexed)
      InkPoint(p, .6 + i / points.length * .2),
  ],
);
InkReviewRequest request(StudyDocument d) =>
    InkReviewRequest(d.strokes.toList(), d.strokes.map(d.worldStroke).toList());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late InkCenterlines data;
  setUpAll(() async {
    data = await InkCenterlines.load();
  });
  test('native medians keep a Chinese term on one baseline with no reflow, recover original and erase one stroke', () async {
    final d = StudyDocument();
    final glyphs = <Map>[];
    for (final (i, rune) in '进程三态转换'.runes.indexed) {
      final paths = data.glyph(rune)!;
      final ids = <String>[];
      for (final (j, path) in paths.indexed) {
        final id = 's${i}_$j';
        ids.add(id);
        d.strokes.add(
          pen(id, [
            for (final p in path) p * .22 + Offset(80 + i * 60, 80 + i * .6),
          ]),
        );
      }
      glyphs.add({
        'char': String.fromCharCode(rune),
        'confidence': .99,
        'sourceStrokeIds': ids,
      });
    }
    final before = jsonEncode(d.json());
    final q = request(d);
    final block = {
      'kind': 'text',
      'confidence': .99,
      'sourceStrokeIds': q.sources.keys.toList(),
      'glyphs': glyphs,
    };
    final next = q.refine(blocks: [block], library: data);
    expect(q.apply(d, next), true);
    expect(d.json().containsKey('ink_beautify'), false);
    final bottoms = <double>[];
    for (final glyph in glyphs) {
      final ss = [for (final id in glyph['sourceStrokeIds']) d.strokeById(id)!];
      bottoms.add(sampleBounds(ss).bottom);
      expect(
        ss.first.points.last.pressure,
        lessThan(ss.first.points[ss.first.points.length ~/ 2].pressure),
      );
      expect(ss.first.brush, same(q.source.first.brush));
      expect(ss.first.color, 0xff243b92);
    }
    expect((bottoms..sort()).last - bottoms.first, lessThan(10));
    final clean = jsonEncode(d.json());
    expect(clean, isNot(before));
    await d.undo();
    expect(jsonEncode(d.json()), before);
    d.redo();
    expect(jsonEncode(d.json()), clean);
    final bar = d.strokeById('s2_0')!,
        mid = bar.points[bar.points.length ~/ 2].p;
    d.beginErase();
    d.erase(mid, mid + const Offset(1, 0), 1);
    d.finishErase(cancel: false);
    expect(d.strokeById('s2_1'), isNotNull);
    expect(jsonEncode(d.json()), isNot(clean));
    await d.undo();
    expect(jsonEncode(d.json()), clean);
  });
  test('uncertain glyphs, rare glyphs, hallucinated characters and 2D math keep their strokes and pressure', () {
    final d = StudyDocument();
    for (final (i, path) in data.glyph('转'.runes.single)!.indexed) {
      d.strokes.add(pen('s$i', path.map((p) => p * .2).toList()));
    }
    final q = request(d), ids = d.strokes.map((s) => s.id).toList();
    for (final (kind, char, score) in [
      ('text', '模', 1.0),
      ('text', '转', .6),
      ('text', '𫜰', .99),
      ('complex_derivation', '转', 1.0),
      ('uncertain', '转', 1.0),
    ]) {
      final row = {
        'kind': kind,
        'confidence': 1,
        'sourceStrokeIds': ids,
        'glyphs': [
          {'char': char, 'confidence': score, 'sourceStrokeIds': ids},
        ],
      };
      final next = q.refine(blocks: [row], library: data);
      for (final s in d.strokes) {
        final points = next[s.id]!.single.points;
        expect(points.first.p, s.points.first.p);
        expect(points.last.p, s.points.last.p);
        expect(points.map((p) => p.pressure), s.points.map((p) => p.pressure));
      }
      expect(
        () => q.refine(blocks: [row, row], library: data),
        throwsFormatException,
      );
    }
    expect(
      'swtchPCB0123456789Tw=z/αβ∑→'.runes.every((r) => data.glyph(r) != null),
      true,
    );
  });
  test(
    'similar outlines cannot override stroke length or contact evidence',
    () {
      for (final pair in ['未末', '士土', '己已', '人入', '干于', '5S', '8B']) {
        final raw = data.glyph(pair.runes.first)!;
        final ink = [for (final (i, path) in raw.indexed) pen('s$i', path)];
        expect(resembles(ink, raw, pair.runes.first >= 0x3400), true);
        expect(
          resembles(
            ink,
            data.glyph(pair.runes.last)!,
            pair.runes.first >= 0x3400,
          ),
          false,
          reason: pair,
        );
      }
    },
  );

  test(
    'a tiled pen contact stays connected and cannot be partially replaced',
    () {
      final d = StudyDocument();
      final raw = data.glyph('三'.runes.single)!;
      for (final (i, line) in raw.indexed) {
        final source = pen('s$i', [
          for (var n = 1; n < line.length; n++)
            for (var j = 0; j < 80; j++)
              Offset.lerp(line[n - 1], line[n], j / 80)! * .23,
          line.last * .23,
        ]);
        d.strokes.addAll(StudyDocument.chunks(source));
      }
      expect(d.strokes.length, greaterThan(3));
      final original = d.strokes.toList(), q = request(d);
      final ids = q.sources.keys.toList();
      final block = {
        'kind': 'text',
        'sourceStrokeIds': ids,
        'confidence': 1,
        'glyphs': [
          {'char': '三', 'confidence': 1, 'sourceStrokeIds': ids},
        ],
      };
      final edited = q.refine(blocks: [block], library: data);
      expect(q.apply(d, edited), isTrue);
      expect(d.strokes.first.points.first.pressure, lessThan(.5));
      expect(d.strokes.map((s) => s.id), ids);
      final contacts = InkContact.collect(d.strokes.toList());
      expect(contacts, hasLength(3));
      final partial = InkReviewRequest([d.strokes.first], [d.strokes.first]);
      expect(partial.apply(d, partial.refine()), isFalse);
      expect(original.first.gesture, d.strokes.first.gesture);
      expect(
        () => q.refine(
          blocks: [
            {
              'kind': 'uncertain',
              'confidence': 0,
              'sourceStrokeIds': [ids.first],
            },
          ],
        ),
        throwsFormatException,
      );
    },
  );

  test('inline math and Greek keep the written subscript positions', () {
    final d = StudyDocument();
    final glyphs = <Map>[];
    for (final (i, c) in 'Tw=Tz/Tsαβ∑'.runes.indexed) {
      final ids = <String>[];
      final sub = const {1, 4, 7}.contains(i);
      for (final (j, line) in data.glyph(c)!.indexed) {
        final id = 'g${i}_$j';
        ids.add(id);
        d.strokes.add(
          pen(id, [
            for (final v in line)
              v * (sub ? .2 : .32) + Offset(i * 52, sub ? 35 : 0),
          ]),
        );
      }
      glyphs.add({
        'char': String.fromCharCode(c),
        'confidence': 1,
        'sourceStrokeIds': ids,
      });
    }
    final q = request(d);
    final block = {
      'kind': 'inline_math',
      'sourceStrokeIds': q.sources.keys.toList(),
      'confidence': 1,
      'glyphs': glyphs,
    };
    final next = q.refine(blocks: [block], library: data);
    for (final glyph in glyphs) {
      final ids = glyph['sourceStrokeIds'] as List<String>;
      final ink = [for (final id in ids) next[id]!.single];
      final before = sampleBounds([for (final id in ids) q.sources[id]!]);
      expect(sampleBounds(ink).center.dy, closeTo(before.center.dy, .001));
      expect(
        ink.first.points.first.pressure,
        lessThan(.5),
        reason: glyph['char'],
      );
    }
  });
  test('anchored arrow retains the true tip and shaft origin offline', () {
    final points = [
      const Offset(100, 200),
      const Offset(400, 201),
      const Offset(330, 145),
      const Offset(400, 201),
      const Offset(330, 255),
    ];
    final source = pen('a', [
      for (var i = 1; i < points.length; i++)
        for (var j = 0; j < 30; j++)
          Offset.lerp(points[i - 1], points[i], j / 30)!,
      points.last,
    ]);
    final d = StudyDocument()..strokes = [source];
    final fitted = request(d).refine()['a']!.single.points;
    expect(fitted, hasLength(5));
    expect(fitted.first.p, points.first);
    expect(fitted[1].p, points[1]);
    expect(fitted[3].p, points[1]);
  });
  for (final space in InkSpace.values) {
    test(
      'native ${space.wire} cleanup preserves identity, movement, scaling, save and stale guards',
      () async {
        final d = StudyDocument();
        final card = StudyCard(
          id: 'card',
          type: space == InkSpace.pdf ? 'pdfdoc' : 'text',
          format: 'markdown',
          layer: 'main',
          rect: const Rect.fromLTWH(100, 100, 600, 700),
          page: 1,
        )..pageAspect = .75;
        d.cards.add(card);
        final world = pen('a', [
          const Offset(230, 230),
          const Offset(244, 236),
          const Offset(260, 238),
        ]);
        final s = space == InkSpace.world
            ? world
            : d.surfaceFor(card)!.encode(world);
        d.strokes = [s];
        final q = request(d), next = q.refine();
        d.addStroke(pen('other', [const Offset(16, 16)]));
        expect(q.apply(d, next), true);
        final clean = d.strokes.first;
        expect(clean.space, space);
        expect(clean.width, s.width);
        expect(clean.anchor, s.anchor);
        expect(clean.page, s.page);
        final from = d.worldStroke(clean).bounds.center;
        final session = StudyTransformSession(d, {}, {'a'}, pivot: from);
        session.preview(translation: const Offset(10, 10), scale: 1.1);
        expect(session.commit(), true);
        expect(d.strokes.first.width, closeTo(s.width * 1.1, .0001));
        session.dispose();
        expect(q.apply(d, next), false);
        await d.undo();
        final copy = StudyDocument.fromJson(jsonDecode(jsonEncode(d.json())));
        expect(copy.strokes.first.json(), clean.json());
        await d.undo();
        expect(d.strokes.first, same(s));
        expect(d.strokes.last.id, 'other');
      },
    );
  }
  test('PNG and PDF snapshots consume the edited contact paths', () async {
    final d = StudyDocument()
      ..strokes = [
        pen('a', [
          const Offset(20, 20),
          const Offset(35, 21),
          const Offset(50, 20),
        ]),
      ];
    final q = request(d);
    expect(q.apply(d, q.refine()), true);
    final snapshot = await ExportSnapshot.capture(
      d,
      canvasId: 'board',
      title: 'test',
      asset: (_) async => Uint8List(0),
      conversation: (_) async => {},
    );
    expect(snapshot.strokes.single.json(), d.strokes.single.json());
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final renderer = CanvasSceneRenderer(snapshot);
    final pdf = File('${dir.path}/contact.pdf'),
        png = File('${dir.path}/contact.png');
    await renderer.pdf(pdf);
    await renderer.png(png);
    expect(await pdf.length(), greaterThan(300));
    expect(await png.length(), greaterThan(100));
  });
}
