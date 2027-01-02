import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/core/ink_erase.dart';
import 'package:coursive/features/player/dock_document.dart' show DockPageErase;
import 'package:coursive/features/player/pdf_dock.dart';

import 'package:coursive/features/study_canvas/model/study_document.dart' show StudyDocument, StudyCard;

import 'support/pdf_dock.dart';

void main() {
  testWidgets('a retained PDF erases within the same screen radius after each scale change', (t) async {
    final pdf = TestPDF();
    addTearDown(pdf.close);
    final zoom = ValueNotifier(1.0);
    addTearDown(zoom.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ValueListenableBuilder<double>(
              valueListenable: zoom,
              builder: (_, value, child) => Transform.scale(scale: value, child: child),
              child: SizedBox(
                width: 300,
                height: 250,
                child: PDFDock(pdf: pdf, singlePage: 1, erasing: true, eraseRadius: 12),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final page = find.byKey(const ValueKey('pdf-committed-ink'));
    for (final scale in [.5, 2.0, 1.0]) {
      zoom.value = scale;
      await t.pump();
      final box = t.renderObject<RenderBox>(page);
      final center = box.localToGlobal(box.size.center(Offset.zero));
      pdf.strokes.add(StudyStroke.pdf(1, [const Offset(.45, .5), const Offset(.55, .5)]));
      for (final distance in [17.0, 9.0]) {
        await t.tapAt(center + Offset(0, distance), kind: ui.PointerDeviceKind.stylus);
        await t.pump();
        expect(pdf.strokes.length, distance > 12 ? 1 : 0, reason: 'scale $scale at $distance px');
      }
      // A 20-unit dab extends the physical tool radius by 10 scaled units.
      pdf.strokes.add(StudyStroke.pdf(1, [const Offset(.5, .5)], width: 20 / box.size.width));
      final reach = 12 + 10 * scale;
      for (final edge in [1.5, -1.5]) {
        await t.tapAt(center + Offset(0, reach + edge), kind: ui.PointerDeviceKind.stylus);
        await t.pump();
        expect(pdf.strokes.length, edge > 0 ? 1 : 0, reason: 'scale $scale at thick edge $edge');
      }
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('held PDF shape adjusts after zoom and cancels an unfinished handle drag', (t) async {
    final pdf = TestPDF();
    addTearDown(pdf.close);
    final zoom = ValueNotifier(1.0);
    addTearDown(zoom.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ValueListenableBuilder<double>(
              valueListenable: zoom,
              builder: (_, value, child) => Transform.scale(scale: value, child: child),
              child: SizedBox(width: 300, height: 250, child: PDFDock(pdf: pdf, singlePage: 1, shapeAssist: true)),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final page = find.byKey(const ValueKey('pdf-committed-ink'));
    final center = t.getCenter(page);
    final pen = await t.startGesture(center, kind: ui.PointerDeviceKind.stylus);
    await pen.moveBy(const Offset(20, 1));
    await pen.moveBy(const Offset(40, -1));
    await pen.moveBy(const Offset(12, 0));
    await t.pump(const Duration(milliseconds: 420));
    await pen.up();
    await t.pump();
    final fitted = pdf.strokes.single;
    expect(fitted.points.length, 2);
    zoom.value = 1.6;
    await t.pump();
    final box = t.renderObject<RenderBox>(page);
    Offset screen(Offset p) => box.localToGlobal(Offset(p.dx * box.size.width, p.dy * box.size.height));
    final end = screen(fitted.points.last.p);
    const delta = Offset(28, 40);
    for (final cancel in [true, false]) {
      final adjust = await t.startGesture(end, kind: ui.PointerDeviceKind.stylus);
      await adjust.moveBy(delta);
      await t.pump();
      expect(pdf.strokes.single, fitted);
      if (cancel) {
        await adjust.cancel();
        expect(pdf.strokes.single, fitted);
      } else {
        await adjust.up();
        expect(pdf.strokes.single.id, fitted.id);
        expect((screen(pdf.strokes.single.points.last.p) - end - delta).distance, lessThan(.1));
      }
      await t.pump();
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a continuous pen crossing two pages commits once and cancel discards every preview', (t) async {
    final pdf = TestPDF();
    addTearDown(pdf.close);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 280, height: 580, child: PDFDock(pdf: pdf)),
        ),
      ),
    );
    await t.pumpAndSettle();
    final sheets = find.byKey(const ValueKey('pdf-committed-ink'));
    final first = t.getRect(sheets.at(0)), second = t.getRect(sheets.at(1));
    for (final cancel in [true, false]) {
      final g = await t.startGesture(first.bottomCenter - const Offset(0, 18), kind: ui.PointerDeviceKind.stylus);
      await g.moveTo(second.topCenter + const Offset(0, 20));
      await t.pump();
      expect(pdf.strokes, isEmpty);
      if (cancel) {
        await g.cancel();
        await t.pumpAndSettle();
        expect(pdf.strokes, isEmpty);
      } else {
        await g.up();
        await t.pump();
      }
    }
    expect(pdf.strokes.map((s) => s.page), [1, 2]);
    expect(pdf.strokes.map((s) => s.gesture).toSet(), hasLength(1));
    expect(pdf.strokes.first.points.last.p.dy, 1);
    expect(pdf.strokes.last.points.first.p.dy, 0);
    expect(pdf.strokes.last.points.last.p.dy, greaterThan(0));
    await t.pumpWidget(const SizedBox());
  });

  test(
    'canvas-bound page fragments undo together, respect layer visibility and retain working copy annotations',
    () async {
      final dir = await Directory.systemTemp.createTemp('pdf-owner-test-');
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/source.pdf')..writeAsStringSync('fixture');
      final helper = File('${dir.path}/helper')
        ..writeAsStringSync(r'''#!/bin/sh
if [ "$1" = info ]; then
  echo '{"revision":"","canExpand":true,"margin":0,"sizes":[[100,150],[200,100]]}'
else
  cat > "$3.request"
  echo '{"revision":"saved"}'
fi
''');
      expect((await Process.run('chmod', ['700', helper.path])).exitCode, 0);
      final pdf = await DockPDF.open(source.path, '${dir.path}/out', executable: helper.path);
      final doc = StudyDocument();
      addTearDown(doc.dispose);
      addTearDown(pdf.close);
      doc.cards.add(StudyCard(id: 'paper', type: 'pdfdoc', layer: 'main', rect: const Rect.fromLTWH(0, 0, 400, 450)));
      final prior = StudyStroke.pdf(1, [const Offset(.3, .4)], id: 'saved');
      pdf.strokes.add(prior);
      await pdf.save();
      doc.layers.single.locked = true;
      pdf.bindCanvas(doc, 'paper');
      expect(pdf.dirty, isFalse);
      expect(pdf.visiblePage(1), [prior]);
      expect(pdf.canEraseStroke(prior), isFalse);
      doc.layers.single.locked = false;
      pdf.bindCanvas(doc, 'paper');
      expect(doc.strokes.single.id, 'saved');
      expect(pdf.dirty, isFalse);
      final fragments = [
        for (final page in [1, 2]) StudyStroke.pdf(page, [const Offset(.3, .7)], gesture: 'joined', pressures: [.42]),
      ];
      pdf.record(fragments);
      expect(doc.strokes, hasLength(3));
      expect(pdf.visiblePage(2).single.points.single.pressure, .42);
      doc.layers.single.visible = false;
      expect(pdf.visiblePage(1), isEmpty);
      doc.layers.single.visible = true;
      doc.layers.single.locked = true;
      expect(pdf.canEraseStroke(doc.strokes.last), isFalse);
      doc.layers.single.locked = false;
      await doc.undo();
      expect(doc.strokes.single.id, 'saved');
      doc.redo();
      expect(pdf.visiblePage(2).single.gesture, 'joined');
      await pdf.save();
      final raw = StudyStroke.pdf(2, [const Offset(.3, .4), const Offset(.5, .45), const Offset(.6, .4)]);
      final fitted = raw.withPoints([raw.points.first, raw.points.last]);
      final tail = pdf.record([fitted], freehand: raw)!;
      expect(tail.valid, isTrue);
      expect(doc.strokes.last.points.length, 2);
      await doc.undo();
      expect(doc.strokes.last.points, raw.points);
      expect(tail.valid, isFalse);
      expect(tail.replace([fitted]), isFalse);
      await doc.undo();
      expect(doc.strokes, hasLength(3));

      // A second move hits the first cut's provisional fragment. Check its
      // original ID for permission and keep both cuts in one undo checkpoint.
      pdf.record([
        StudyStroke.pdf(2, const [Offset(.1, .9), Offset(.9, .9)]),
      ]);
      final before = doc.strokes.map((s) => s.json()).toList();
      final erase = DockPageErase(pdf.visiblePage(2), pdf.canEraseStroke);
      bool cut(double x) => erase.apply(InkEraser([Offset(x, .9)], const Size(200, 100), 5, 'partial'));
      expect(cut(.3), isTrue);
      doc.layers.single.locked = true;
      expect(cut(.7), isFalse);
      doc.layers.single.locked = false;
      expect(cut(.7), isTrue);
      expect(erase.replacements.values.single, hasLength(3));
      expect(doc.strokes.map((s) => s.json()), before);
      pdf.replace(erase);
      final after = doc.strokes.map((s) => s.json()).toList();
      expect(after, hasLength(before.length + 2));
      await doc.undo();
      expect(doc.strokes.map((s) => s.json()), before);
      doc.redo();
      expect(doc.strokes.map((s) => s.json()), after);
      final whole = DockPageErase(pdf.visiblePage(2), pdf.canEraseStroke);
      expect(whole.apply(InkEraser(const [Offset(.15, .9)], const Size(200, 100), 5, 'stroke')), isTrue);
      expect(whole.visible.single.gesture, 'joined');
      expect(whole.replacements, hasLength(3));
      pdf.replace(whole);
      expect(pdf.visiblePage(2).single.gesture, 'joined');
      await doc.undo();
      expect(doc.strokes.map((s) => s.json()), after);
      doc.redo();
      expect(pdf.visiblePage(2).single.gesture, 'joined');
      doc.cards.clear();
      doc.strokes.clear();
      expect(pdf.dirty, isFalse, reason: 'Removing a card must never empty its annotated PDF');
    },
    skip: Platform.isWindows,
  );

  for (final direction in TextDirection.values) {
    testWidgets('pen hits the restored page before layout in $direction', (t) async {
      final pdf = TestPDF();
      addTearDown(pdf.close);
      late ScrollPosition position;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Directionality(
              textDirection: direction,
              child: Transform.rotate(
                angle: .12,
                child: PDFDock(pdf: pdf, horizontal: true, embedded: true, onPenDown: () => position.jumpTo(0)),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final pages = find.byType(PageView);
      position = t.state<ScrollableState>(find.descendant(of: pages, matching: find.byType(Scrollable))).position;
      final at = t.getCenter(pages);
      final hand = await t.startGesture(at, pointer: 40);
      final delta = Offset(direction == TextDirection.ltr ? -64 : 64, 0);
      await hand.moveBy(delta);
      await hand.moveBy(delta);
      await t.pump(const Duration(milliseconds: 35));
      expect(position.pixels, greaterThan(40));
      final nib = await t.startGesture(at, pointer: 41, kind: ui.PointerDeviceKind.stylus);
      await nib.up();
      await hand.up();
      await t.pumpAndSettle();
      expect(position.pixels, 0);
      final mark = pdf.strokes.single;
      expect(mark.page, 1);
      expect((mark.points.first.p - const Offset(.5, .5)).distance, lessThan(1e-6));
      await t.pumpWidget(const SizedBox());
    });
  }

  test('PDF saves append only new ink and replace after erase or reorder', () async {
    final dir = await Directory.systemTemp.createTemp('pdf-edit-test-');
    addTearDown(() => dir.delete(recursive: true));
    final src = File('${dir.path}/source.pdf')..writeAsStringSync('fixture');
    final helper = File('${dir.path}/helper')
      ..writeAsStringSync(r'''#!/bin/sh
if [ "$1" = info ]; then
  echo '{"revision":"","canExpand":true,"margin":0,"sizes":[[100,150]]}'
else
  cat > "$3.request"
  echo '{"revision":"saved"}'
fi
''');
    expect((await Process.run('chmod', ['700', helper.path])).exitCode, 0);
    final pdf = await DockPDF.open(src.path, '${dir.path}/out', executable: helper.path);
    addTearDown(pdf.close);
    Map payload() => jsonDecode(File('${pdf.output}.request').readAsStringSync()) as Map;
    final a = StudyStroke.pdf(1, [const Offset(.1, .2)]);
    final b = StudyStroke.pdf(1, [const Offset(.3, .4)]);
    pdf.strokes.addAll([a, b]);
    await pdf.save();
    expect(payload()['strokes'], [a.pdfAnnotation(), b.pdfAnnotation()]);
    final c = StudyStroke.pdf(1, [const Offset(.5, .6)]);
    pdf.strokes.add(c);
    await pdf.save();
    expect(payload()['replaceInk'], false);
    expect(payload()['strokes'], [c.pdfAnnotation()]);
    pdf.strokes.replaceRange(0, 2, [b, a]);
    await pdf.save();
    expect(payload()['replaceInk'], true);
    expect(payload()['strokes'], [b.pdfAnnotation(), a.pdfAnnotation(), c.pdfAnnotation()]);
    pdf.strokes.clear();
    await pdf.save();
    expect(payload()['replaceInk'], true);
    expect(payload()['strokes'], isEmpty);
  }, skip: Platform.isWindows);

  testWidgets('a burst of PDF strokes is visible immediately and saves together', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PDFDock(pdf: pdf, singlePage: 1)),
      ),
    );
    await t.pumpAndSettle();
    final pen = t.getCenter(find.byKey(const ValueKey('pdf-committed-ink')));
    for (var i = 0; i < 3; i++) {
      await t.dragFrom(pen, const Offset(40, 10), kind: ui.PointerDeviceKind.stylus);
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(pdf.strokes.length, 3);
    expect(pdf.savedCount, 0);
    await t.pump(const Duration(milliseconds: 400));
    expect(pdf.savedCount, 3);
    expect(pdf.saves, 1);
    await t.pumpWidget(const SizedBox());
  });
  test('a timed out or closed reader terminates its native renderer', () async {
    final dir = await Directory.systemTemp.createTemp('pdf-worker-test-');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/source.pdf');
    await source.writeAsString('fixture');
    final helper = File('${dir.path}/helper');
    await helper.writeAsString(r'''#!/bin/sh
if [ "$1" = info ]; then
  echo '{"revision":"","canExpand":true,"margin":0,"sizes":[[100,150]]}'
else
  echo "$$" > "$(dirname "$0")/pid"
  exec sleep 30
fi
''');
    expect((await Process.run('chmod', ['700', helper.path])).exitCode, 0);
    final pdf = await DockPDF.open(
      source.path,
      '${dir.path}/out.pdf',
      executable: helper.path,
      helperTimeout: const Duration(seconds: 5),
    );
    final pid = File('${dir.path}/pid');
    Future<void> exited() async {
      final id = (await pid.readAsString()).trim();
      for (int i = 0; i < 30; i++) {
        if ((await Process.run('kill', ['-0', id])).exitCode != 0) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('renderer still running');
    }

    await expectLater(pdf.render(1), throwsA(isA<TimeoutException>()));
    await exited();
    await pid.delete();
    final render = expectLater(pdf.render(1), throwsStateError);
    for (int i = 0; i < 200 && !await pid.exists(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await pid.exists(), isTrue);
    await pdf.close();
    await render;
    await exited();
    expect(await pdf.cache.exists(), isFalse);
  }, skip: Platform.isWindows);
  testWidgets('jumping deep into a long PDF renders only nearby pages', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    pdf.sizes
      ..clear()
      ..addAll(List.generate(220, (i) => Size(960, i.isEven ? 540 : 720)));
    final key = GlobalKey<PDFDockState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: SizedBox(
              width: 360,
              height: 450,
              child: PDFDock(key: key, pdf: pdf),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(key.currentState!.jumpToPage(170), isTrue);
    await t.pumpAndSettle();
    expect(pdf.rendered, contains(170));
    expect(
      pdf.rendered.length,
      lessThanOrEqualTo(10),
      reason: 'A distant seek must not rasterize every intervening page',
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('PDF pen holds fit then adjust a shape, heavy touchdown temporarily erases', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: PDFDock(pdf: pdf, singlePage: 1, shapeAssist: true, pressureThreshold: .8)),
      ),
    );
    await t.pumpAndSettle();
    final start = t.getCenter(find.byKey(const ValueKey('pdf-committed-ink')));
    final g = await t.startGesture(start, kind: ui.PointerDeviceKind.stylus);
    await g.moveBy(const Offset(32, 1));
    await g.moveBy(const Offset(36, -1));
    await g.moveBy(const Offset(32, 1));
    await t.pump(const Duration(milliseconds: 710));
    await g.moveBy(const Offset(20, 0));
    await g.up();
    await t.pump();
    expect(pdf.strokes.single.points.length, 2);
    await t.sendEventToBinding(
      PointerDownEvent(
        pointer: 99,
        kind: ui.PointerDeviceKind.stylus,
        position: start + const Offset(50, 0),
        pressure: .95,
        pressureMin: 0,
        pressureMax: 1,
      ),
    );
    await t.pump(const Duration(milliseconds: 390));
    await t.sendEventToBinding(
      PointerUpEvent(pointer: 99, kind: ui.PointerDeviceKind.stylus, position: start + const Offset(50, 0)),
    );
    await t.pump(const Duration(milliseconds: 250));
    expect(pdf.strokes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('partial erase previews before release and cancellation restores ink', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    final stroke = StudyStroke.pdf(
      1,
      [const Offset(.1, .5), const Offset(.9, .5)],
      marker: true,
      square: true,
      argb: 0x59ffd34f,
      width: .04,
    );
    pdf.strokes.add(stroke);
    pdf.savedCount = 1;
    final key = GlobalKey<PDFDockState>();
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PDFDock(key: key, pdf: pdf, singlePage: 1, erasing: true, eraseMode: 'partial'),
        ),
      ),
    );
    await t.pumpAndSettle();
    final center = t.getCenter(find.byType(AspectRatio));
    final marks = find.byKey(const ValueKey('pdf-committed-ink'));
    Object? painted() => t.widget<CustomPaint>(marks).painter;
    final before = painted();
    final first = await t.startGesture(center, kind: ui.PointerDeviceKind.stylus);
    await t.pump();
    expect(painted(), isNot(same(before)));
    expect(pdf.strokes.single, same(stroke));
    await first.cancel();
    await t.pump();
    expect(pdf.strokes.single, same(stroke));
    final second = await t.startGesture(center, kind: ui.PointerDeviceKind.stylus);
    await t.pump();
    Offset? cursor() {
      final painter = t.widget<CustomPaint>(find.byKey(const ValueKey('pdf-live-ink'))).painter as dynamic;
      return painter.cursor as Offset?;
    }

    final at = cursor()!;
    await second.moveBy(const Offset(0, 24));
    await t.pump();
    expect(cursor()!.dy, greaterThan(at.dy));
    await second.up();
    await t.pump();
    expect(cursor(), isNull);
    expect(pdf.strokes, hasLength(2));
    expect(pdf.strokes.every((s) => s.marker && s.square && s.color == stroke.color), isTrue);
    expect(pdf.savedCount, 1);
    expect(await key.currentState!.flush(), isTrue);
    expect(pdf.savedCount, 2);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('horizontal page and eraser remove saved ink without adding a pen stroke', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    pdf.strokes.add(StudyStroke.pdf(2, [const Offset(.2, .5), const Offset(.8, .5)]));
    pdf.savedCount = 1;
    Future<void> show(bool erasing) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PDFDock(pdf: pdf, horizontal: true, erasing: erasing),
        ),
      ),
    );
    await show(false);
    expect(find.byIcon(Icons.border_right), findsNothing);
    await t.tap(find.byTooltip('下一页'));
    await t.pumpAndSettle();
    expect(find.text('2 / 4'), findsOneWidget);
    await show(true);
    final page = find.byType(PageView);
    final center = t.getCenter(page);
    await t.dragFrom(center - const Offset(0, 15), const Offset(0, 30), kind: ui.PointerDeviceKind.stylus);
    await t.pumpAndSettle();
    expect(pdf.strokes, isEmpty);
    await t.pump(const Duration(milliseconds: 250));
    expect(pdf.savedCount, 0);
    pdf.strokes.add(StudyStroke.pdf(2, [const Offset(.2, .5), const Offset(.8, .5)]));
    await show(false);
    await t.dragFrom(center - const Offset(0, 15), const Offset(0, 30), kind: ui.PointerDeviceKind.invertedStylus);
    await t.pumpAndSettle();
    expect(pdf.strokes, isEmpty);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('eraser end erases while the page is being read, a pen still selects its text', (t) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    pdf.strokes.add(StudyStroke.pdf(1, [const Offset(.2, .5), const Offset(.8, .5)]));
    var text = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PDFDock(
            pdf: pdf,
            horizontal: true,
            allowMouseInk: false,
            textLayer: (_) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => text++,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final center = t.getCenter(find.byType(PageView));
    await t.dragFrom(center - const Offset(0, 40), const Offset(0, 80), kind: ui.PointerDeviceKind.stylus);
    await t.pumpAndSettle();
    expect((pdf.strokes.length, text), (1, 1));
    await t.dragFrom(center - const Offset(0, 40), const Offset(0, 80), kind: ui.PointerDeviceKind.invertedStylus);
    await t.pumpAndSettle();
    expect((pdf.strokes.length, text), (0, 1));
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('finger scrolls the dock; pen writes to the later page and commits on close', (tester) async {
    final pdf = TestPDF();
    addTearDown(() => pdf.cache.delete(recursive: true));
    final key = GlobalKey<PDFDockState>();
    var closed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topRight,
            child: SizedBox(
              width: 360,
              height: 450,
              child: PDFDock(
                key: key,
                pdf: pdf,
                onClose: () {
                  closed = true;
                },
              ),
            ),
          ),
        ),
      ),
    );
    final list = find.byType(ListView);
    final scroll = tester
        .state<ScrollableState>(find.descendant(of: list, matching: find.byType(Scrollable)).first)
        .position;
    await tester.drag(list, const Offset(0, -300), kind: ui.PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 600));
    expect(scroll.pixels, greaterThan(100));
    expect(pdf.strokes, isEmpty);
    final position = scroll.pixels;
    final loc = tester.getCenter(list);
    await tester.dragFrom(loc, const Offset(40, 10), kind: ui.PointerDeviceKind.stylus);
    await tester.runAsync(() async {
      expect(await key.currentState!.flush(), true);
    });
    await tester.pump();
    expect(scroll.pixels, position);
    expect(pdf.strokes.single.page, greaterThan(1));
    expect(pdf.savedCount, 1);
    await tester.tap(find.byTooltip('关闭'));
    expect(closed, true);
    await tester.pumpWidget(const SizedBox());
  });
}
