import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_selection.dart' show settleAsync, ToolsApi;

StudyCard card({
  String id = 'source',
  String type = 'text',
  String path = '',
}) => StudyCard(
  id: id,
  type: type,
  layer: 'main',
  title: '示例',
  path: path,
  rect: const Rect.fromLTWH(260, 260, 340, 230),
);

Future<void> selectCard(WidgetTester t, StudyCard c) async {
  final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  await t.tapAt(origin + c.rect.topLeft + const Offset(84, 18));
  await t.pumpAndSettle();
}

class _CropApi extends ToolsApi {
  _CropApi(super.doc, this.image);
  final Uint8List image;

  @override
  Future<Uint8List> studyImageBytes(String path) async => image;
}

void main() {
  testWidgets(
    'a spreadsheet paste keeps an empty last cell but drops the final line break',
    (t) async {
      final source = card(type: 'knowledge')
        ..blocks = [
          StudyBlock(type: 'table', columns: ['A', 'B']),
        ];
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(source)).json()),
      );
      final doc = key.currentState!.document!;
      await t.tap(
        find.descendant(
          of: find.byKey(const ValueKey('study-card/source')),
          matching: find.byTooltip(l10n.studyCardMore),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyCardEditKnowledge));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await t.enterText(fields.last, '名称\t成绩\r\n甲\t89\r\n乙\t\r\n');
      await t.tap(find.widgetWithText(FilledButton, '保存'));
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      final block = doc.cards.single.blocks.single;
      expect(block.columns, ['名称', '成绩']);
      expect(block.rows, [
        ['甲', '89'],
        ['乙', ''],
      ]);
      await fixture.close(t);
    },
  );

  testWidgets(
    'a knowledge exercise validates the combined size and keeps all three fields',
    (t) async {
      final source = card(type: 'knowledge')
        ..blocks = [
          StudyBlock(type: 'exercise', text: 'Q', hint: 'H', answer: 'A'),
        ];
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(source)).json()),
      );
      final doc = key.currentState!.document!;
      final frame = find.byKey(const ValueKey('study-card/source'));
      Future<void> edit() async {
        await t.tap(find.descendant(of: frame, matching: find.byTooltip(l10n.studyCardMore)));
        await t.pumpAndSettle();
        await t.tap(find.text(l10n.studyCardEditKnowledge));
        await t.pumpAndSettle();
      }

      final submit = find.widgetWithText(FilledButton, '保存');
      await edit();
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(doc.canUndo, isFalse);
      await edit();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      final large = '大' * 16000;
      await t.enterText(fields.last, large);
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(dialog, findsOneWidget);
      expect(t.widget<TextField>(fields.last).controller!.text, large);
      expect(t.widget<TextField>(fields.at(1)).controller!.text, 'Q');
      expect(t.widget<TextField>(fields.at(2)).controller!.text, 'H');
      expect(doc.canUndo, isFalse);
      await t.enterText(fields.last, '解答');
      await t.tap(submit);
      await t.pumpAndSettle();
      expect(doc.cards.single.blocks.single.answer, '解答');
      expect(doc.debugUndoDepth, 1);
      await fixture.close(t);
    },
  );

  for (final bad in ['ragged', 'rows', 'bytes', 'valid']) {
    testWidgets('knowledge table edit stays in place until valid ($bad)', (
      t,
    ) async {
      final source = card(type: 'knowledge')
        ..blocks = [
          StudyBlock(
            type: 'table',
            columns: ['A', 'B'],
            rows: [
              ['old', '0'],
            ],
          ),
        ];
      final doc = sheet()..cards.add(source);
      addTearDown(doc.dispose);
      final api = fixture.FixtureApi(doc.json());
      final state = (await fixture.open(t, api)).currentState!;
      final d = state.document!;
      final frame = find.byKey(const ValueKey('study-card/source'));
      await t.tap(find.descendant(of: frame, matching: find.byTooltip(l10n.studyCardMore)));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyCardEditKnowledge));
      await t.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final fields = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      final submit = find.widgetWithText(FilledButton, '保存');
      expect(fields, findsNWidgets(2));
      await t.enterText(fields.first, '课后整理');
      const corrected = 'A\tB\nnew\t42';
      final value = switch (bad) {
        'ragged' => 'A\tB\nnew',
        'rows' => 'A\tB\n${List.filled(31, 'one\ttwo').join('\n')}',
        'bytes' => 'A\tB\n${'字' * 2667}\t42',
        _ => corrected,
      };
      await t.enterText(fields.last, value);
      await t.tap(submit);
      await t.pumpAndSettle();
      if (bad != 'valid') {
        expect(dialog, findsOneWidget);
        expect(t.widget<TextField>(fields.first).controller!.text, '课后整理');
        expect(t.widget<TextField>(fields.last).controller!.text, value);
        expect(d.cards.single.title, '示例');
        expect(d.canUndo, isFalse);
        await t.enterText(fields.last, corrected);
        await t.tap(submit);
        await t.pumpAndSettle();
      }
      expect(dialog, findsNothing);
      expect(d.cards.single.title, '课后整理');
      expect(d.cards.single.blocks.single.rows.single, ['new', '42']);
      expect(d.debugUndoDepth, 1);
      expect(await state.flush(), isTrue);
      expect(
        StudyDocument.fromJson(api.doc).cards.single.blocks.single.rows.single,
        ['new', '42'],
      );
      await d.undo();
      expect(d.cards.single.title, '示例');
      expect(d.cards.single.blocks.single.rows.single, ['old', '0']);
      await t.pump(const Duration(milliseconds: 500));
      await fixture.close(t);
    });
  }

  testWidgets('canvas tools highlight only their glyphs and retain their full touch targets', (t) async {
    final capture = GlobalKey();
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(card())).json()),
      capture: capture,
    );
    await selectCard(t, key.currentState!.document!.cards.single);
    final boundary =
        capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
    Future<List<int>> pixels(List<Offset> points) async => (await t.runAsync(() async {
      final image = await boundary.toImage();
      try {
        final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
        return [
          for (final point in points)
            bytes.getUint32((point.dy.floor() * image.width + point.dx.floor()) * 4),
        ];
      } finally {
        image.dispose();
      }
    }))!;

    final more = find.byKey(const ValueKey('study-card-selection-more'));
    final mouse = await t.createGesture(kind: ui.PointerDeviceKind.mouse);
    const away = Offset(1300, 400);
    await mouse.addPointer(location: away);
    for (final button in [
      more,
      find.byKey(const ValueKey('study-snapshot-attach')),
      find.byTooltip('收起笔盒'),
    ]) {
      final bounds = t.getRect(button);
      final center = boundary.globalToLocal(bounds.center);
      final glyph = [
        for (var y = -6; y <= 6; y++)
          for (var x = -6; x <= 6; x++) center + Offset(x.toDouble(), y.toDouble()),
      ];
      final points = [
        ...glyph,
        for (final offset in const [Offset(-14, 0), Offset(14, 0), Offset(0, -18), Offset(0, 18)])
          center + offset,
      ];
      final before = await pixels(points);
      await mouse.moveTo(bounds.center);
      await t.pump();
      await t.pump(const Duration(milliseconds: 240));
      final hover = await pixels(points);
      expect(hover.take(glyph.length), isNot(orderedEquals(before.take(glyph.length))),
          reason: 'the glyph must visibly respond in $button');
      expect(hover.skip(glyph.length), orderedEquals(before.skip(glyph.length)),
          reason: 'the surrounding toolbar and paper must stay clear in $button');
      await mouse.moveTo(away);
      await t.pump();
      await t.pump(const Duration(milliseconds: 240));
      expect(await pixels(points), before);
    }
    // The invisible part of the 44 dp target still accepts a touch.
    final bounds = t.getRect(more);
    await t.tapAt(Offset(bounds.center.dx, bounds.top + 3));
    await t.pumpAndSettle();
    expect(find.text('取消选择'), findsOneWidget);
    await mouse.removePointer();
    await fixture.close(t);
  });

  testWidgets('the card toolbar locks and unlocks a saved position', (t) async {
    final api = fixture.FixtureApi((sheet()..cards.add(card())).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    final c = d.cards.single;
    await selectCard(t, c);
    final bar = find.byKey(const ValueKey('study-card-selection-bar'));
    final grip = find.byKey(const ValueKey('study-rotation-handle'));
    expect(bar, findsOneWidget);
    expect(t.getRect(bar).bottom, lessThan(t.getRect(grip).top));
    expect(find.byTooltip('矩形裁剪'), findsNothing);
    expect(find.byTooltip('剪切'), findsNothing);
    expect(find.byTooltip('复制'), findsNothing);
    await t.tap(find.byKey(const ValueKey('study-card-selection-more')));
    await t.pumpAndSettle();
    expect(find.text('取消选择'), findsOneWidget);
    expect(find.text('粘贴'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('锁定位置'));
    await t.pumpAndSettle();
    expect(grip, findsNothing);
    expect(find.byTooltip('删除'), findsNothing);
    expect(c.positionLocked, isTrue);
    expect(await key.currentState!.flush(), isTrue);
    expect(api.doc['version'], 8);
    await fixture.close(t);

    final reopened = await fixture.open(t, api);
    final saved = reopened.currentState!.document!.cards.single;
    await selectCard(t, saved);
    expect(saved.positionLocked, isTrue);
    expect(grip, findsNothing);
    await t.tap(find.byTooltip('解锁位置'));
    await t.pumpAndSettle();
    expect(saved.positionLocked, isFalse);
    expect(grip, findsOneWidget);
    await fixture.close(t);
  });

  for (final type in ['lecture', 'video', 'text', 'pdf', 'image', 'conversation']) {
    testWidgets('the toolbar for a $type card docks at the top edge', (t) async {
      final nearTop = card(id: type == 'lecture' ? 'lecture' : 'source', type: type)
        ..rect = const Rect.fromLTWH(260, 100, 340, 230);
      if (type == 'video') nearTop.sourceLectureId = 'fixture';
      if (type == 'conversation') {
        nearTop.generation = 'markdown-aside';
        nearTop.conversationId = 'test-aside';
      }
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(nearTop)).json()),
      );
      await selectCard(t, key.currentState!.document!.cards.single);
      final bar = t.getRect(find.byKey(const ValueKey('study-card-selection-bar')));
      final tools = t.getRect(find.byKey(const ValueKey('study-top-tools')));
      expect(bar.top, greaterThanOrEqualTo(tools.bottom));
      expect(bar.top, lessThan(nearTop.rect.top));
      expect(find.byTooltip('锁定位置').hitTestable(), findsOneWidget);
      await fixture.close(t);
    });
  }

  test('a lock in a legacy document raises the format even after unlock', () {
    final legacy = (sheet()..cards.add(card()..positionLocked = true)).json()
      ..['version'] = 3;
    final restored = StudyDocument.fromJson(legacy);
    expect(restored.cards.single.positionLocked, isTrue);
    restored.cards.single.positionLocked = false;
    expect(restored.json()['version'], 8);
    expect(sheet().json()['version'], 3);
  });

  testWidgets('the material index starts a tall linked note without changing zoom', (t) async {
    final note = card()
      ..generation = 'markdown-annotation'
      ..expandedH = 940
      ..rect = const Rect.fromLTWH(340, 220, 620, 940);
    final doc = sheet()..cards.add(note)..zoom = 1.5;
    expect(note.passageLinked, isTrue);
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    await t.tap(find.byTooltip('页面与材料'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(Dialog), matching: find.byType(ListTile)).last);
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    final area = t.getSize(find.byKey(const ValueKey('study-input')));
    final bounds = d.cards.single.visualBounds;
    expect(d.zoom, 1.5);
    expect((d.camera + bounds.topLeft * d.zoom).dy, greaterThan(60));
    expect((d.camera + bounds.topLeft * d.zoom).dy, lessThan(area.height - 60));
    await fixture.close(t);
  });

  testWidgets(
    'continuing an archived aside opens the keyboard without moving the canvas',
    (t) async {
      final aside = card(type: 'conversation')
        ..generation = 'markdown-aside'
        ..conversationId = 'keyboard-chat'
        ..rect = const Rect.fromLTWH(260, 610, 390, 300);
      final key = await fixture.open(
        t,
        fixture.FixtureApi((sheet()..cards.add(aside)).json()),
      );
      final document = key.currentState!.document!;
      final initial = document.camera;
      await t.tap(find.text('在右侧小 C 继续'));
      await t.pumpAndSettle();
      final field = find.byKey(const ValueKey('drawer-input'));
      await t.tap(field);
      await t.pump();
      t.view.viewInsets = const FakeViewPadding(bottom: 580);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      expect(document.camera, initial);
      expect(t.getBottomRight(field).dy, lessThanOrEqualTo(520));
      expect(document.json()['camera'], {
        'x': initial.dx,
        'y': initial.dy,
        'z': document.zoom,
      });
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(document.camera, initial);
      await fixture.close(t);
    },
  );

  testWidgets('an aside cannot create a second card for the same chat', (
    t,
  ) async {
    final aside = card(type: 'conversation')
      ..generation = 'markdown-aside'
      ..conversationId = 'chat-already-in-use';
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(aside)).json()),
    );
    await selectCard(t, key.currentState!.document!.cards.single);
    expect(
      find.byKey(const ValueKey('study-card-selection-bar')),
      findsOneWidget,
    );
    expect(find.byTooltip('创建副本'), findsNothing);
    expect(find.byTooltip('删除'), findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('selection controls leave and return with the card', (t) async {
    final key = await fixture.open(
      t,
      fixture.FixtureApi((sheet()..cards.add(card())).json()),
    );
    await selectCard(t, key.currentState!.document!.cards.single);
    final bar = find.byKey(const ValueKey('study-card-selection-bar'));
    expect(bar, findsOneWidget);
    final input = t.getRect(find.byKey(const ValueKey('study-input')));
    await t.sendKeyDownEvent(LogicalKeyboardKey.space);
    final scroll = await t.startGesture(
      input.center + const Offset(120, 90),
      kind: ui.PointerDeviceKind.mouse,
    );
    await scroll.moveBy(const Offset(-1000, 0));
    await t.pump();
    expect(bar, findsNothing);
    await scroll.moveBy(const Offset(1000, 0));
    await t.pump();
    expect(bar, findsOneWidget);
    await scroll.up();
    await t.sendKeyUpEvent(LogicalKeyboardKey.space);
    await fixture.close(t);
  });

  testWidgets('creating a copy duplicates the card and its attached ink', (
    t,
  ) async {
    final doc = sheet()
      ..cards.addAll([
        card(),
        card(id: 'related')..rect = const Rect.fromLTWH(720, 260, 300, 230),
      ])
      ..connections.add(StudyConnection('link', 'source', 'related', ''));
    doc.strokes.add(
      StudyStroke(
        id: 'ink',
        anchor: 'source',
        layer: 'main',
        points: const [
          InkPoint(Offset(290, 320), .7),
          InkPoint(Offset(322, 340), .7),
        ],
        color: 0xff112233,
        width: 2,
      ),
    );
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
    final d = key.currentState!.document!;
    await selectCard(t, d.cards.first);
    await t.tap(find.byTooltip('创建副本'));
    await t.pumpAndSettle();
    expect(d.cards, hasLength(3));
    expect(d.cards.first.id, 'source');
    expect(d.cards.last.id, isNot('source'));
    expect(d.strokes.first.id, 'ink');
    expect(d.strokes.first.anchor, 'source');
    expect(d.strokes.last.anchor, d.cards.last.id);
    expect(d.connections.single.id, 'link');
    d.undo();
    await t.pumpAndSettle();
    expect(d.cards, hasLength(2));
    expect(d.strokes.single.id, 'ink');
    expect(d.cards.first.id, 'source');
    expect(d.connections.single.id, 'link');
    await fixture.close(t);
  });

  for (final free in [false, true]) {
    testWidgets(
      '${free ? 'free' : 'rectangular'} crop keeps the image and adds a PNG',
      (t) async {
        final png = await t.runAsync(() async {
          final recorder = ui.PictureRecorder();
          Canvas(recorder).drawRect(
            const Rect.fromLTWH(0, 0, 100, 100),
            Paint()..color = Colors.red,
          );
          final picture = recorder.endRecording();
          final image = await picture.toImage(100, 100);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          picture.dispose();
          return bytes!.buffer.asUint8List();
        });
        final source = card(type: 'image', path: 'original.png');
        final api = _CropApi((sheet()..cards.add(source)).json(), png!);
        final key = await fixture.open(t, api);
        final d = key.currentState!.document!;
        await selectCard(t, d.cards.single);
        await t.runAsync(() async {
          await t.tap(find.byTooltip(free ? '自由裁剪' : '矩形裁剪'));
        });
        await settleAsync(t);
        final preview = t.getRect(
          find.byKey(const ValueKey('study-card-crop-image')),
        );
        Offset at(double x, double y) =>
            preview.topLeft + Offset(x * preview.width, y * preview.height);
        final gesture = await t.startGesture(at(.25, .25));
        if (free) await gesture.moveTo(at(.75, .25));
        await gesture.moveTo(at(.75, .75));
        await gesture.up();
        await t.pumpAndSettle();
        await t.runAsync(() async {
          await t.tap(find.text('裁剪为副本'));
          await t.pump();
        });
        await settleAsync(t);
        expect(d.cards, hasLength(2));
        expect(d.cards.first.path, 'original.png');
        expect(d.cards.last.type, 'image');
        await t.runAsync(() async {
          final codec = await ui.instantiateImageCodec(api.uploaded!);
          final frame = (await codec.getNextFrame()).image;
          final rgba = (await frame.toByteData())!;
          expect(frame.width, inInclusiveRange(49, 51));
          expect(frame.height, inInclusiveRange(49, 51));
          final alpha = rgba.getUint8(
            4 * (frame.height - 3) * frame.width + 11,
          );
          expect(alpha, free ? 0 : 255);
          frame.dispose();
          codec.dispose();
        });
        d.undo();
        await t.pumpAndSettle();
        expect(d.cards.single.path, 'original.png');
        await fixture.close(t);
      },
    );
  }
}
