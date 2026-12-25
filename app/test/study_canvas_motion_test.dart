import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/desk_capture.dart';
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets('empty notebook hint disappears after its first note', (t) async {
    final api = fixture.FixtureApi(StudyDocument().json());
    api.responses['${api.canvasPath('fixture')}/document'] = api.doc;
    await fixture.open(t, api, notebook: true);
    final hint = find.textContaining('添加第一张卡片');
    expect(hint, findsOneWidget);
    final mobile = defaultTargetPlatform == TargetPlatform.android;
    expect(t.widget<Text>(hint).data!, contains(mobile ? '资料夹' : '拖入'));
    await t.tap(find.byTooltip('插入文字笔记'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('study-inline-text')), '第一张卡片');
    await t.tap(find.byTooltip('保存'));
    await t.pumpAndSettle();
    expect(hint, findsNothing);
    await fixture.close(t);
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.macOS}));
  testWidgets('25 unselected cards at 12% show only paper and titles', (
    t,
  ) async {
    final doc = sheet()..zoom = .12;
    for (var i = 0; i < 25; i++) {
      doc.cards.add(
        StudyCard(
          id: 'tile-$i',
          type: 'text',
          layer: 'main',
          title: '笔记 ${i + 1}',
          rect: Rect.fromLTWH(
            3700.0 + (i % 5) * 1120,
            3200.0 + (i ~/ 5) * 630,
            600,
            400,
          ),
        ),
      );
    }
    await loadDeskCaptureFonts(t);
    final capture = GlobalKey();
    await fixture.open(t, fixture.FixtureApi(doc.json()), capture: capture);
    for (var i = 0; i < 25; i++) {
      expect(find.text('笔记 ${i + 1}'), findsOneWidget);
    }
    expect(find.byTooltip('居中聚焦卡片'), findsNothing);
    expect(find.byTooltip('展开阅读或播放'), findsNothing);
    await t.tap(find.byKey(const ValueKey('study-overview/tile-2')));
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    expect(find.byTooltip('居中聚焦卡片').hitTestable(), findsOneWidget);
    await captureDeskWidget(t, capture, 'COURSIVE_OVERVIEW_CAPTURE');
    await fixture.close(t);
  });

  for (final trigger in ['button', 'double tap', 'pen', 'eraser']) {
    testWidgets('overview focus via $trigger', (t) async {
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'focus',
            type: 'text',
            title: 'Title',
            layer: 'main',
            rect: const Rect.fromLTWH(300, 310, 600, 480),
          ),
        );
      final key = await fixture.open(t, fixture.FixtureApi(d.json()));
      final actual = key.currentState!.document!;
      final card = find.byKey(const ValueKey('study-card/focus'));
      final at = t.getCenter(card);
      final zoom = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await zoom.panZoomStart(at);
      await zoom.panZoomUpdate(at, scale: .22);
      await zoom.panZoomEnd();
      await t.pumpAndSettle();
      final overview = find.byKey(const ValueKey('study-overview/focus'));
      final before = (actual.zoom, actual.camera);
      if (trigger == 'button') {
        expect(find.byTooltip('居中聚焦卡片'), findsNothing);
        await t.tap(overview);
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('居中聚焦卡片'));
      } else {
        if (trigger != 'double tap') {
          await t.tap(find.byKey(ValueKey('study-tool-$trigger')));
          await t.pumpAndSettle();
        }
        final center = t.getCenter(overview);
        await t.tapAt(center);
        await t.pump(const Duration(milliseconds: 80));
        await t.tapAt(center);
      }
      await t.pumpAndSettle();
      if (trigger == 'pen' || trigger == 'eraser') {
        expect((actual.zoom, actual.camera), before);
      } else {
        expect(actual.zoom, greaterThan(before.$1));
        expect(overview, findsNothing);
      }
      await fixture.close(t);
    });
  }

  for (final scale in [.12, .25]) {
    testWidgets('one selected overview capsule follows the camera at $scale', (
      t,
    ) async {
      final d = sheet()..zoom = scale;
      for (final (id, x) in [('first', 2000.0), ('second', 3500.0)]) {
        d.cards.add(
          StudyCard(
            id: id,
            type: 'text',
            title: id,
            text: 'Read $id',
            layer: 'main',
            rect: Rect.fromLTWH(x, 2100, 260, 240),
          ),
        );
      }
      await fixture.open(t, fixture.FixtureApi(d.json()));
      final first = find.byKey(const ValueKey('study-overview/first'));
      final second = find.byKey(const ValueKey('study-overview/second'));
      final focus = find.byTooltip('居中聚焦卡片');
      final open = find.byTooltip('展开阅读或播放');
      expect(focus, findsNothing);
      expect(open, findsNothing);
      for (final card in [first, second]) {
        await t.tap(card);
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        for (final control in [focus, open]) {
          expect(control.hitTestable(), findsOneWidget);
          final rect = Rect.fromPoints(
            t.getTopLeft(control),
            t.getBottomRight(control),
          );
          expect(rect.width, greaterThanOrEqualTo(44));
          expect(rect.height, greaterThanOrEqualTo(44));
          expect(rect.bottom, lessThan(t.getTopLeft(card).dy));
          expect(
            t
                .widget<Icon>(
                  find.descendant(of: control, matching: find.byType(Icon)),
                )
                .size,
            19,
          );
        }
        expect(
          t.getTopRight(focus).dx,
          lessThanOrEqualTo(t.getTopLeft(open).dx),
        );
        expect(
          (t.getCenter(focus).dx + t.getCenter(open).dx) / 2,
          closeTo(t.getCenter(card).dx, .01),
        );
      }
      final original = t.getCenter(focus);
      final gesture = await t.createGesture(kind: PointerDeviceKind.trackpad);
      const at = Offset(900, 710);
      await gesture.panZoomStart(at);
      await gesture.panZoomUpdate(at, pan: const Offset(72, 32));
      await t.pump();
      expect(t.getCenter(focus) - original, const Offset(72, 32));
      await gesture.panZoomUpdate(at, pan: const Offset(-4000, 0));
      await t.pump();
      expect(focus, findsNothing);
      await gesture.panZoomUpdate(at, pan: Offset.zero);
      await gesture.panZoomEnd();
      await t.pumpAndSettle();
      await t.tap(open);
      await t.pumpAndSettle();
      expect(find.text('Read second', findRichText: true), findsOneWidget);
      expect(focus, findsNothing);
      await fixture.close(t);
    });
  }

  testWidgets('zooming out unmounts the card contents and restores them at the same world position', (t) async {
    final d = sheet()..cards.add(StudyCard(
      id: 'page', type: 'text', title: 'Title', text: 'Visible text contents',
      layer: 'main', rect: const Rect.fromLTWH(120, 160, 480, 340),
    ));
    final key = await fixture.open(t, fixture.FixtureApi(d.json()));
    final actual = key.currentState!.document!;
    final page = find.byKey(const ValueKey('study-card/page'));
    final body = find.descendant(of: page, matching: find.text('Visible text contents', findRichText: true));
    final overview = find.byKey(const ValueKey('study-overview/page'));
    expect(body, findsOneWidget);
    final initial = actual.cards.single.rect;
    final focus = t.getCenter(page);
    final gesture = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await gesture.panZoomStart(focus);
    await gesture.panZoomUpdate(focus, scale: .22);
    await t.pump();
    expect(overview, findsOneWidget);
    expect(body, findsNothing);
    final label = find.descendant(of: overview, matching: find.text('Title'));
    final initialFontSize = t.widget<Text>(label).style!.fontSize!;
    await gesture.panZoomUpdate(focus, scale: .32);
    await t.pump();
    expect(overview, findsOneWidget);
    await t.pump(const Duration(milliseconds: 350));
    expect(t.widget<Text>(label).style!.fontSize!, lessThan(initialFontSize));
    actual.cards.single.headerTitle = 'Renamed';
    actual.changed();
    await t.pump();
    expect(
      find.descendant(of: overview, matching: find.text('Renamed')),
      findsOneWidget,
    );
    await gesture.panZoomUpdate(focus, scale: 1);
    await t.pump();
    expect(body, findsOneWidget);
    expect(actual.cards.single.rect, initial);
    await gesture.panZoomUpdate(focus, pan: const Offset(-2400, 0));
    await t.pump();
    expect(page, findsNothing);
    await gesture.panZoomUpdate(focus, pan: Offset.zero);
    await t.pump();
    expect(body, findsOneWidget);
    await gesture.panZoomEnd();
    expect(actual.canUndo, isFalse);
    await fixture.close(t);
  });


  testWidgets(
    'a selected text card rotates continuously with its handle and undo restores it',
    (t) async {
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'text',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(480, 330, 360, 220),
            text: '示例',
          ),
        );
      final key = await fixture.open(t, fixture.FixtureApi(d.json()));
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      await t.longPressAt(origin + const Offset(550, 346));
      await t.pumpAndSettle();
      final handle = find.byKey(const ValueKey('study-rotation-handle'));
      final at = t.getCenter(handle);
      final g = await t.startGesture(at);
      await g.moveBy(const Offset(55, 14));
      await t.pump();
      await g.moveBy(const Offset(35, 22));
      await t.pump();
      await g.up();
      await t.pumpAndSettle();
      final actual = key.currentState!.document!;
      expect(actual.cards.single.rotation, greaterThan(.3));
      actual.undo();
      expect(actual.cards.single.rotation, 0);
      await fixture.close(t);
    },
  );

  testWidgets('selection handles follow the card on each canvas zoom frame', (
    t,
  ) async {
    final d = sheet()
      ..cards.add(
        StudyCard(
          id: 'text',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(480, 330, 360, 220),
          text: '示例',
        ),
      );
    final key = await fixture.open(t, fixture.FixtureApi(d.json()));
    final input = find.byKey(const ValueKey('study-input'));
    final origin = t.getTopLeft(input);
    final card = find.byKey(const ValueKey('study-card/text'));
    await t.tapAt(origin + const Offset(550, 346));
    await t.pumpAndSettle();
      final actual = key.currentState!.document!;

    Offset handle(int corner) =>
        t.getCenter(find.byKey(ValueKey('study-resize-handle-$corner')));
    final rotate = find.byKey(const ValueKey('study-rotation-handle'));
    void expectAligned() {
      final bounds = Rect.fromPoints(
        t.getTopLeft(card),
        t.getBottomRight(card),
      );
      final corners = [
        bounds.topLeft,
        bounds.topRight,
        bounds.bottomRight,
        bounds.bottomLeft,
      ];
      for (final (index, corner) in corners.indexed) {
        expect((handle(index) - corner).distance, lessThan(.01));
      }
      expect(
        (t.getCenter(rotate) - bounds.topCenter - const Offset(0, -46))
            .distance,
        lessThan(.01),
      );
      expect(t.getSize(rotate), const Size(44, 44));
    }

    await t.tap(find.byTooltip('放大'));
    await t.pump();
      expect(actual.zoom, greaterThan(1));
    expectAligned();

    final focus = t.getCenter(card);
    final trackpad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      final trackpadZoom = actual.zoom;
    await trackpad.panZoomStart(focus);
    await trackpad.panZoomUpdate(focus, scale: .8, pan: const Offset(15, 12));
    await t.pump();
      expect(actual.zoom, closeTo(trackpadZoom * .8, .001));
    expectAligned();
    await trackpad.panZoomUpdate(focus, scale: 1.25, pan: const Offset(45, 30));
    await t.pump();
      expect(actual.zoom, closeTo(trackpadZoom * 1.25, .001));
    expectAligned();
    await trackpad.panZoomEnd();

    final center = t.getCenter(card);
      final touchZoom = actual.zoom;
    final first = await t.startGesture(center - const Offset(45, 0));
    final second = await t.startGesture(center + const Offset(45, 0));
    await first.moveBy(const Offset(-18, 0));
    await t.pump();
      expect(actual.zoom, greaterThan(touchZoom));
    expectAligned();
    await second.moveBy(const Offset(32, 0));
    await t.pump();
    expectAligned();
    await first.up();
    await second.up();

      expect(actual.canUndo, isFalse);
      final original = actual.cards.single.rect;
      final zoom = actual.zoom;
      final resize = await t.startGesture(handle(2));
      await resize.moveBy(const Offset(54, 33));
      await t.pump();
      expectAligned();
      await resize.up();
      await t.pump();
      final resized = actual.cards.single.rect;
      expect(resized.width, greaterThan(original.width));
      actual.undo();
      await t.pump();
      expect(actual.cards.single.rect, original);
      expectAligned();
      actual.redo();
      await t.pump();
      expect(actual.cards.single.rect, resized);
      expect(actual.zoom, zoom);
      expectAligned();
    await fixture.close(t);
  });

  testWidgets('显示全部材料 carries the view there and a touch stops it', (t) async {
    final d = sheet()
      ..cards.add(
        StudyCard(
          id: 'far',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(3000, 2400, 300, 200),
          text: '远处的笔记',
        ),
      );
    final key = await fixture.open(t, fixture.FixtureApi(d.json()));
    final actual = key.currentState!.document!;
    final start = actual.camera;
    await t.tap(find.byTooltip('显示全部材料'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 120));
    final mid = actual.camera;
    expect(mid, isNot(start), reason: 'the flight has begun');
    await t.pumpAndSettle();
    final end = actual.camera;
    expect(end, isNot(mid), reason: 'it eased toward the cards, not cut');

    // Again from the start; a touch on the canvas stops it where it is.
    actual
      ..camera = start
      ..zoom = 1;
    await t.tap(find.byTooltip('显示全部材料'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 120));
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final g = await t.startGesture(origin + const Offset(700, 900));
    final stopped = actual.camera;
    await t.pump(const Duration(milliseconds: 300));
    expect(actual.camera, stopped);
    await g.up();
    await fixture.close(t);
  });

  testWidgets('narrow canvas offers fit in the overflow menu', (t) async {
    await fixture.open(t, fixture.FixtureApi(sheet().json()));
    t.view.physicalSize = const Size(550, 900);
    await t.pumpAndSettle();
    expect(find.byTooltip('显示全部材料'), findsNothing);
    await t.tap(find.byTooltip('画布菜单'));
    await t.pumpAndSettle();
    expect(
      find.widgetWithText(PopupMenuItem<String>, '显示全部材料'),
      findsOneWidget,
    );
    await fixture.close(t);
  });

  testWidgets(
    'the canvas conversation opens over the canvas and leaves the toolbar available',
    (t) async {
      final key = await fixture.open(t, fixture.FixtureApi(sheet().json()));
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      expect(
        key.currentState!.document!.cards.where(
          (c) => c.type == 'conversation',
        ),
        isEmpty,
      );
      final frame = find.byKey(const ValueKey('canvas-drawer'));
      expect(
        find.descendant(of: frame, matching: find.byType(TextField)),
        findsOneWidget,
      );
      expect(find.byTooltip('页面与材料').hitTestable(), findsOneWidget);
      await fixture.close(t);
    },
  );
}
