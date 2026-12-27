import 'package:coursive/l10n/l10n.dart';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';
import 'support/study_selection.dart' show SelectionApi, settleAsync;

void main() {
  test('lasso selects sparse crossing segments and whole gesture, excludes hidden layers', () {
    final d = sheet();
    d.layers.add(StudyLayer('hidden', 'hidden', visible: false));
    d.strokes = [
      StudyStroke(
        id: 'a',
        layer: 'main',
        gesture: 'g',
        color: 1,
        width: 2,
        points: [
          const InkPoint(Offset(0, 50), .3),
          const InkPoint(Offset(100, 50), .8),
        ],
      ),
      stroke('b', gesture: 'g'),
      stroke('hidden', layer: 'hidden'),
    ];
    expect(
      d.strokesInPolygon([
        const Offset(40, 40),
        const Offset(60, 40),
        const Offset(60, 60),
        const Offset(40, 60),
      ]),
      {'a', 'b'},
    );
  });
  test('selected ink transform preserves IDs, pressure and sources through save and undo', () {
    final d = sheet();
    d.strokes = [stroke('a'), stroke('locked', layer: 'locked')];
    d.layers.add(StudyLayer('locked', 'locked', locked: true));
    final old = jsonEncode(d.json());
    d.checkpoint();
    const from = Rect.fromLTWH(300, 345, 200, 10),
        to = Rect.fromLTWH(350, 395, 400, 20);
    d.transformInk({'a', 'locked'}, from, to, color: 0xffe65365);
    final restored = StudyDocument.fromJson(d.json());
    expect(restored.strokes.first.id, 'a');
    expect(restored.strokes.first.points.first.pressure, .6);
    expect(restored.strokes.first.points.first.p, const Offset(350, 405));
    expect(restored.strokes.last.points.first.p, const Offset(300, 350));
    d.undo();
    expect(jsonEncode(d.json()), old);
  });
  testWidgets('arrow never writes and reselecting the highlighter restores its settings', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
    await t.tap(find.byKey(const ValueKey('study-pen-4')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final pen = await t.startGesture(
      origin + const Offset(330, 380),
      kind: ui.PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(90, 30));
    await pen.up();
    await t.pumpAndSettle();
    expect(key.currentState!.document!.strokes, isEmpty);
    await t.tap(find.byKey(const ValueKey('study-pen-4')));
    await t.pumpAndSettle();
    await t.dragFrom(origin + const Offset(330, 380), const Offset(90, 30), kind: ui.PointerDeviceKind.stylus);
    await t.pumpAndSettle();
    final stroke = key.currentState!.document!.strokes.single;
    expect(stroke.brush?.family, 'highlighter');
    expect(stroke.tool, 'highlighter');
    await fixture.close(t);
  });
  testWidgets(
    'arrow pans blank canvas; dock collapse and expand never create a selection or stroke',
    (t) async {
      final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
      final d = key.currentState!.document!;
      await t.dragFrom(
        const Offset(350, 450),
        const Offset(130, 65),
        kind: ui.PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      expect(d.camera, const Offset(130, 65));
      expect(find.text('创建副本'), findsNothing);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('收起笔盒'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('展开笔盒'));
      await t.pumpAndSettle();
      expect(d.strokes, isEmpty);
      expect(find.text('创建副本'), findsNothing);
      expect(t.takeException(), isNull);
      await fixture.close(t);
    },
  );
  testWidgets(
    'eraser displays an actual radius ring and erases at that location',
    (t) async {
      final d = sheet()..strokes.add(stroke('a'));
      final key = await fixture.open(t, fixture.FixtureApi(d.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-eraser')));
      await t.pumpAndSettle();
      // A single tap activates the eraser without opening a modal setting sheet.
      expect(find.byType(Dialog), findsNothing);
      final pos =
          t.getTopLeft(find.byKey(const ValueKey('study-input'))) +
          const Offset(400, 350);
      final g = await t.startGesture(pos, kind: ui.PointerDeviceKind.stylus);
      await t.pump();
      final painter = t
          .widget<CustomPaint>(find.byKey(const ValueKey('study-feedback')))
          .painter!;
      final recorder = ui.PictureRecorder();
      painter.paint(Canvas(recorder), const Size(1240, 992));
      final picture = recorder.endRecording();
      final image = (await t.runAsync(() => picture.toImage(1240, 992)))!;
      final data = (await t.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      var outline = 0;
      for (var y = 330; y <= 370; y++) {
        for (var x = 380; x <= 420; x++) {
          final i = (y * 1240 + x) * 4;
          if (data.getUint8(i + 3) > 128 && data.getUint8(i) < 140) outline++;
        }
      }
      image.dispose();
      picture.dispose();
      expect(outline, greaterThan(40));
      expect(
        key.currentState!.document!.strokes
            .expand((s) => s.points)
            .any((p) => (p.p.dx - 400).abs() < 18),
        false,
      );
      await g.up();
      await t.pumpAndSettle();
      await fixture.close(t);
    },
  );
  testWidgets(
    'pressure hold temporarily erases, lifts back to pen, and cancel discards a draft',
    (t) async {
      final original = sheet()..strokes.add(stroke('a'));
      final key = await fixture.open(t, fixture.FixtureApi(original.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input'))),
          p = origin + const Offset(400, 350);
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 21,
          kind: ui.PointerDeviceKind.stylus,
          position: p,
          pressure: .94,
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      await t.pump(const Duration(milliseconds: 400));
      final d = key.currentState!.document!;
      expect(
        d.strokes.expand((s) => s.points).any((p) => (p.p.dx - 400).abs() < 18),
        false,
      );
      await t.sendEventToBinding(
        PointerUpEvent(
          pointer: 21,
          kind: ui.PointerDeviceKind.stylus,
          position: p,
        ),
      );
      await t.pumpAndSettle();
      d.undo();
      await t.pumpAndSettle();
      expect(
        jsonEncode(d.strokes.map((s) => s.json()).toList()),
        jsonEncode(original.strokes.map((s) => s.json()).toList()),
      );
      await t.dragFrom(
        origin + const Offset(600, 450),
        const Offset(50, 20),
        kind: ui.PointerDeviceKind.stylus,
      );
      await t.pumpAndSettle();
      expect(d.strokes.any((s) => s.points.first.p.dx >= 600), true);
      final before = jsonEncode(d.strokes.map((s) => s.json()).toList());
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 22,
          kind: ui.PointerDeviceKind.stylus,
          position: p,
          pressure: .3,
        ),
      );
      await t.sendEventToBinding(
        PointerCancelEvent(
          pointer: 22,
          kind: ui.PointerDeviceKind.stylus,
          position: p,
        ),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(jsonEncode(d.strokes.map((s) => s.json()).toList()), before);
      await fixture.close(t);
    },
  );
  testWidgets(
    'lasso actions move, recolor, duplicate and persist ink; undo is one action',
    (t) async {
      final d = sheet()..strokes.add(stroke('a'));
      final api = fixture.FixtureApi(d.json());
      final capture = GlobalKey();
      final key = await fixture.open(t, api, capture: capture);
      await selectInk(t);
      await saveReviewImage(t, capture, 'lasso');
      expect(find.byKey(const ValueKey('study-selection-bar')), findsOneWidget);
      final current = key.currentState!.document!;
      final before = current.strokes.single.points.first.p;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.dragFrom(
        origin + const Offset(400, 350),
        const Offset(50, 50),
        kind: ui.PointerDeviceKind.stylus,
      );
      await t.pumpAndSettle();
      expect(
        current.strokes.single.points.first.p,
        before + const Offset(50, 50),
      );
      await t.tap(find.byTooltip('选区改色'));
      await t.pumpAndSettle();
      expect(find.text('#000000'), findsNothing);
      expect(find.byTooltip(l10n.canvasColorHint('000000')), findsOneWidget);
      await t.tap(find.byTooltip(l10n.canvasColorHint('E65365')));
      await t.pumpAndSettle();
      expect(current.strokes.single.color, 0xffe65365);
      await t.tap(find.byKey(const ValueKey('study-selection-actions')));
      await t.pumpAndSettle();
      await t.tap(find.text('创建副本'));
      await t.pumpAndSettle();
      expect(current.strokes.length, 2);
      current.undo();
      await t.pumpAndSettle();
      expect(current.strokes.length, 1);
      await key.currentState!.flush();
      expect(StudyDocument.fromJson(api.doc).strokes.single.color, 0xffe65365);
      expect(t.takeException(), isNull);
      await fixture.close(t);
    },
  );
  testWidgets(
    'pinch retains document widgets and position, then edits at transformed coordinates',
    (t) async {
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'text',
            type: 'text',
            layer: 'main',
            title: '保留的卡片',
            text: '缩放过程中不重新排版',
            rect: const Rect.fromLTWH(200, 100, 400, 260),
          ),
        );
      final key = await fixture.open(t, fixture.FixtureApi(d.json()));
      final cardFinder = find.byKey(const ValueKey('study-card/text'));
      final idleCard = t.widget(cardFinder);
      final g1 = await t.startGesture(
        const Offset(350, 600),
        pointer: 31,
        kind: ui.PointerDeviceKind.touch,
      );
      final g2 = await t.startGesture(
        const Offset(550, 600),
        pointer: 32,
        kind: ui.PointerDeviceKind.touch,
      );
      await t.pump(); // Reader scrolling freezes once when the second finger joins.
      final element = t.element(cardFinder), widget = t.widget(cardFinder);
      expect(widget, same(idleCard), reason: 'the first pinch frame reuses the idle card');
      var notifications = 0;
      key.currentState!.cameraUpdates.addListener(() => notifications++);
      for (var i = 1; i <= 10; i++) {
        for (var j = 1; j <= 5; j++) {
          await g2.moveTo(Offset(550 + (i - 1) * 10 + j * 2, 600));
        }
        await t.pump(const Duration(milliseconds: 16));
        expect(notifications, i, reason: 'publish the latest pinch transform once per frame');
      }
      expect(identical(t.element(cardFinder), element), true);
      expect(
        identical(t.widget(cardFinder), widget),
        true,
        reason: 'camera movement must retain world layout',
      );
      expect(key.currentState!.document!.zoom, closeTo(1.5, .01));
      await g2.up();
      await g1.up();
      await t.pumpAndSettle();
      final rect = t.getRect(find.text('保留的卡片'));
      expect(rect.width, greaterThan(0));
      expect(t.takeException(), isNull);
      await fixture.close(t);
    },
  );
  testWidgets('tablet portrait tool settings stay within screen', (t) async {
    final capture = GlobalKey();
    await fixture.open(t, fixture.FixtureApi(sheet().json()), capture: capture);
    t.view.physicalSize = const Size(800, 1100);
    await t.pumpAndSettle();
    // The panel can be hidden to provide the same writing viewport as a tablet.
    await t.tap(find.byTooltip('画笔与橡皮设置'));
    await t.pumpAndSettle();
    expect(t.getRect(find.byType(Dialog)).right, lessThanOrEqualTo(800));
    await saveReviewImage(t, capture, 'pen-settings');
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });
  testWidgets(
    'moving pressure and devices without pressure ranges do not trigger erasing',
    (t) async {
      final d = sheet()..strokes.add(stroke('a'));
      final key = await fixture.open(t, fixture.FixtureApi(d.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 71,
          kind: ui.PointerDeviceKind.stylus,
          position: origin + const Offset(300, 500),
          pressure: .95,
          pressureMin: 0,
          pressureMax: 1,
        ),
      );
      for (var i = 1; i <= 10; i++) {
        await t.sendEventToBinding(
          PointerMoveEvent(
            pointer: 71,
            kind: ui.PointerDeviceKind.stylus,
            position: origin + Offset(300 + i * 12, 500),
            pressure: .95,
            pressureMin: 0,
            pressureMax: 1,
          ),
        );
        await t.pump(const Duration(milliseconds: 80));
      }
      await t.sendEventToBinding(
        PointerUpEvent(
          pointer: 71,
          kind: ui.PointerDeviceKind.stylus,
          position: origin + const Offset(420, 500),
        ),
      );
      await t.pumpAndSettle();
      expect(
        key.currentState!.document!.strokes.any(
          (s) => s.points.any((p) => p.p.dy == 500),
        ),
        true,
      );
      await t.sendEventToBinding(
        PointerDownEvent(
          pointer: 72,
          kind: ui.PointerDeviceKind.stylus,
          position: origin + const Offset(400, 350),
          pressure: 1,
          pressureMin: 1,
          pressureMax: 1,
        ),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(key.currentState!.document!.strokes.any((s) => s.id == 'a'), true);
      await t.sendEventToBinding(
        PointerCancelEvent(
          pointer: 72,
          kind: ui.PointerDeviceKind.stylus,
          position: origin + const Offset(400, 350),
        ),
      );
      await fixture.close(t);
    },
  );
  testWidgets(
    'a loop within a PDF keeps the PDF as source without moving the page',
    (t) async {
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'pdf-page',
            type: 'text',
            layer: 'main',
            title: '页面',
            text: '用于检验页面选区的原文',
            rect: const Rect.fromLTWH(150, 150, 600, 550),
          ),
        );
      d.strokes.add(
        StudyStroke(
          id: 's',
          layer: 'main',
          color: 0xff26354a,
          width: 3,
          anchor: 'pdf-page',
          points: [
            const InkPoint(Offset(300, 350), .5),
            const InkPoint(Offset(500, 350), .5),
            const InkPoint(Offset(665, 350), .5),
          ],
        ),
      );
      final api = SelectionApi(d.json());
      final key = await fixture.open(t, api);
      await selectInk(t);
      final before = key.currentState!.document!.cards.single.rect;
      await t.tap(find.text('问 AI').last);
      await settleAsync(t);
      expect(api.request, isNull);
      expect(api.uploads,isEmpty);
      await t.tap(find.byKey(const ValueKey('drawer-image-consent-0')));
      await t.enterText(find.byKey(const ValueKey('drawer-input')), '解释选区');
      await t.pump();
      await t.tap(find.byTooltip('发送问题'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      expect(api.request?['question'], '解释选区');
      expect(
        key.currentState!.document!.cards.where((card) => card.canvasAside),
        isEmpty,
      );
      final chip = (api.request!['drawer']['chips'] as List).singleWhere(
        (c) => c['kind'] == 'region',
      );
      final anchor = StudyAnchor.fromJson(chip['anchor']);
      expect(anchor.strokeIds, ['s']);
      expect(anchor.inkRegion!.right, lessThan(.8));
      final doc = key.currentState!.document!;
      final target = doc.linkedInkBounds(anchor.strokeIds, region: anchor.inkRegion)!;
      expect(target.right, closeTo(530, 2));
      expect(doc.linkedInkBounds(anchor.strokeIds)!.right, greaterThan(660));
      expect(api.uploads, hasLength(1));

      expect(api.request!['attachments'], hasLength(1));
      expect(api.selection?['objects'], ['pdf-page']);
      expect(api.selection?['selection']['object_id'], isEmpty);
      expect(api.selection?['selection']['stroke_ids'], ['s']);
      expect(
        key.currentState!.document!.cards
            .firstWhere((c) => c.id == 'pdf-page')
            .rect,
        before,
      );
      await fixture.close(t);
    },
  );
}
