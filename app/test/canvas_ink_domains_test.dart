import 'dart:ui' show PictureRecorder;

import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/canvas_selection_transform.dart';
import 'package:coursive/features/study_canvas/study_canvas_paint.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/retained_ink.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show debugOnProfilePaint;
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

StudyCard _paper(String id, double x) => StudyCard(
  id: id,
  type: 'text',
  format: 'markdown',
  layer: 'main',
  rect: Rect.fromLTWH(x, 200, 350, 360),
  text: List.filled(15, 'Lecture $id').join('\n\n'),
);

class _History extends StudyStroke {
  _History(String id)
    : super(
        id: id,
        layer: 'main',
        width: 3,
        color: 0xff000000,
        points: const [InkPoint(Offset(250, 600), .6), InkPoint(Offset(550, 600), .6)],
      );

  int reads = 0;
  @override
  String get layer {
    reads++;
    return super.layer;
  }
}

void main() {
  test('one fitted stroke publishes its final card delta only and preserves both undo steps', () async {
    final d = sheet()..cards.addAll([_paper('a', 200), _paper('b', 640)]);
    addTearDown(d.dispose);
    final events = <String>[];
    d.addListener(() => events.add('structure'));
    d.inkChanges.onCommit = () => events.add('save');
    d.inkChanges.world.addListener(() => events.add('world'));
    final a = d.inkChanges.paper('a');
    a.addListener(() => events.add('a/${a.added.single.points.length}'));
    d.inkChanges.paper('b').addListener(() => events.add('b'));
    final raw = stroke('mark').withPoints(stroke('mark').points, anchor: 'a');
    final fitted = raw.withPoints([raw.points.first, raw.points.last]);
    d.addStroke(raw, fitted: fitted);
    expect(events, ['save', 'a/2']);
    expect(a.added, isEmpty);
    expect(d.strokes.single.space, InkSpace.markdown);
    await d.undo();
    expect(d.strokes.single.points.length, raw.points.length);
    expect(d.strokes.single.space, InkSpace.markdown);
    await d.undo();
    expect(d.strokes, isEmpty);
    d.redo();
    d.redo();
    expect(d.strokes.single.points.length, 2);
  });

  test('paper subscriptions survive reattachment and retire with the last reader', () {
    final d = sheet()..cards.add(_paper('a', 200));
    addTearDown(d.dispose);
    final changes = d.inkChanges;
    final cached = changes.paper('a');
    for (var i = 0; i < 300; i++) {
      changes.paper('unmounted$i');
    }
    expect(changes.activePapers, 0);

    final focused = changes.paper('a');
    final events = <String>[];
    void canvas() {
      events.add('canvas');
      cached.removeListener(canvas);
    }

    void focus() => events.add('focus');
    focused.addListener(focus);
    cached.addListener(canvas);
    expect(changes.activePapers, 1);
    changes.invalidatePaper('a');
    expect(events, ['focus', 'canvas']);
    expect(changes.activePapers, 1);
    focused.removeListener(focus);
    expect(changes.activePapers, 0);

    cached.addListener(canvas);
    final mark = stroke('again');
    d.addStroke(mark.withPoints(mark.points, anchor: 'a'));
    expect(events, ['focus', 'canvas', 'canvas']);
    expect(changes.activePapers, 0);
  });

  testWidgets('deleting visible paper releases its listener even when undo retains the card', (t) async {
    final seed = sheet()..cards.addAll([_paper('a', 200), _paper('b', 640)]);
    final key = await fixture.open(t, fixture.FixtureApi(seed.json()));
    final d = key.currentState!.document!;
    expect(d.inkChanges.activePapers, 2);
    d.checkpoint();
    d.cards.removeLast();
    d.changed();
    await t.pumpAndSettle();
    expect(d.inkChanges.activePapers, 1);
    await d.undo();
    await t.pumpAndSettle();
    expect(d.inkChanges.activePapers, 2);
    d.redo();
    await t.pumpAndSettle();
    expect(d.inkChanges.activePapers, 1);
    await fixture.close(t);
    expect(d.inkChanges.activePapers, 0);
  });

  testWidgets('100 crosses on the canvas and paper A never visit old ink or paint paper B', (t) async {
    final seed = sheet()..cards.addAll([_paper('a', 200), _paper('b', 640)]);
    final api = fixture.FixtureApi(seed.json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    final history = _History('old');
    d.strokes.addAll([history, for (int i = 0; i < 512; i++) stroke('s$i', y: 600)]);
    d.changed();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final body = find.descendant(
      of: find.byKey(const PageStorageKey('study-reader/b')),
      matching: find.byType(RichText),
    );
    expect(body, findsWidgets);
    final watched = {
      for (final e in body.evaluate()) e.renderObject,
      t.renderObject(find.byKey(const ValueKey('study-paper-ink/b'))),
    };
    final oldPaint = debugOnProfilePaint;
    int unrelated = 0, painted = 0, structure = 0;
    debugOnProfilePaint = (o) {
      if (watched.contains(o)) unrelated++;
    };
    CanvasInkScene.onPaperPaint = (id) {
      if (id == 'a') painted++;
      if (id == 'b') unrelated++;
    };
    try {
      expect(history.reads, greaterThan(0));
      history.reads = 0;
      d.addListener(() => structure++);
      for (int i = 0; i < 100; i++) {
        final p = origin + Offset((i < 50 ? 240.0 : 1060.0) + (i % 10) * 23, 290.0 + i ~/ 10 * 20);
        for (final delta in [const Offset(14, 0), const Offset(0, 14)]) {
          final pen = await t.startGesture(p - delta / 2, kind: PointerDeviceKind.stylus);
          await pen.moveBy(delta);
          await pen.up();
          await t.pump(const Duration(milliseconds: 8));
        }
      }
      expect(d.inkOnCard('a'), hasLength(100));
      expect(d.strokes, hasLength(713));
      expect(structure, 0);
      expect(history.reads, 0);
      expect(painted, greaterThanOrEqualTo(100));
      expect(unrelated, 0);
    } finally {
      CanvasInkScene.onPaperPaint = null;
      debugOnProfilePaint = oldPaint;
    }
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(api.doc['strokes'], hasLength(713));
    await fixture.close(t);
  });

  test('raster reuse preserves marker backdrop and rejects oversized texture allocations', () {
    final budget = CanvasRasterBudget(TargetPlatform.android, 2);
    final rows = [for (int i = 0; i < 192; i++) (stroke('s$i'), false)];
    final prefix = inkRasterTiles(rows, budget, preview: false).single;
    expect(prefix.end, rows.length);
    expect(budget.fullResolutionInk(prefix.area.size, 1, preview: false), isTrue);
    final marker = StudyStroke(
      id: 'marker',
      tool: 'highlighter',
      points: rows.first.$1.points,
      color: 0xffff0000,
      width: 18,
      layer: 'main',
    );
    rows[76] = (marker, false);
    expect(inkRasterTiles(rows, budget, preview: false).last.end, lessThanOrEqualTo(76));
    rows[0] = (stroke('far', y: 8000), false);
    expect(inkRasterTiles(rows, budget, preview: false), isEmpty);
    rows[0] = (marker, false);
    expect(inkRasterTiles(rows, budget, preview: false), isEmpty);
  });

  test('sparse islands use their vector batches without sampling transparent gutters', () {
    final budget = CanvasRasterBudget(TargetPlatform.android, 1);
    final rows = [
      for (final offset in [Offset.zero, const Offset(2400, 0)])
        for (var i = 0; i < 84; i++)
          (stroke('${offset.dx}-$i').withPoints([
            InkPoint(offset + Offset(i % 8 * 40.0, i ~/ 8 * 12.0), .5),
            InkPoint(offset + Offset(i % 8 * 40.0 + 16, i ~/ 8 * 12.0 + 2), .5),
          ]), false),
    ];
    expect(inkRasterTiles(rows.sublist(0, 84), budget, preview: false).single.end, 84);
    expect(inkRasterTiles(rows, budget, preview: false), isEmpty);
    final pictures = CanvasInkPictures();
    addTearDown(pictures.dispose);
    var recorded = 0;
    CanvasInkPictures.debugOnRecord = (_, _) => recorded++;
    addTearDown(() => CanvasInkPictures.debugOnRecord = null);
    final capture = PictureRecorder();
    final target = Canvas(capture);
    pictures.paint(target, rows);
    final initial = recorded;
    expect(initial, greaterThan(0));
    pictures.paint(target, rows);
    expect(recorded, initial);
    capture.endRecording().dispose();
  });

  test('line endings may cross a texture edge without shrinking an isolated batch', () {
    final budget = CanvasRasterBudget(TargetPlatform.android, 4);
    (StudyStroke, bool) mark(double x, double y, {StudyBrush? brush}) {
      final points = [InkPoint(Offset(x, y), 1), InkPoint(Offset(x + 12, y + 1), 1)];
      return (stroke('$x-$y').withPoints(points, brush: brush), false);
    }

    // The 31st stroke of each line crosses the 4096-pixel edge.
    final lines = [for (var y = 0; y < 3; y++) for (var x = 0; x < 31; x++) mark(34.0 * x, 20.0 * y)];
    final tint = mark(1020, 42, brush: const StudyBrush(opacity: .5));
    final batch = [for (var i = 0; i < 84; i++) mark(9.5 * i, 0)];
    for (final preview in [false, true]) {
      final tiles = inkRasterTiles([...lines, tint, mark(0, 44)], budget, preview: preview);
      expect(tiles.last.end, lines.length);
      expect(inkRasterTiles(lines, budget, preview: preview, zoom: 1.25), isEmpty);
      final isolated = inkRasterTiles([...batch, mark(1040, 0)], budget, preview: preview);
      expect(isolated.single.end, batch.length);
      expect(budget.fullResolutionInk(isolated.single.area.size, 1.25, preview: preview), isTrue);
    }
    // Here the area budget alone forces a split. Keep the short outlier in the vector suffix.
    final large = [
      for (var i = 0; i < 40; i++) mark(19.0 * i, 7.5 * i),
      mark(749, 380),
      for (var i = 0; i < 50; i++) mark(320, 220.0 + i),
    ];
    expect(inkRasterTiles(large, budget, preview: false), isEmpty);
  });

  test('spaced lines retain their native pixels and exact vector suffix', () {
    final budget = CanvasRasterBudget(TargetPlatform.android, 2.5);
    final rows = [
      for (var i = 0; i < 250; i++)
        (stroke('s$i').withPoints([
          InkPoint(Offset(i % 25 * 55.0, i ~/ 25 * 75.0), .5),
          InkPoint(Offset(i % 25 * 55.0 + 23, i ~/ 25 * 75.0 + 4), .5),
        ]), false),
    ];
    final original = inkRasterTiles(rows, budget, preview: false, zoom: .8);
    final bands = inkRasterTiles(rows, budget, preview: false, zoom: 1.25);
    int pixels(List<InkTile> tiles) => tiles.fold(0, (sum, t) => sum + budget.inkPixels(t.area.size, 1)!);
    expect(bands.last.end, original.last.end);
    expect(pixels(bands), lessThan(pixels(original) ~/ 2));
    expect(bands.length, lessThanOrEqualTo(32));
    for (final band in bands.where((b) => b.start < original.first.end)) {
      final dy = (band.area.top - original.first.area.top) * budget.pixelRatio;
      expect(dy, closeTo(dy.round(), 1e-6));
      for (final (s, _) in rows.getRange(band.start, band.end)) {
        expect(band.area.contains(s.bounds.topLeft), isTrue);
        expect(band.area.contains(s.bounds.bottomRight), isTrue);
      }
    }
  });

  test('wide ink reuses full-resolution runs within a shared allocation and in document order', () {
    final budget = CanvasRasterBudget(TargetPlatform.android, 2.5);
    final rows = [
      for (int i = 0; i < 350; i++)
        (stroke('s$i', y: (i ~/ 35) * 75.0).withPoints([
          InkPoint(Offset(i % 35 * 55.0, i ~/ 35 * 75.0), .5),
          InkPoint(Offset(i % 35 * 55.0 + 23, i ~/ 35 * 75.0 + 6), .5),
        ]), false),
    ];
    for (final preview in [false, true]) {
      final tiles = inkRasterTiles(rows, budget, preview: preview);
      expect(tiles.length, greaterThan(1));
      var next = 0;
      var pixels = 0;
      for (final tile in tiles) {
        expect(tile.start, next);
        for (; next < tile.end; next++) {
          final mark = rows[next].$1;
          expect(tile.area.contains(mark.bounds.topLeft), isTrue);
          expect(tile.area.contains(mark.bounds.bottomRight), isTrue);
        }
        pixels += budget.inkPixels(tile.area.size, 1)!;
      }
      expect(next, rows.length);
      expect(pixels, lessThanOrEqualTo(budget.inkLimit(preview: preview)));
    }
  });

  testWidgets('camera scale changes retain the sampled raster until its ink changes', (t) async {
    final cache = CanvasInkPictures();
    addTearDown(cache.dispose);
    final first = stroke('first');
    Future<void> frame(double ratio, StudyStroke mark) => t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(),
        child: Center(
          child: SizedBox.square(
            dimension: 160,
            child: CanvasStoredInkLayer(
              painter: CanvasInkScene([(mark, false)], const Rect.fromLTWH(280, 275, 160, 160), cache),
              pixelRatio: ratio,
            ),
          ),
        ),
      ),
    );
    double sampled() => MediaQuery.devicePixelRatioOf(t.element(find.byType(SnapshotWidget)));
    await frame(1, first);
    expect(sampled(), 1);
    for (final scale in [.11, .2, .75, 1.5]) {
      await frame(scale, first);
      expect(sampled(), 1);
    }
    await frame(1.5, stroke('changed'));
    expect(sampled(), 1.5);
  });

  testWidgets('lasso VSync merges preview queries and drops pending work on release', (t) async {
    final transform = CanvasSelectionTransform();
    addTearDown(transform.dispose);
    final d = sheet()..strokes.addAll([for (int i = 0; i < 200; i++) stroke('s$i', y: 300.0 + i)]);
    addTearDown(d.dispose);
    expect(d.inkPointCount, greaterThan(10000));
    var passes = 0;
    var right = 240.0;
    Set<String> selected = {};
    Set<String> query(bool preview) => d.strokesInPolygon(
      [const Offset(280, 240), Offset(right, 240), Offset(right, 520), const Offset(280, 520)],
      freeOnly: true,
      preview: preview,
    );
    void preview() {
      passes++;
      selected = query(true);
    }

    for (int i = 0; i < 120; i++) {
      right += 3;
      transform.scheduleLasso(preview);
    }
    expect(passes, 0);
    await t.pump();
    expect(passes, 1);
    expect(selected, hasLength(200));
    right = 290;
    transform.scheduleLasso(preview);
    transform.cancelLasso();
    selected = query(false);
    await t.pump();
    expect(passes, 1);
    expect(selected, isEmpty);
  });

  test('pressure grazes still distinguish a hit from a miss far from the origin', () {
    final d = sheet();
    addTearDown(d.dispose);
    // At this offset the native intersection can reject the two adjoining
    // pressure-dependent outlines. None of the centers lies inside the box.
    const origin = Offset(1000000, -1000000);
    d.strokes.add(
      StudyStroke(
        id: 'brush',
        layer: 'main',
        width: 39.8,
        brush: const StudyBrush(family: 'brush', pressure: 1),
        color: 0xff112233,
        points: [
          InkPoint(origin + const Offset(166, 255.4), .8),
          InkPoint(origin + const Offset(204, 241.6), 0),
          InkPoint(origin + const Offset(242, 242.9), .7),
        ],
      ),
    );
    List<Offset> box(double height) => [
      origin,
      origin + const Offset(300, 0),
      origin + Offset(300, height),
      origin + Offset(0, height),
    ];
    expect(d.strokesInPolygon(box(240)), {'brush'});
    expect(d.strokesInPolygon(box(232)), isEmpty);
  });

  test('a narrow lasso between samples keeps pressure, taper and cap geometry at release', () {
    final d = sheet();
    addTearDown(d.dispose);
    for (final (id, brush) in [
      ('round', const StudyBrush(pressure: 1)),
      ('taper', const StudyBrush(taperStart: 1, taperEnd: 1)),
      ('square', const StudyBrush(squareTip: true)),
      ('marker', const StudyBrush(family: 'highlighter')),
    ]) {
      d.strokes.add(
        StudyStroke(
          id: id,
          layer: 'main',
          width: 6,
          tool: id == 'marker' ? 'highlighter' : 'pen',
          brush: brush,
          color: 0xff345678,
          points: [
            for (var i = 0; i <= 20; i++) InkPoint(Offset(i * 12.0, 50), i >= 10 && i <= 12 ? 1 : .05),
          ],
        ),
      );
    }
    // None of these narrow cuts contains a sample center. Compare the
    // result to full, untrimmed brush outlines at the ends and middle.
    for (final x in [-2.0, 5.0, 41.0, 125.0, 139.0, 233.0, 241.0]) {
      final box = Rect.fromLTWH(x, 52, 2, 3);
      final full = <String>{
        for (final s in d.strokes)
          if (!Path.combine(
            PathOperation.intersect,
            Path()..addRect(box),
            studyStrokeOutline(s),
          ).getBounds().isEmpty)
            s.id,
      };
      expect(d.strokesInPolygon([box.topLeft, box.topRight, box.bottomRight, box.bottomLeft]), full);
    }
  });

  test('the square end of a single highlighter dab is part of the lasso outline', () {
    final d = sheet();
    addTearDown(d.dispose);
    for (final square in [true, false]) {
      d.strokes.add(
        StudyStroke(
          id: square ? 'square' : 'round',
          layer: 'main',
          tool: 'highlighter',
          color: 0xff00ff00,
          width: 20,
          brush: StudyBrush(family: 'highlighter', squareTip: square),
          points: const [InkPoint(Offset(60, 60), 1)],
        ),
      );
    }
    const diagonal = [Offset.zero, Offset(60, 60), Offset(120, 120)];
    const retraced = [Offset.zero, Offset(60, 60), Offset(120, 0), Offset(60, 60), Offset.zero];
    expect(d.eraseLasso(diagonal), isFalse);
    expect(d.eraseLasso(retraced), isFalse);
    const corner = [Offset(50, 50), Offset(52, 50), Offset(52, 52), Offset(50, 52)];
    expect(d.strokesInPolygon(corner), {'square'});
  });

  test('preview sees a sparse crossing and exact release tests the pressure outline', () async {
    final d = sheet();
    addTearDown(d.dispose);
    const polygon = [Offset(50, 50), Offset(80, 50), Offset(80, 70), Offset(50, 70)];
    StudyStroke line(String id, double y) => StudyStroke(
      id: id,
      layer: 'main',
      width: 20,
      brush: const StudyBrush(pressure: 1),
      color: 0xff000000,
      points: [InkPoint(Offset(0, y), 0), InkPoint(Offset(130, y), 0)],
    );
    d.strokes.addAll([line('crossing', 60), line('graze', 43)]);
    expect(d.strokesInPolygon(polygon, preview: true), {'crossing', 'graze'});
    expect(d.strokesInPolygon(polygon), {'crossing'});
    d.layers.addAll([
      StudyLayer('locked', 'Locked', locked: true),
      StudyLayer('hidden', 'Hidden', visible: false),
    ]);
    for (final id in ['locked', 'hidden']) {
      final mark = line(id, 60);
      d.strokes.add(mark.withPoints(mark.points, layer: id));
    }
    final original = d.strokes.toList();
    d.beginErase();
    expect(d.eraseLasso(const [Offset(30, 60), Offset(60, 60), Offset(100, 60)]), isFalse);
    expect(d.eraseLasso(polygon), isTrue);
    d.finishErase(cancel: false);
    expect(d.strokes.map((s) => s.id), ['graze', 'locked', 'hidden']);
    await d.undo();
    expect(d.strokes, original);
  });
}
