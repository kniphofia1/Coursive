// Real widget rasterization and snapshot lifecycle; no claim of model quality.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_selection.dart' show SelectionApi, document, settleAsync;

/// A free lasso through [points]; the region tool starts freehand.
Future<void> selectPolygon(WidgetTester t, List<Offset> points) async {
  await t.tap(find.byKey(const ValueKey('study-tool-region')));
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('自由套索'));
  await t.pumpAndSettle();
  final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  final g = await t.startGesture(
    origin + points.first,
    kind: PointerDeviceKind.stylus,
  );
  for (final p in points.skip(1)) {
    await g.moveTo(origin + p);
    await t.pump();
  }
  await g.up();
  await t.pumpAndSettle();
}

/// A rectangle from [a] to [b].
Future<void> selectRect(WidgetTester t, Offset a, Offset b) async {
  await t.tap(find.byKey(const ValueKey('study-tool-region')));
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('矩形框选'));
  await t.pumpAndSettle();
  final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  final g = await t.startGesture(origin + a, kind: PointerDeviceKind.stylus);
  await g.moveTo(origin + b);
  await g.up();
  await t.pumpAndSettle();
}

/// Lassoes [rect], opens 「问 AI」 in place and types the question.
Future<void> enclose(WidgetTester t, Rect rect) async {
  await selectPolygon(t, [
    rect.topLeft,
    rect.topRight,
    rect.bottomRight,
    rect.bottomLeft,
    rect.topLeft,
  ]);
  await t.tap(find.text('问 AI').last);
  await settleAsync(t);
  await t.enterText(
    find.byKey(const ValueKey('drawer-input')),
    'Explain this page',
  );
}

/// Attach the in-memory preview and explicitly consent to send its pixels.
Future<void> allowImages(WidgetTester t) async {
  if(find.byKey(const ValueKey('drawer-image-consent-0')).evaluate().isEmpty){
    await t.tap(find.byKey(const ValueKey('study-skills')));
    await t.pumpAndSettle();
    await t.tap(find.text('附加选区图像'));
  }
  await settleAsync(t);
  await t.tap(find.byKey(const ValueKey('drawer-image-consent-0')));
  await t.pumpAndSettle();
}

Future<void> send(WidgetTester t, SelectionApi api) async {
  await t.pump();
  await t.tap(find.byTooltip('发送问题'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pumpAndSettle();
}

/// The selection bar's attach button: the region's pixels join the
/// conversation on stage, or start one.
Future<void> attachShot(WidgetTester t) async {
  await t.tap(find.byKey(const ValueKey('study-snapshot-attach')));
  await settleAsync(t);
}

Future<ui.Image> decode(WidgetTester t, Uint8List bytes) async =>
    (await t.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      return (await codec.getNextFrame()).image;
    }))!;

class _DelayedUpload extends SelectionApi {
  _DelayedUpload(super.doc);
  final release = Completer<void>();

  @override
  Future<dynamic> uploadStudyAttachment(
    String lecture,
    Uint8List bytes,
    Map selection,
  ) async {
    final result = await super.uploadStudyAttachment(lecture, bytes, selection);
    await release.future;
    return result;
  }
}

