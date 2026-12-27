import 'package:coursive/widgets/toast.dart';
import 'package:coursive/l10n/l10n.dart';

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_selection.dart' show ToolsApi, settleAsync;

StudyDocument doc() => StudyDocument()
  ..camera = Offset.zero
  ..zoom = 1
  ..cards = [
    StudyCard(
      id: 'text',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(200, 200, 400, 300),
      title: 'Source',
      text: 'Source text',
    ),
  ]
  ..strokes = [
    StudyStroke(
      id: 'ink',
      layer: 'main',
      points: [
        const InkPoint(Offset(260, 300), .8),
        const InkPoint(Offset(380, 300), .8),
      ],
      color: 0xff111111,
      width: 3,
    ),
  ];
Future<void> select(WidgetTester t, Rect r) async {
  await t.tap(find.byKey(const ValueKey('study-tool-region')));
  await t.pumpAndSettle();
  // Exercise the default freehand mode.
  final o = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  final g = await t.startGesture(o + r.topLeft, kind: PointerDeviceKind.stylus);
  for (final p in [r.topRight, r.bottomRight, r.bottomLeft, r.topLeft]) {
    await g.moveTo(o + p);
    await t.pump();
  }
  await g.up();
  await t.pumpAndSettle();
}

Future<void> menu(WidgetTester t, String text) async {
  await t.tap(find.byKey(const ValueKey('study-selection-actions')));
  await t.pumpAndSettle();
  await t.ensureVisible(find.text(text).last);
  await t.pumpAndSettle();
  await t.tap(find.text(text).last);
  await t.pump();
}

class ReviewApi extends ToolsApi {
  ReviewApi(super.doc);
  bool offline=false;
  @override
  Future<dynamic> canvasRun(String id) async => offline?{'state':'error','error':'offline'}:{
    'state':'done','blocks':[
      {'kind':'text','sourceStrokeIds':['ink'],'text':'swtch','uncertainSpans':['swtch']},
    ],
  };
}

Future<void> openReview(WidgetTester t) async {
  await select(t, const Rect.fromLTRB(240, 280, 400, 320));
  await t.tap(find.byTooltip(l10n.inkBeauty));
  await t.pump(const Duration(milliseconds: 350));
}

