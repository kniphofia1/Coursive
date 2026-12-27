import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/canvas_card_textures.dart';
import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/foundation.dart' show describeIdentity;
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyDocument _notes(int count) {
  final d = sheet();
  for (var i = 0; i < count; i++) {
    d.cards.add(
      StudyCard(
        id: 'md$i',
        type: 'text',
        layer: 'main',
        source: 'assets/source.md',
        rect: Rect.fromLTWH(180 + i % 2 * 690, 180 + i ~/ 2 * 700, 500, 400),
        text: List.filled(36, 'Reading a retained paragraph').join('\n\n'),
      ),
    );
  }
  return d;
}

void main() {
  test('the texture pool bounds allocations and protects active readers', () {
    final doc = _notes(450);
    final textures = CanvasCardTextures();
    addTearDown(doc.dispose);
    addTearDown(textures.clear);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.indigo, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(CanvasCardTextures.edge, 120);
    addTearDown(image.dispose);
    addTearDown(picture.dispose);
    for (final count in [20, 150, 320]) {
      final cards = doc.cards.take(count);
      textures.layout(cards, {cards.last.id}, zoom: .11);
      expect(textures.frozen(cards.last), isFalse);
      expect(cards.take(20).any(textures.frozen), isFalse);
      final frozen = cards.where(textures.frozen);
      if (count == 20) expect(frozen, isEmpty);
      if (count == 150) expect(frozen, isNotEmpty);
      for (final card in frozen) {
        textures.store(card, image);
      }
      expect(textures.bytes, lessThanOrEqualTo(CanvasCardTextures.byteLimit));
    }
    expect(textures.bytes, inInclusiveRange(1, CanvasCardTextures.byteLimit));
    textures.layout(doc.cards.skip(320), {}, zoom: .11);
    for (final card in doc.cards.skip(320).where(textures.frozen)) {
      textures.store(card, image);
    }
    expect(textures.bytes, lessThanOrEqualTo(CanvasCardTextures.byteLimit));
    final active = doc.cards.last;
    expect(textures.image(active), isNotNull);
    textures.activate(active);
    expect(textures.image(active), isNull);
    textures.clear();
    expect(textures.bytes, 0);
    final tablet = doc.cards.take(20);
    textures.layout(tablet, {}, pixelRatio: 2.5, zoom: .11);
    expect(tablet.where(textures.frozen), isNotEmpty);
    textures.layout(tablet, {}, pixelRatio: 2.5);
    expect(tablet.any(textures.frozen), isFalse);
  });

  test('high-density arrivals share one budget and retain their samples while shrinking', () {
    final d = _notes(150);
    addTearDown(d.dispose);
    for (final card in d.cards) {
      card.rect = card.rect.topLeft & const Size(440, 320);
    }
    final textures = CanvasCardTextures()..begin(d.cards.length);
    addTearDown(textures.clear);
    void admit(int count, double zoom) {
      textures.layout(d.cards.take(count), {d.cards.first.id}, pixelRatio: 2.5, zoom: zoom);
      expect(textures.bytes, inInclusiveRange(1, CanvasCardTextures.byteLimit));
      expect(textures.cached(d.cards.first), isFalse);
    }
    admit(8, 1);
    final native = textures.allocation(d.cards[1]);
    expect(native, isNotNull);
    admit(16, .55);
    final middle = textures.allocation(d.cards[14]);
    expect(middle, isNotNull);
    expect(textures.frozen(d.cards[14]), isTrue);
    admit(150, .11);
    expect(textures.allocation(d.cards[1]), same(native));
    expect(textures.allocation(d.cards[14]), same(middle));
    expect(d.cards.skip(16).every(textures.frozen), isTrue);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.indigo, BlendMode.src);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(160, 120);
    addTearDown(image.dispose);
    addTearDown(picture.dispose);
    for (final card in d.cards.skip(16)) {
      textures.store(card, image);
    }
    final dormant = textures.image(d.cards.last);
    expect(dormant, isNotNull);
    admit(12, 1);
    expect(d.cards.take(12).any(textures.frozen), isFalse);
    expect(textures.allocation(d.cards[1]), same(native));
    expect(textures.image(d.cards.last), same(dormant));
  });

  testWidgets('a crowded stage reuses actual card textures on re-entry', (t) async {
    final source = _notes(27)..zoom = .11;
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final doc = key.currentState!.document!;
    final last = doc.cards.last;
    final snapshot = find.byWidgetPredicate((w) => w is CanvasCardSnapshot && w.card == last);
    final pool = t.widget<CanvasCardSnapshot>(snapshot).pool;
    final image = pool.image(last);
    expect(image, isNotNull);
    expect(pool.bytes, inInclusiveRange(1, CanvasCardTextures.byteLimit));
    final card = find.byKey(ValueKey('study-card/${last.id}'));
    final reader = find.byKey(PageStorageKey('study-reader/${last.id}'));
    expect(reader, findsOneWidget);
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    const center = Offset(850, 640);
    await pad.panZoomStart(center);
    await pad.panZoomUpdate(center, pan: const Offset(-2800, 0));
    await t.pump();
    expect(card, findsNothing);
    await pad.panZoomUpdate(center, pan: Offset.zero);
    await t.pump();
    expect(card, findsOneWidget);
    expect(reader, findsNothing);
    final face = find.descendant(of: card, matching: find.byType(RawImage));
    expect(t.widget<RawImage>(face).image, same(image));
    await pad.panZoomEnd();
    await t.pumpAndSettle();
    final neighbor = doc.cards[doc.cards.length - 2];
    expect(pool.image(neighbor), isNotNull);
    final neighborCard = find.byKey(ValueKey('study-card/${neighbor.id}'));
    final drag = await t.startGesture(t.getCenter(neighborCard) + const Offset(0, 7));
    await drag.moveBy(const Offset(0, -21));
    await t.pump();
    await drag.moveBy(const Offset(0, -16));
    await drag.up();
    await t.pumpAndSettle();
    expect(pool.cached(neighbor), isFalse);
    final body = find.byKey(PageStorageKey('study-reader/${neighbor.id}'));
    final readerScroll = t.widget<SingleChildScrollView>(body).controller!;
    expect(readerScroll.offset, isPositive);
    expect(doc.camera, Offset.zero);
    final pen = await t.startGesture(t.getCenter(card), kind: PointerDeviceKind.stylus);
    await t.pump();
    expect(pool.image(last), isNull);
    expect(reader, findsOneWidget);
    await pen.cancel();
    await fixture.close(t);
    expect(pool.bytes, 0);
  });

  testWidgets('overlapping readers promote their true faces without a viewport departure', (t) async {
    final source = _notes(30)..zoom = .11;
    addTearDown(source.dispose);
    for (final card in source.cards) {
      card.rect = source.cards.first.rect;
    }
    source.camera = const Offset(700, 550) - source.cards.first.rect.center * source.zoom;
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final last = d.cards.last;
    final card = find.byKey(ValueKey('study-card/${last.id}'));
    final reader = find.byKey(PageStorageKey('study-reader/${last.id}'));
    final element = t.element(reader);
    final face = find.descendant(of: card, matching: find.byType(CanvasCardSnapshot));
    final pool = t.widget<CanvasCardSnapshot>(face).pool;
    final neighbor = d.cards[d.cards.length - 2];
    expect(pool.image(neighbor), isNotNull);
    final image = pool.image(last);
    expect(image, isNotNull);
    d.inkChanges.invalidatePaper(neighbor.id);
    await t.pump();
    expect(pool.image(last), same(image));
    expect(pool.cached(neighbor), isFalse);
    final at = t.getCenter(card);
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(at);
    await pad.panZoomUpdate(at, scale: 1 / source.zoom);
    await t.pump();
    await pad.panZoomEnd();
    await t.pumpAndSettle();
    expect(d.zoom, closeTo(1, .001));
    expect(pool.frozen(last), isFalse);
    expect(t.element(reader), same(element));
    await t.dragFrom(t.getCenter(card), const Offset(0, -92));
    await t.pumpAndSettle();
    expect(d.paperScroll[last.id], greaterThan(0));
    await fixture.close(t);
  });

  testWidgets('screen readers can focus a distant card and access its live text', (t) async {
    final source = _notes(6)
      ..zoom = .11
      ..camera = const Offset(510, 425);
    addTearDown(source.dispose);
    for (final card in source.cards) {
      card.rect = const Rect.fromLTWH(0, 0, 1000, 850);
    }
    source.cards.last
      ..title = 'Process scheduling'
      ..text = 'Waiting for input is a blocked state.';
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final doc = key.currentState!.document!;
    final card = doc.cards.last;
    final tile = find.semantics.byLabel(card.title);
    final prose = find.semantics.byLabel(RegExp('Waiting for input'));
    expect(tile, findsOne);
    expect(prose, findsNothing);
    t.semantics.tap(tile);
    await t.pumpAndSettle();
    expect(doc.zoom, greaterThan(source.zoom));
    expect(prose, findsAtLeast(1));
    await fixture.close(t);
  });

  testWidgets('resident Markdown neither rebuilds nor repaints at 100% to 11% and back', (t) async {
    final doc = _notes(20);
    addTearDown(doc.dispose);
    await fixture.open(t, fixture.FixtureApi(doc.json()));
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();
    const readerKey = PageStorageKey('study-reader/md0');
    final reader = find.byKey(readerKey);
    final element = t.element(reader);
    final face = find.byKey(const ValueKey('study-face/md0'));
    final boundary = t.renderObject<RenderRepaintBoundary>(
      find.ancestor(of: face, matching: find.byType(RepaintBoundary)).first,
    );
    final paintHook = debugOnProfilePaint;
    var paints = 0;
    debugOnProfilePaint = (child) {
      if (child == boundary.child) paints++;
      paintHook?.call(child);
    };
    var builds = 0;
    final previous = debugOnRebuildDirtyWidget;
    try {
      // Verify the hook using a real child paint. Re-composition alone also
      // increments Flutter's asymmetric counter without repainting the card.
      boundary.markNeedsPaint();
      await t.pump();
      expect(paints, isPositive);
      paints = 0;
      debugOnRebuildDirtyWidget = (candidate, built) {
        if (candidate.widget.key == readerKey) builds++;
        previous?.call(candidate, built);
      };
      final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      const at = Offset(400, 400);
      await pad.panZoomStart(at);
      for (final scale in [.8, .37, .28, .11, .32, .11, .36, .66, 1.0]) {
        await pad.panZoomUpdate(at, scale: scale, pan: Offset(230 * scale, 18));
        await t.pump(const Duration(milliseconds: 8));
        expect(t.element(reader), same(element));
      }
      await t.pump(const Duration(milliseconds: 410));
      await pad.panZoomEnd();
      await t.pumpAndSettle();
      const center = Offset(580, 420);
      final left = await t.startGesture(center - const Offset(180, 0));
      final right = await t.startGesture(center + const Offset(180, 0));
      for (final scale in [.36, .29, .11, .29, .31, 1.0]) {
        final delta = Offset(180 * scale, 0);
        await left.moveTo(center - delta);
        await right.moveTo(center + delta);
        await t.pump(const Duration(milliseconds: 8));
        expect(t.element(reader), same(element));
      }
      await left.up();
      await right.up();
      await t.pumpAndSettle();
    } finally {
      debugOnProfilePaint = paintHook;
      debugOnRebuildDirtyWidget = previous;
    }
    expect(t.element(reader), same(element));
    expect(builds, 0);
    expect(paints, 0);
    await fixture.close(t);
  });

  testWidgets('pan, pen and guide movement preserve mounted Markdown readers', (
    t,
  ) async {
    var readers = 0, worlds = 0, siblings = 0, recordings = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, built) {
      final w = element.widget;
      if (w is SingleChildScrollView &&
          w.key is PageStorageKey<String> &&
          (w.key! as PageStorageKey<String>).value.startsWith(
            'study-reader/md',
          )) {
        readers++;
      }
      if (w.key == const ValueKey('study-world')) worlds++;
      if (w is KeyedSubtree && w.key == const ValueKey('study-card/md1')) {
        siblings++;
      }
      previous?.call(element, built);
    };
    CanvasInkPictures.debugOnRecord = (_, _) => recordings++;
    addTearDown(() {
      debugOnRebuildDirtyWidget = previous;
      CanvasInkPictures.debugOnRecord = null;
    });
    final source = _notes(2);
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final reader = find.byKey(const PageStorageKey('study-reader/md1'));
    expect(reader, findsOneWidget);
    expect(d.cards.every((c) => c.markdownReader), isTrue);
    expect(readers, greaterThanOrEqualTo(2));
    expect(siblings, isPositive);
    expect(worlds, isPositive);
    void reset() => readers = worlds = siblings = recordings = 0;
    void unchanged() => expect((worlds, siblings, readers), (0, 0, 0));
    Future<void> tool(String name) async {
      await t.tap(find.byKey(ValueKey('study-tool-$name')));
      await t.pumpAndSettle();
      reset();
    }

    await tool('pan');
    const center = Offset(790, 700);
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(center);
    for (var i = 1; i <= 12; i++) {
      await pad.panZoomUpdate(center, pan: Offset(2.0 * i, 0));
      await t.pump();
    }
    await pad.panZoomEnd();
    await t.pumpAndSettle();
    expect(d.camera.dx, 24);
    unchanged();

    await tool('pen');
    // The inline reader is a scroll view, distinct from the full-screen
    // MarkdownReader. Observe actual paragraph layouts, with a positive
    // control so an absent reader or a changed debug hook fails the test.
    final paragraphs = t
        .renderObjectList<RenderParagraph>(
          find.descendant(of: reader, matching: find.byType(RichText)),
        )
        .toList();
    expect(paragraphs, isNotEmpty);
    final ids = paragraphs.map((p) => describeIdentity(p)).toSet();
    final printBefore = debugPrint;
    var layouts = 0;
    try {
      debugPrint = (message, {wrapWidth}) {
        if (message != null && message.startsWith('Laying out')) {
          if (ids.any(message.contains)) layouts++;
        } else {
          printBefore(message, wrapWidth: wrapWidth);
        }
      };
      debugPrintLayouts = true;
      paragraphs.first.markNeedsLayout();
      await t.pump();
      expect(layouts, isPositive);
      layouts = 0;
      final pen = await t.startGesture(center, kind: PointerDeviceKind.stylus);
      await pen.moveBy(const Offset(30, 16));
      await t.pump();
      await pen.up();
      await t.pump();
      expect(layouts, 0);
    } finally {
      debugPrintLayouts = false;
      debugPrint = printBefore;
    }
    expect(d.strokes, hasLength(1));
    expect(recordings, isPositive);
    unchanged();

    await tool('select');
    final a = find.byKey(const ValueKey('study-card/md0'));
    final drag = await t.startGesture(
      t.getTopLeft(a) + const Offset(96, 15),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(12, 0));
    await t.pump();
    reset();
    for (var i = 1; i <= 12; i++) {
      await drag.moveBy(Offset(2, i.isOdd ? 3 : -3));
      await t.pump(const Duration(milliseconds: 16));
    }
    unchanged();
    expect(recordings, 0);
    await drag.up();
    await t.pumpAndSettle();
    expect(d.cards.first.rect.left, greaterThan(180));
    await fixture.close(t);
  });
}