void main() {
  testWidgets('retry reuses crop receipts once and replaces the failed bubble', (t) async {
    final api = SelectionApi(document().json());
    await fixture.open(t, api);
    await enclose(t, const Rect.fromLTRB(180, 180, 500, 500));
    await allowImages(t);
    await send(t, api);
    final original = api.request!;
    expect(original['attachments'], hasLength(1));
    final turnId = original['turn_id'];
    expect(find.byType(InputChip), findsWidgets);
    api.answerResult = {'state': 'done', 'answer': 'Retried'};
    final retry = find.byKey(ValueKey('drawer-regenerate-$turnId'));
    await t.ensureVisible(retry);
    await t.tap(retry);
    await t.pumpAndSettle();
    expect(api.uploads, hasLength(1));
    expect(api.request!['turn_id'], turnId);
    expect(api.request!['drawer']['chips'], original['drawer']['chips']);
    expect(api.request!['attachments'], original['attachments']);
    expect((api.request!['drawer']['chips'] as List).where((c) => c['attachment_id'] == 'snapshot-1'), hasLength(1));
    expect(api.conversations.values.single['turns'], hasLength(1));
    expect(find.byType(InputChip), findsNothing);
    expect(t.widget<TextField>(find.byKey(const ValueKey('drawer-input'))).controller!.text, isEmpty);
    await fixture.close(t);
  });

  testWidgets(
    'stopping an in-flight screenshot saves its receipt without starting a run',
    (t) async {
      final api = _DelayedUpload(document().json());
      await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 180, 500, 500));
      await allowImages(t);
      await t.tap(find.byTooltip('发送问题'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(api.uploads, hasLength(1));
      await t.tap(find.byKey(const ValueKey('drawer-stop')));
      api.release.complete();
      await t.pumpAndSettle();
      final turn = (api.conversations.values.single['turns'] as List).single;
      expect(turn['state'], 'cancelled');
      expect((turn['attachments'] as List).single['id'], 'snapshot-1');
      expect((turn['chips'] as List).last['attachment_id'], 'snapshot-1');
      expect(api.request, isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'selected material can generate a handout for review without writing cards',
    (t) async {
      final api = SelectionApi(document().json())
        ..answerResult = {
          'state': 'done',
          'keep_intent': 'cards',
          'answer': '# 进程调度\n\n## 概念\n核心是轮流运行。\n\n## 自测\n为什么单核也能并发？\n\n## 下一步\n尝试举出一个例子。',
          'sources': [
            {
              'id': 'source-p0',
              'canvasId': 'lec:fixture',
              'kind': 'text',
              'object_id': 'p0',
              'start': 0,
              'end': 9,
              'quote': 'Content 0',
            },
          ],
          'trace': [],
        };
      final key = await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 200, 402, 436));
      await t.enterText(find.byKey(const ValueKey('drawer-input')), '整理成讲义');
      await send(t, api);
      expect(api.request?['question'], '整理成讲义');
      expect(api.uploads, isEmpty);
      expect(find.byTooltip('预览待确认草稿'), findsOneWidget);
      expect(
        key.currentState!.document!.cards.where(
          (c) => c.generation.startsWith('canvas-turn:'),
        ),
        isEmpty,
      );
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 2));
    },
  );

  testWidgets(
    'image opt-in restores an IME-obscured selection without losing the question',
    (t) async {
      final api = SelectionApi(document().json());
      await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 180, 620, 640));
      // The original rectangle extends below the resized viewport.
      t.view.viewInsets = const FakeViewPadding(bottom: 600);
      await t.pumpAndSettle();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.textInput, (
        call,
      ) async {
        if (call.method == 'TextInput.hide') {
          t.view.viewInsets = const FakeViewPadding();
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.textInput, null);
        t.testTextInput.register();
      });
      await allowImages(t);
      expect(
        find.byKey(const ValueKey('drawer-image-preview')),
        findsOneWidget,
      );
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('drawer-input')))
            .controller!
            .text,
        'Explain this page',
      );
      await send(t, api);
      expect(api.uploads, hasLength(1));
      expect(api.metadata.single['bounds'], [180.0, 180.0, 440.0, 460.0]);
      expect(api.request?['question'], 'Explain this page');
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'a concave open lasso binds thirteen cards and anchored ink but skips its cutout',
    (t) async {
      final board = document()..cards.clear();
      for (var i = 0; i < 13; i++) {
        board.cards.add(
          StudyCard(
            id: 'card-$i',
            type: 'text',
            layer: 'main',
            rect: Rect.fromLTWH(230 + i * 24, 250, 148, 80),
            title: 'Card $i',
            text: 'Content $i',
          ),
        );
      }
      board.cards.add(
        StudyCard(
          id: 'cutout',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(430, 440, 148, 80),
          text: 'Outside the lasso',
        ),
      );
      board.strokes.add(
        StudyStroke(
          id: 'anchored',
          layer: 'main',
          anchor: 'card-0',
          width: 3,
          color: 0xff222222,
          points: const [
            InkPoint(Offset(245, 285), 1),
            InkPoint(Offset(275, 285), 1),
          ],
        ),
      );
      final api = SelectionApi(board.json());
      await fixture.open(t, api);
      await selectPolygon(t, const [
        Offset(200, 210),
        Offset(760, 210),
        Offset(760, 370),
        Offset(395, 370),
        Offset(395, 590),
        Offset(200, 590),
      ]);
      expect(find.byKey(const ValueKey('study-rotation-handle')), findsNothing);
      await t.tap(find.text('问 AI').last);
      await t.pumpAndSettle();
      await settleAsync(t);
      await t.enterText(
        find.byKey(const ValueKey('drawer-input')),
        'Read card 13',
      );
      await allowImages(t);
      await send(t, api);
      final ids = [for (var i = 0; i < 13; i++) 'card-$i'];
      final chips = (api.request!['drawer']['chips'] as List).cast<Map>();
      expect(
        chips.where((c) => c['kind'] == 'card').map((c) => c['object_id']),
        ids,
      );
      expect(
        chips.singleWhere((c) => c['kind'] == 'region')['anchor']['stroke_ids'],
        ['anchored'],
      );
      final snapshot = api.metadata.single;
      expect(snapshot['bounds'], [200, 210, 560, 380]);
      expect(
        (snapshot['sources'] as List)
            .map((s) => s['objectId'])
            .where((id) => id != ''),
        ids,
      );
      expect(api.conversations.values.single['turns'].single['chips'], chips);
      await fixture.close(t);
    },
  );

  testWidgets(
    'grazing an image attaches the explicit snapped crop for this turn',
    (t) async {
      final board = document()..cards.clear();
      board.cards.add(
        StudyCard(
          id: 'diagram',
          type: 'image',
          layer: 'main',
          rect: const Rect.fromLTWH(390, 310, 210, 200),
          title: 'Diagram',
        ),
      );
      final api = SelectionApi(board.json());
      await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(335, 255, 390, 310));
      expect(api.uploads, isEmpty);
      await allowImages(t);
      await send(t, api);
      final chips = (api.request!['drawer']['chips'] as List).cast<Map>();
      expect(
        chips.singleWhere((c) => c['kind'] == 'card')['object_id'],
        'diagram',
      );
      expect(
        chips.singleWhere((c) => c['kind'] == 'region')['attachment_id'],
        isNotEmpty,
      );
      expect(api.uploads, hasLength(1));
      await fixture.close(t);
    },
  );

  for (final images in [false, true]) {
    testWidgets('whole PDF card quick question sends with images=$images', (
      t,
    ) async {
      final d = StudyDocument()
        ..camera = Offset.zero
        ..zoom = 1
        ..cards.add(
          StudyCard(
            id: 'page',
            type: 'pdfdoc',
            layer: 'main',
            rect: const Rect.fromLTWH(200, 200, 400, 420),
            title: 'Sample PDF',
            text: 'Page text',
            page: 3,
            pageCount: 5,
          ),
        );
      final api = SelectionApi(d.json());
      await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 180, 620, 640));
      if (images) {
        await allowImages(t);
        // The learner sees the exact pixels before they go.
        expect(
          find.byKey(const ValueKey('drawer-image-preview')),
          findsOneWidget,
        );
      }
      await send(t, api);
      expect(api.request?['question'], 'Explain this page');
      expect(api.request?['context_scope'], 'selected');
      final chip = (api.request!['drawer']['chips'] as List).singleWhere(
        (c) => c['kind'] == 'card',
      );
      expect((chip['object_id'], chip['anchor']['page']), ('page', 3));
      expect(api.request!.containsKey('visuals'), isFalse);
      if (images) {
        expect(api.uploads, hasLength(1));
        expect(api.request!['attachments'], hasLength(1));
        expect(api.uploads.single.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
        final image = await decode(t, api.uploads.single);
        expect(image.width, greaterThan(400));
        image.dispose();
      } else {
        // With 「看图」 off no screenshot is taken at all.
        expect(api.uploads, isEmpty);
        expect(api.request!['attachments'], isEmpty);
      }
      expect(api.conversations, hasLength(1));
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    });
  }

  testWidgets('a lasso inside a PDF binds the entire current page', (t) async {
    final d = StudyDocument()
      ..camera = Offset.zero
      ..zoom = 1;
    d.cards.add(
      StudyCard(
        id: 'page',
        type: 'pdfdoc',
        layer: 'main',
        rect: const Rect.fromLTWH(200, 200, 400, 420),
        pageAspect: .75,
        page: 3,
        pageCount: 5,
      ),
    );
    final api = SelectionApi(d.json());
    await fixture.open(t, api);
    await enclose(t, const Rect.fromLTRB(300, 300, 400, 400));
    await send(t, api);
    final chip = (api.request!['drawer']['chips'] as List).singleWhere(
      (c) => c['kind'] == 'card',
    );
    expect((chip['object_id'], chip['anchor']['page']), ('page', 3));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets('empty lasso dismisses without creating a question', (t) async {
    final api = SelectionApi(
      (StudyDocument()
            ..camera = Offset.zero
            ..zoom = 1)
          .json(),
    );
    await fixture.open(t, api);
    await selectRect(t, const Offset(200, 200), const Offset(450, 450));
    expect(find.byKey(const ValueKey('study-selection-bar')), findsNothing);
    expect(api.request, isNull);
    expect(api.conversations, isEmpty);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets(
    'three sources produce one immutable screenshot sent with their text',
    (t) async {
      final api = SelectionApi(document().json());
      final key = await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 200, 840, 440));
      await allowImages(t);
      await send(t, api);
      expect(api.uploads, hasLength(1));
      expect(api.metadata.single['sources'], hasLength(3));
      expect(api.metadata.single['bounds'], [180.0, 200.0, 660.0, 240.0]);
      expect(api.selection?['objects'], ['p0', 'p1', 'p2']);
      expect(api.request?['attachments'], hasLength(1));
      expect(api.request!.containsKey('visuals'), isFalse);
      final saved = api.conversations.values.single;
      expect(
        key.currentState!.document!.cards.where((c) => c.canvasAside),
        isEmpty,
      );
      expect(saved['version'], 2);
      final turn = saved['turns'].single;
      expect(turn['attachments'], hasLength(1));
      expect(
        (turn['chips'] as List)
            .where((c) => c['kind'] == 'card')
            .map((c) => c['object_id']),
        ['p0', 'p1', 'p2'],
      );
      // The sent pixels are fixed; later edits never re-upload.
      key.currentState!.document!.cards.first.text = 'changed after sending';
      await settleAsync(t);
      expect(api.uploads, hasLength(1));
      final image = await decode(t, api.uploads.single);
      expect(image.width / image.height, closeTo(660 / 240, .01));
      expect(image.width, greaterThan(660));
      image.dispose();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      final reopened = await fixture.open(t, api);
      expect(
        reopened.currentState!.document!.cards.where((c) => c.canvasAside),
        isEmpty,
      );
      await t.tap(find.byKey(const ValueKey('drawer-capsule')));
      await t.pumpAndSettle();
      expect(find.text('Explain this page'), findsOneWidget);
      expect(api.conversations, hasLength(1));
      expect(api.uploads, hasLength(1));
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'free lasso does not select a card outside its polygon but inside its bounding box',
    (t) async {
      final d = StudyDocument()
        ..camera = Offset.zero
        ..zoom = 1;
      d.cards.add(
        StudyCard(
          id: 'outside',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(500, 500, 180, 150),
          text: 'Outside triangle',
        ),
      );
      await fixture.open(t, SelectionApi(d.json()));
      await selectPolygon(t, const [
        Offset(150, 150),
        Offset(750, 150),
        Offset(150, 750),
        Offset(150, 150),
      ]);
      expect(find.byKey(const ValueKey('study-selection-bar')), findsNothing);
      expect(
        find.byKey(const ValueKey('study-selection-outline')),
        findsNothing,
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('single-card selection captures the actual card edges', (
    t,
  ) async {
    final api = SelectionApi(document().json());
    await fixture.open(t, api);
    await selectRect(t, const Offset(180, 200), const Offset(400, 440));
    await attachShot(t);
    expect(api.uploads, isEmpty);
    await t.enterText(find.byKey(const ValueKey('drawer-input')), 'check crop');
    await allowImages(t);
    await send(t, api);
    expect(api.metadata.single['bounds'], [200.0, 220.0, 180.0, 200.0]);
    expect(api.metadata.single['polygon'], [
      [200.0, 220.0],
      [380.0, 220.0],
      [380.0, 420.0],
      [200.0, 420.0],
    ]);
    final image = await decode(t, api.uploads.single);
    final rgba = (await t.runAsync(() => image.toByteData()))!.buffer
        .asUint8List();
    expect(rgba[3], 255);
    expect(rgba[rgba.length - 1], 255);
    expect(image.width / image.height, closeTo(180 / 200, .01));
    image.dispose();
    expect(api.request, isNotNull);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets('a partial single-card rectangle attaches the snapped card', (
    t,
  ) async {
    final api = SelectionApi(document().json());
    await fixture.open(t, api);
    await selectRect(t, const Offset(220, 260), const Offset(320, 360));
    await attachShot(t);
    expect(api.uploads, isEmpty);
    await t.enterText(find.byKey(const ValueKey('drawer-input')), 'check crop');
    await allowImages(t);
    await send(t, api);
    expect(api.metadata.single['bounds'], [200.0, 220.0, 180.0, 200.0]);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets(
    'failed upload retries identical pixels after the original card changes',
    (t) async {
      final api = SelectionApi(document().json())..failUpload = true;
      final key = await fixture.open(t, api);
      await selectRect(t, const Offset(220, 260), const Offset(320, 360));
      await attachShot(t);
      await t.enterText(find.byType(TextField).last, 'keep draft');
      expect(api.uploads, isEmpty);
      await allowImages(t);
      await send(t, api);
      expect(api.uploads, hasLength(1));
      key.currentState!.document!.cards.first.text = 'different content';
      api.failUpload = false;
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('drawer-input')))
            .controller!
            .text,
        'keep draft',
      );
      await send(t, api);
      expect(api.uploads, hasLength(2));
      expect(api.uploads.first, api.uploads.last);
      expect(
        api.conversations.values.single['turns'].single['attachments'],
        hasLength(1),
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'lasso masks pixels outside its contour and preserves actual rectangle',
    (t) async {
      final api = SelectionApi(document().json());
      await fixture.open(t, api);
      await selectPolygon(t, const [
        Offset(180, 180),
        Offset(580, 180),
        Offset(180, 580),
        Offset(180, 180),
      ]);
      await attachShot(t);
      expect(api.uploads, isEmpty);
      final preview = t.widget<Image>(
        find.byKey(const ValueKey('drawer-image-preview')),
      );
      final image = await decode(t, (preview.image as MemoryImage).bytes);
      final rgba = (await t.runAsync(() => image.toByteData()))!.buffer
          .asUint8List();
      final outside =
          ((image.height - 10) * image.width + image.width - 10) * 4 + 3;
      expect(rgba[outside], 0);
      expect(rgba[(10 * image.width + 10) * 4 + 3], 255);
      image.dispose();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('snapshot drag attaches without moving the selected material', (
    t,
  ) async {
    final api = SelectionApi(document().json());
    final key = await fixture.open(t, api);
    await t.tap(find.byKey(const ValueKey('study-ai-tab')));
    await t.pumpAndSettle();
    await selectPolygon(t, const [
      Offset(180, 180),
      Offset(400, 180),
      Offset(400, 440),
      Offset(180, 440),
      Offset(180, 180),
    ]);
    final before = key.currentState!.document!.cards.first.rect;
    final handle = find.byKey(const ValueKey('study-snapshot-attach'));
    final g = await t.startGesture(t.getCenter(handle));
    await g.moveBy(const Offset(20, 10));
    await settleAsync(t);
    await g.moveTo(t.getCenter(find.byType(TextField).last));
    await t.pump();
    await g.up();
    await settleAsync(t);
    expect(api.uploads, isEmpty);
    expect(find.byKey(const ValueKey('drawer-image-preview')), findsOneWidget);
    expect(key.currentState!.document!.cards.first.rect, before);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets(
    'a follow-up releases the prior selection and leaves course lookup on demand',
    (t) async {
      final api = SelectionApi(document().json())
        ..answerResult = {'state': 'done', 'answer': 'First answer'};
      await fixture.open(t, api);
      await enclose(t, const Rect.fromLTRB(180, 200, 400, 440));
      await send(t, api);
      expect(api.request?['context_scope'], 'selected');
      await settleAsync(t);
      expect((api.request!['drawer']['chips'] as List), isNotEmpty);
      expect(find.byTooltip('移除此资料'), findsNothing);
      expect(find.byKey(const ValueKey('drawer-ambient-focus')), findsOneWidget);
      await t.enterText(
        find.byKey(const ValueKey('drawer-input')),
        'And across the course?',
      );
      api.request = null;
      await send(t, api);
      expect(api.request!['drawer']['chips'], isEmpty);
      expect(api.request!['attachments'], isEmpty);
      expect(api.request!['context_scope'], 'selected');
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'discarding a preview or sending with image permission off never uploads pixels',
    (t) async {
      final api = SelectionApi(document().json());
      await fixture.open(t, api);
      await selectRect(t, const Offset(180, 200), const Offset(400, 440));
      await attachShot(t);
      expect(api.uploads, isEmpty);
      final consent = find.byKey(const ValueKey('drawer-image-consent-0'));
      expect(t.widget<FilterChip>(consent).selected, isFalse);
      await t.enterText(
        find.byKey(const ValueKey('drawer-input')),
        'text only',
      );
      await send(t, api);
      expect(api.uploads, isEmpty);
      expect(api.request!['attachments'], isEmpty);
      await fixture.close(t);
      await fixture.open(t, api);
      await selectRect(t, const Offset(180, 200), const Offset(400, 440));
      await attachShot(t);
      await t.tap(find.byTooltip('移除此资料').first);
      await t.pumpAndSettle();
      await fixture.close(t);
      expect(api.uploads, isEmpty);
    },
  );
}
