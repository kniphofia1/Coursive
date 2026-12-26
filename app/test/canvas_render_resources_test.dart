import 'dart:convert';
import 'dart:isolate';
import 'dart:ui';

import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

class _Trace extends StudyStroke {
  _Trace(String id, int n)
    : super(
        id: id,
        layer: 'main',
        width: 2,
        color: 0xff000000,
        points: [
          for (int i = 0; i < n; i++) InkPoint(Offset(i.toDouble(), 5), .7),
        ],
      );
  int paints = 0;
  @override
  void recordInk(Canvas canvas, {bool dark = false}) {
    paints++;
    super.recordInk(canvas, dark: dark);
  }
}

void main() {
  test('reader replay survives shared strokes leaving either document', () {
    final recorder = PictureRecorder(), ink = _Trace('one', 8);
    final canvas = Canvas(recorder);
    final a = StudyDocument()..strokes.add(ink);
    ink.paint(canvas);
    final b = StudyDocument()..strokes.add(ink);
    ink.paint(canvas);
    expect(ink.paints, 2);
    a.strokes.clear();
    ink.paint(canvas);
    expect(ink.paints, 2);
    a.strokes.add(ink);
    ink.paint(canvas);
    a.dispose();
    ink.paint(canvas);
    expect(ink.paints, 4);
    b.dispose();
    recorder.endRecording().dispose();
  });

  test(
    'replaying a stroke after undo preserves pixels and detached JSON',
    () async {
      final doc = StudyDocument();
      addTearDown(doc.dispose);
      final stroke = _Trace('shared', 22);
      doc.addStroke(stroke);

      Future<List<int>> render({required bool raw, required bool dark}) async {
        final recorder = PictureRecorder();
        final canvas = Canvas(recorder)
          ..drawColor(const Color(0xffdddddd), BlendMode.src)
          ..translate(2, 2)
          ..scale(1.25);
        if (raw) {
          stroke.recordInk(canvas, dark: dark);
        } else {
          stroke.paint(canvas, dark: dark);
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(36, 20);
        final data = await image.toByteData();
        image.dispose();
        picture.dispose();
        return data!.buffer.asUint8List();
      }

      for (final dark in [false, false, true, true]) {
        final expected = await render(raw: true, dark: dark);
        expect(await render(raw: false, dark: dark), orderedEquals(expected));
      }
      await doc.undo();
      expect(doc.strokes, isEmpty);
      doc.redo();
      expect(doc.strokes.single, same(stroke));
      final expected = await render(raw: true, dark: true);
      expect(await render(raw: false, dark: true), orderedEquals(expected));
      final snapshot = doc.saveSnapshot();
      expect(
        await Isolate.run(() => jsonEncode(snapshot)),
        jsonEncode(doc.json(includeView: false)),
      );
    },
  );

  test('direct reader pictures retire with each stroke or the document', () {
    final recorder = PictureRecorder(), ink = _Trace('s', 65);
    final canvas = Canvas(recorder), doc = StudyDocument();
    final captured = <Picture>[];
    final previous = Picture.onCreate;
    Picture.onCreate = (picture) {
      captured.add(picture);
      previous?.call(picture);
    };
    addTearDown(() {
      Picture.onCreate = previous;
      recorder.endRecording().dispose();
    });
    doc.strokes.add(ink);
    ink.paint(canvas);
    ink.paint(canvas);
    expect(ink.paints, 1);
    final light = captured.single;
    ink.paint(canvas, dark: true);
    expect(light.debugDisposed, isTrue);
    final dark = captured.last;
    doc.strokes.removeAt(0);
    expect(dark.debugDisposed, isTrue);
    doc.strokes.add(ink);
    ink.paint(canvas);
    final rebound = captured.last;
    doc.strokes = [ink];
    expect(rebound.debugDisposed, isTrue);
    ink.paint(canvas);
    doc.dispose();
    expect(captured.length, 4);
    expect(captured.every((picture) => picture.debugDisposed), isTrue);
    ink.paint(canvas);
    expect(captured.length, 4);
  });

  test('bounded reader replay does not duplicate batch or oversized ink', () {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder), doc = StudyDocument();
    final ink = List.generate(2049, (i) => _Trace('r$i', 3));
    final long = _Trace('legacy', 66);
    doc.strokes.addAll([...ink, long]);
    final created = <Picture>[];
    final previous = Picture.onCreate;
    Picture.onCreate = (p) {
      created.add(p);
      previous?.call(p);
    };
    addTearDown(() {
      Picture.onCreate = previous;
      recorder.endRecording().dispose();
    });
    final batch = CanvasInkPictures();
    batch.paint(canvas, [(ink.first, false), (ink.last, false)]);
    expect(created.length, 1);
    batch.clear();
    expect(created.single.debugDisposed, isTrue);
    long.paint(canvas);
    expect(created.length, 1);
    for (final stroke in ink) {
      stroke.paint(canvas);
    }
    expect(created.length, 2050);
    expect(created[1].debugDisposed, isTrue);
    expect(created.skip(2).any((p) => p.debugDisposed), isFalse);
    doc.dispose();
    expect(created.every((p) => p.debugDisposed), isTrue);
  });

  test(
    'pictures reuse ordered ranges only while all identities and tones match',
    () {
      final resources = CanvasInkPictures();
      final recorder = PictureRecorder(),
          ink = [for (var i = 0; i < 150; i++) _Trace('row$i', 3)];
      final canvas = Canvas(recorder);
      void draw(List<_Trace> rows) =>
          resources.paint(canvas, [for (final item in rows) (item, false)]);
      draw(ink);
      expect(resources.length, lessThan(10));
      draw(ink);
      expect(ink.every((s) => s.paints == 1), isTrue);
      final replacement = _Trace('row15', 3);
      draw([...ink.take(15), replacement, ...ink.skip(16)]);
      expect(replacement.paints, 1);
      expect(ink.last.paints, 1);
      resources.paint(canvas, [(ink.first, false), (ink[1], true)]);
      expect(ink[1].paints, greaterThan(2));
      resources.clear();
      recorder.endRecording().dispose();
    },
  );

  test('cached layers match source pixels across overlapping pens, edits and reordering', () async {
    final resources = CanvasInkPictures(maxPictures: 3, maxPoints: 200);
    addTearDown(resources.clear);
    final ink = [
      for (var i = 0; i < 90; i++)
        (
          StudyStroke(
            id: 's$i',
            layer: 'main',
            color: i.isEven ? 0xff124789 : 0xfffe429e,
            tool: i % 3 == 0 ? 'highlighter' : 'pen',
            width: 5,
            points: [
              InkPoint(Offset(2.5, i % 30 + .5), .7),
              InkPoint(Offset(29.5, 32 - i % 30.0), .9),
            ],
          ),
          i % 4 == 0,
        ),
    ];
    Future<List<int>> render(
      List<(StudyStroke, bool)> rows, {
      required bool cached,
    }) async {
      final recorder = PictureRecorder();
      final c = Canvas(recorder)
        ..drawColor(const Color(0xffededed), BlendMode.src);
      if (cached) {
        resources.paint(c, rows);
      } else {
        for (final (stroke, dark) in rows) {
          stroke.paint(c, dark: dark);
        }
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(32, 32);
      final bytes = await image.toByteData();
      image.dispose();
      picture.dispose();
      return bytes!.buffer.asUint8List();
    }

    final changed = ink[42].$1.withPoints([
      const InkPoint(Offset(4, 30), .7),
    ], color: 0xff11aa11);
    for (final rows in [
      ink,
      ink,
      [...ink.take(42), (changed, false), ...ink.skip(43)],
      ink.sublist(8, 80),
      [...ink.take(2), ...ink.skip(3)],
      ink.reversed.toList(),
      ink,
    ]) {
      final expected = await render(rows, cached: false);
      expect(await render(rows, cached: true), orderedEquals(expected));
      expect(resources.length, lessThanOrEqualTo(3));
      expect(resources.points, lessThanOrEqualTo(200));
    }
  });

  test('vector cache is bounded by sample count and objects, with identity and tone invalidation', () {
    final resources = CanvasInkPictures(maxPictures: 2, maxPoints: 100);
    final recorder = PictureRecorder(),
        old = _Trace('same', 45),
        next = _Trace('same', 45);
    final c = Canvas(recorder);
    for (int i = 0; i < 100; i++) {
      c.translate(1, 2);
      resources.paint(c, [(old, false)]);
    }
    expect(old.paints, 1);
    resources.paint(c, [(next, false)]);
    resources.paint(c, [(old, true)]);
    expect(old.paints, 2);
    expect(next.paints, 1);
    expect(resources.length, 2);
    expect(resources.points, 90);
    resources.paint(c, [(_Trace('third', 75), false)]);
    expect(resources.points, 75);
    final long = _Trace('long', 101);
    resources.paint(c, [(long, true)]);
    expect(long.paints, 1);
    expect(resources.points, 75);
    resources.clear();
    expect(resources.length, 0);
    expect(resources.points, 0);
    recorder.endRecording().dispose();
  });

  test('oversize cards retain detail with hysteresis and a new document starts fresh', () {
    final view = StudyViewportCulling();
    final doc = sheet();
    addTearDown(doc.dispose);
    addTearDown(view.dispose);
    final card = StudyCard(
      id: 'wide',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(100, 200, 1400, 1000),
    );
    bool rich(double z) {
      view.layout(const Rect.fromLTWH(0, 0, 2000, 2000), doc..zoom = z);
      return view.showCard(card);
    }

    expect(rich(.19), false);
    expect(rich(.225), false);
    expect(rich(.245), true);
    expect(rich(.21), true);
    expect(rich(.19), false);
    expect(rich(.32), true);
    view.reset();
    expect(rich(.22), false);
    view.capture = card.rect;
    expect(rich(.08), true);
    view.reset();
  });

  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
  ]) {
    test('display resolution and bounded raster allocation on $platform', () {
      final budget = CanvasRasterBudget(platform, 2);
      expect(
        budget.fullResolutionInk(const Size(1024, 1024), 1, preview: false),
        true,
      );
      expect(
        budget.fullResolutionInk(const Size(1024, 1024), 1.01, preview: false),
        false,
      );
      expect(
        budget.fullResolutionInk(const Size(1024, 1024), 1, preview: true),
        false,
      );
    });
  }

  testWidgets(
    'navigation retains live bodies without raster snapshots',
    (t) async {
      final seed = sheet();
      for (int i = 0; i < 35; i++) {
        seed.cards.add(
          StudyCard(
            id: 'c$i',
            type: 'text',
            text: 'Body $i',
            layer: 'main',
            rect: Rect.fromLTWH(300.0 + 800 * i, 180, 400, 280),
          ),
        );
      }
      await fixture.open(t, fixture.FixtureApi(seed.json()));
      final finder = find.text('Body 0', findRichText: true).first;
      final body = t.widget(finder);
      final p =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
          const Offset(900, 500);
      final a = await t.startGesture(p, pointer: 201);
      final b = await t.startGesture(p + const Offset(180, 0), pointer: 202);
      await t.pump();
      expect(find.byType(SnapshotWidget), findsNothing);
      for (int i = 0; i < 16; i++) {
        await b.moveBy(const Offset(1, 1));
        await t.pump();
        expect(t.widget(finder), same(body));
      }
      await a.up();
      await b.up();
      await t.pumpAndSettle();
      expect(find.byType(SnapshotWidget), findsNothing);
      await fixture.close(t);
      expect(t.binding.transientCallbackCount, 0);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    }),
  );
}
