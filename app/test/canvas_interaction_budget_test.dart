import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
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
  testWidgets('rapid zoom preserves focus and restores edge readers in batches', (t) async {
    final v = StudyViewportCulling();
    final doc = _notes(128);
    addTearDown(v.dispose);
    addTearDown(doc.dispose);
    const view = Rect.fromLTWH(0, 0, 1400, 45000);
    final cards = v.layout(view, doc..zoom = .8);
    expect(cards.every(v.showCard), isTrue);
    v.cameraMoved(view, .6, pinching: true);
    v.layout(view, doc..zoom = .6);
    expect(v.showCard(cards.first), isFalse);
    expect(v.showCard(cards[64]), isTrue);
    final before = cards.where(v.showCard).length;
    v.endPinch();
    await t.pump(const Duration(milliseconds: 16));
    expect(cards.where(v.showCard).length, before + 4);
    await t.pump(const Duration(milliseconds: 800));
    expect(cards.every(v.showCard), isTrue);
    v.reset();
  });

  testWidgets('dense overview defers a short reversal only inside coverage', (
    t,
  ) async {
    final v = StudyViewportCulling();
    final d = _notes(32);
    addTearDown(v.dispose);
    addTearDown(d.dispose);
    const view = Rect.fromLTWH(0, 0, 3600, 2200);
    void layout(double scale) {
      v.layout(view, d..zoom = scale);
      v.stageFor(view, scale, dense: true, pinching: true);
    }

    layout(.29);
    expect(v.overview, isTrue);
    for (var i = 0; i < 12; i++) {
      v.cameraMoved(view, i.isEven ? .37 : .29, pinching: true);
      await t.pump(const Duration(milliseconds: 8));
    }
    expect(v.revision.value, 0);
    v.cameraMoved(view, .36, pinching: true);
    await t.pump(const Duration(milliseconds: 48));
    expect(v.revision.value, 1);
    layout(.36);
    expect(v.overview, isFalse);
    layout(.29);
    v.cameraMoved(view, .38, pinching: true);
    v.endPinch();
    expect(v.revision.value, 1);
    await t.pump(const Duration(milliseconds: 64));
    expect(v.revision.value, 2);
    layout(.38);
    expect(v.overview, isFalse);
    layout(.29);
    v.cameraMoved(view.shift(const Offset(-4000, 0)), .4, pinching: true);
    expect(v.revision.value, 3);
    v.reset();
    await t.pump(const Duration(seconds: 1));
    expect(v.revision.value, 3);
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