void main() {
  testWidgets('two approved PNGs preview in place, correct locally, compare and undo', (t) async {
    final api = ReviewApi((doc()..revision = 7).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    final original = d.strokes.single;
    await openReview(t);
    expect(api.starts, 0);
    await t.tap(find.text(l10n.studyRecognizeStart));
    await settleAsync(t);
    expect(api.starts, 1);
    expect(api.request!['task'], 'ink_beautify');
    expect(d.revision, 7);
    expect(api.request!['selection']['revision'], d.revision);
    expect(api.request!['visuals'].length, 2);
    expect(api.request!['keywords'], contains('Source'));
    expect(d.review.saved, isEmpty);
    expect(d.review.preview!.single.item.text, 'swtch');
    await t.tap(find.text(l10n.inkBeautyUncertain(1)));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'swtch()');
    await t.tap(find.text(l10n.commonSave).last);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('ink-review-font')));
    await t.pumpAndSettle();
    await t.tap(find.text('Excalifont').last);
    await t.pumpAndSettle();
    expect(d.review.preview!.single.fontFamily, 'excalifont');
    await t.tap(find.text(l10n.inkBeautyHand).hitTestable().first);
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.inkBeautyPrint).last);
    await t.pumpAndSettle();
    final held = await t.startGesture(t.getCenter(find.text(l10n.inkBeautyHold)));
    await t.pump();
    expect(d.review.visible, isEmpty);
    await held.up();
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.inkBeautyApply));
    await settleAsync(t);
    expect(d.review.saved.single.item.text, 'swtch()');
    expect(d.review.saved.single.mode, InkStyle.print);
    expect(d.strokes.single, same(original));
    await t.tap(find.text(l10n.inkBeautyRaw));
    await t.pumpAndSettle();
    expect(d.review.visible, isEmpty);
    await t.tap(find.text(l10n.inkBeautyClean));
    await t.pumpAndSettle();
    expect(d.review.visible.length, 1);
    expect(api.starts, 1);
    await d.undo();
    await t.pumpAndSettle();
    expect(d.review.saved, isEmpty);
    expect(d.strokes.single, same(original));
    await fixture.close(t);
  });
  testWidgets('ink review sends the revision returned by the pending save', (t) async {
    final api = ReviewApi((doc()..revision = 7).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    await openReview(t);
    d.cards.single.text = 'Pending save';
    d.changed();
    expect(d.revision, 7);
    await t.tap(find.text(l10n.studyRecognizeStart));
    await settleAsync(t);
    expect(api.starts, 1);
    expect(d.revision, 8);
    expect(api.doc['revision'], d.revision);
    expect(api.request!['selection']['revision'], d.revision);
    await fixture.close(t);
  });

  for (final change in ['edit', 'revision']) {
    testWidgets('ink review rejects a changed $change during capture before upload', (t) async {
      final api = ReviewApi((doc()..revision = 7).json());
      final key = await fixture.open(t, api);
      final d = key.currentState!.document!;
      final original = d.strokes.single;
      await openReview(t);
      d.changed();
      await t.tap(find.text(l10n.studyRecognizeStart));
      // Drain the save microtasks before allowing the asynchronous PNG raster to finish.
      await t.pump();
      expect(d.revision, 8);
      expect(d.review.busy, isTrue);
      if (change == 'edit') {
        d.cards.single.text = 'Changed during capture';
        d.changed();
      } else {
        d.revision++;
      }
      await settleAsync(t);
      expect(api.starts, 0);
      expect(find.text(l10n.studySelectionChanged), findsOneWidget);
      expect(d.review.busy, isFalse);
      expect(d.review.preview, isNull);
      expect(d.strokes.single, same(original));
      await fixture.close(t);
    });
  }

  testWidgets('vision failure leaves all samples untouched and no preview', (t) async {
    final api = ReviewApi(doc().json())..offline = true;
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    final original = d.strokes.single;
    await openReview(t);
    await t.tap(find.text(l10n.studyRecognizeStart));
    await settleAsync(t);
    expect(api.starts, 1);
    expect(d.strokes.single, same(original));
    expect(d.review.saved, isEmpty);
    expect(d.review.preview, isNull);
    await fixture.close(t);
  });

  testWidgets('lasso snaps to a rotated card and its corner resizes the card', (t) async {
    final original = doc()..strokes.clear();
    original.cards.single.rotation = .12;
    final key = await fixture.open(t, ToolsApi(original.json()));
    final card = key.currentState!.document!.cards.single;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final tip = card.corners.first;
    await select(t, Rect.fromPoints(tip - const Offset(30, 30), tip + const Offset(1, 1)));
    final corner = find.byKey(const ValueKey('study-resize-handle-0'));
    expect((t.getCenter(corner) - origin - card.corners.first).distance, lessThan(1));
    final opposite = card.corners[2];
    final before = card.rect;
    await t.drag(corner, const Offset(-45, 20), kind: PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(card.rect, isNot(before));
    expect((card.corners[2] - opposite).distance, lessThan(1));
    await fixture.close(t);
  });

  testWidgets('mixed selection moves a card and loose ink with a single undo', (t) async {
    final key = await fixture.open(t, ToolsApi(doc().json()));
    final board = key.currentState!.document!;
    final before = board.cards.single.rect;
    final ink = board.strokes.single.points.first.p;
    await select(t, before.inflate(25));
    expect(find.byKey(const ValueKey('study-rotation-handle')), findsNothing);
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    const offset = Offset(72, 41);
    final drag = await t.startGesture(origin + before.center, kind: PointerDeviceKind.mouse);
    await drag.moveBy(offset);
    await drag.up();
    await t.pumpAndSettle();
    expect(board.cards.single.rect, before.shift(offset));
    expect(board.strokes.single.points.first.p, ink + offset);
    board.undo();
    await t.pumpAndSettle();
    expect(board.cards.single.rect, before);
    expect(board.strokes.single.points.first.p, ink);
    await fixture.close(t);
  });

  testWidgets(
    'ink lasso drags fixed strokes and exposes transforms only on request',
    (t) async {
      final document = doc()
        ..cards.clear()
        ..strokes = [
          StudyStroke(
            id: 'ink',
            layer: 'main',
            width: 12,
            color: 0xff26354a,
            points: [
              const InkPoint(Offset(320, 250), 1),
              const InkPoint(Offset(400, 430), 1),
            ],
          ),
        ];
      final key = await fixture.open(t, ToolsApi(document.json()));
      final input = find.byKey(const ValueKey('study-input'));
      final origin = t.getTopLeft(input);
      final grip = find.byKey(const ValueKey('study-rotation-handle'));
      final bar = find.byKey(const ValueKey('study-selection-bar'));
      const crop = Rect.fromLTRB(340, 355, 445, 460);
      await select(t, crop);
      expect(grip, findsNothing);
      expect(find.byKey(const ValueKey('study-selection-outline')), findsNothing);
      final feedback = t.widget<CustomPaint>(
        find.byKey(const ValueKey('study-feedback')),
      );
      final recorded = TestRecordingCanvas();
      feedback.painter!.paint(recorded, t.getSize(input));
      expect(
        recorded.invocations.where((c) => c.invocation.memberName == #drawPath),
        isNotEmpty,
      );
      expect(
        t.getRect(bar).overlaps(document.strokes.single.bounds.shift(origin)),
        isFalse,
      );
      expect(find.byTooltip('更多操作'), findsOneWidget);
      final first = document.strokes.single.points.first.p;
      const delta = Offset(55, 30);
      final move = await t.startGesture(
        origin + crop.center,
        kind: PointerDeviceKind.mouse,
      );
      await move.moveBy(delta);
      await t.pump();

      await move.cancel();
      await t.pumpAndSettle();
      expect(key.currentState!.document!.strokes.single.points.first.p, first);
      final second = await t.startGesture(
        origin + crop.center,
        kind: PointerDeviceKind.mouse,
      );
      await second.moveBy(delta);
      await second.up();
      await t.pumpAndSettle();
      expect(key.currentState!.document!.strokes.single.points.first.p, first + delta);
      await t.tap(find.byTooltip(l10n.studyTransformSelection));
      await t.pumpAndSettle();
      expect(bar, findsOneWidget);
      expect(
        find.byKey(const ValueKey('study-card-selection-bar')),
        findsNothing,
      );
      expect(grip, findsOneWidget);
      final d = key.currentState!.document!;
      final start = d.strokes.single.points.first.p;
      final rotate = await t.startGesture(
        t.getCenter(grip),
        kind: PointerDeviceKind.mouse,
      );
      await rotate.moveBy(const Offset(90, 90));
      await rotate.up();
      await t.pumpAndSettle();
      expect(d.strokes.single.points.first.p, isNot(start));
      expect(find.byKey(const ValueKey('study-selection-outline')), findsOneWidget);
      await fixture.close(t);
    },
  );

  testWidgets('filter excludes document while selecting ink', (t) async {
    final api = ToolsApi(doc().json());
    final key = await fixture.open(t, api);
    await select(t, const Rect.fromLTRB(180, 180, 620, 520));
    await menu(t, '套索选择对象');
    await t.pumpAndSettle();
    await t.tap(find.text('文字与知识卡片'));
    await t.tap(find.text('保存').last);
    await t.pumpAndSettle();
    await select(t, const Rect.fromLTRB(180, 180, 620, 520));
    await menu(t, '顺时针旋转 90°');
    await settleAsync(t);
    final d = key.currentState!.document!;
    expect(d.cards.single.rect, doc().cards.single.rect);
    expect(
      d.strokes.single.points.first.p.dx,
      closeTo(d.strokes.single.points.last.p.dx, .01),
    );
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets('capture imports PNG, retains sources and original ink', (
    t,
  ) async {
    final api = ToolsApi(doc().json());
    final key = await fixture.open(t, api);
    final ink = jsonEncode(
      key.currentState!.document!.strokes.map((s) => s.json()).toList(),
    );
    await select(t, const Rect.fromLTRB(180, 180, 620, 520));
    await menu(t, '摘录');
    await settleAsync(t);
    expect(api.uploaded?.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final d = key.currentState!.document!;
    expect(d.cards.length, 2);
    expect(d.cards.last.sources.first.objectId, 'text');
    expect(jsonEncode(d.strokes.map((s) => s.json()).toList()), ink);
    d.undo();
    expect(d.cards.length, 1);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets(
    'recognition requires consent and insertion confirms corrected text',
    (t) async {
      final api = ToolsApi((doc()..revision = 9).json());
      final key = await fixture.open(t, api);
      await select(t, const Rect.fromLTRB(240, 280, 400, 320));
      await menu(t, l10n.studyRecognizeInk);
      await t.pump(const Duration(milliseconds: 350));
      expect(api.starts, 0);
      await t.tap(find.text('开始识别'));
      await settleAsync(t);
      expect(api.starts, 1);
      expect(api.request!['selection']['revision'], 9);
      expect(api.request!['selection']['objects'], isEmpty);
      expect(api.request!['visuals'].single['source_id'], 'selected-ink');
      expect(key.currentState!.document!.cards.length, 1);
      await t.enterText(find.byType(TextField).last, 'Corrected text');
      await t.tap(find.text('插入文字卡片'));
      await settleAsync(t);
      final d = key.currentState!.document!;
      expect(d.cards.last.text, 'Corrected text');
      expect(d.strokes.length, 1);
      expect(d.cards.last.sources.single.strokeIds, ['ink']);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets('region links have reciprocal sources and one undo step', (
    t,
  ) async {
    final original = doc()
      ..cards.add(
        StudyCard(
          id: 'second',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(800, 200, 400, 300),
          text: 'Second',
        ),
      );
    final api = ToolsApi(original.json());
    final key = await fixture.open(t, api);
    await select(t, const Rect.fromLTRB(220, 220, 450, 400));
    await menu(t, '关联');
    await settleAsync(t);
    final hint = find.text(l10n.studyLinkPending);
    expect(hint, findsOneWidget);
    // The pending-link hint can cover the region button on a small viewport.
    await t.pump(const ToastMessage('').lifetime);
    await t.pumpAndSettle();
    expect(hint, findsNothing);
    expect(find.byKey(const ValueKey('study-tool-region')).hitTestable(), findsOneWidget);
    await select(t, const Rect.fromLTRB(820, 220, 1100, 400));
    await t.tap(find.byTooltip(l10n.studyRelateHereHint));
    await settleAsync(t);
    final d = key.currentState!.document!;
    expect(d.cards.length, 2);
    expect(d.connections.map((e)=>e.from),containsAll(['text','ink']));
    final link=d.connections.firstWhere((e)=>e.from=='text');
    expect(link.from, 'text');
    expect(link.to, 'second');
    expect(link.anchorLink!.source.card,'text');
    expect(link.anchorLink!.target.card,'second');
    expect(StudyDocument.fromJson(d.json()).connections.length, 2);
    d.undo();
    expect(d.cards.length, 2);
    expect(d.connections, isEmpty);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets('shape handles commit geometry with undo', (t) async {
    final api = ToolsApi(doc().json());
    final key = await fixture.open(t, api);
    await select(t, const Rect.fromLTRB(240, 280, 400, 320));
    await menu(t, '编辑形状锚点');
    await t.pump(const Duration(milliseconds: 350));
    final area = t.getRect(find.byKey(const ValueKey('study-shape-editor')));
    final x = area.left + area.width * 36 / 192;
    await t.dragFrom(Offset(x, area.center.dy), const Offset(0, 40));
    await t.pump();
    await t.tap(find.text('保存').last);
    await settleAsync(t);
    final d = key.currentState!.document!;
    expect(d.strokes.single.gesture, 'ink');
    expect(d.strokes.single.points.first.p.dy, isNot(300));
    d.undo();
    expect(d.strokes.single.points.first.p.dy, 300);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
}
