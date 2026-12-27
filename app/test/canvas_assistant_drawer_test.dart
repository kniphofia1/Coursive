import 'package:coursive/features/study_canvas/study_ink_cluster.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canvas_assistant_drawer.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_citations.dart' as citations;

void main() {
 testWidgets('drawer ink uses a local preview and opt-in image', (t)async{
   final api=DrawerApi(board().json());
   final state=(await fixture.open(t,api)).currentState!;
   final doc=state.document!;
   final stroke=StudyStroke(id:'new-ink',layer:'main',points:const [
     InkPoint(Offset(80,80),.5),InkPoint(Offset(140,130),.7)
   ],color:0xff000000,width:2);
   doc.addStroke(stroke);
   InkJournal.of(doc).commit([stroke]);
   await show(t);
   await t.tap(find.textContaining(l10n.drawerRecentInk));
   await t.pumpAndSettle();
   expect(find.text(l10n.drawerLasso),findsOneWidget);
   await t.tap(find.text(l10n.drawerConfirmInk));
   await t.runAsync(()async{await Future<void>.delayed(const Duration(milliseconds:150));});
   await t.pumpAndSettle();
   expect(api.request,isNull);
   expect(t.widget<FilterChip>(byKey('drawer-image-consent-0')).selected,isFalse);
   expect(find.text(l10n.drawerHintIntent),findsOneWidget);
   api.answer=r'$$x+2=5$$ 【存疑】';
   await t.tap(byKey('drawer-image-consent-0'));
   await t.pumpAndSettle();
   final fairCopy=find.text(l10n.inkFairCopy);
   await t.ensureVisible(fairCopy);
   await t.pumpAndSettle();
   await t.tap(fairCopy);
   await t.pumpAndSettle();
   expect(api.request!['drawer']['intent'],'transcribe');
   expect(doc.cards.last.text,api.answer);
   expect(doc.cards.last.format,'markdown');
   expect(doc.strokeById(stroke.id),isNotNull);
   await doc.undo();
   await t.pumpAndSettle();
   expect(doc.cards.length,1);
   expect(doc.strokeById(stroke.id),isNotNull);
   await fixture.close(t);
 });

  testWidgets(
    'ambient PDF focus follows the reader page and dismisses for the current position',
    (t) async {
      final doc = StudyDocument()
        ..cards.add(
          StudyCard(
            id: 'book',
            type: 'pdfdoc',
            layer: 'main',
            title: 'Worksheet.pdf',
            source: 'source.pdf',
            path: 'page-1.png',
            page: 1,
            pageCount: 3,
            rect: const Rect.fromLTWH(280, 190, 570, 470),
          ),
        );
      final api = DrawerApi(doc.json());
      final state = (await fixture.open(t, api)).currentState!;
      await t.tap(find.byTooltip(l10n.studyOpenMaterial));
      await t.pumpAndSettle();
      await show(t);
      final focus = byKey('drawer-ambient-focus');
      expect(
        find.descendant(of: focus, matching: find.textContaining('P1')),
        findsOneWidget,
      );
      t.widget<InputChip>(focus).onDeleted!();
      await t.pumpAndSettle();
      expect(focus, findsNothing);
      state.document!.cards.first.page = 2;
      state.document!.changed();
      await t.pumpAndSettle();
      expect(
        find.descendant(of: focus, matching: find.textContaining('P2')),
        findsOneWidget,
      );
      await query(t, '这一页的题目怎么做？');
      await t.pumpAndSettle();
      expect(api.request!['drawer']['ambient_focus']['anchor']['page'], 2);
      expect(api.request!['drawer']['chips'], isEmpty);
      await fixture.close(t);
    },
  );
  testWidgets(
    'resource menu groups card and folder hits, and attaches the selected card',
    (t) async {
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      await show(t);
      await t.enterText(byKey('drawer-input'), '@虚拟');
      await t.pump(const Duration(milliseconds: 220));
      await t.pump();
      expect(find.text(l10n.workspaceCards), findsOneWidget);
      expect(find.text(l10n.workspaceMaterials), findsOneWidget);
      expect(find.text('讲义/虚拟内存.md'), findsOneWidget);
      await t.tap(find.widgetWithText(ListTile, '操作系统 · 虚拟内存'));
      await t.pumpAndSettle();
      await query(t, '展开');
      await t.pumpAndSettle();
      expect(api.request!['drawer']['chips'].single['object_id'], 'notes');
      await fixture.close(t);
    },
  );
  testWidgets(
    'live activities collapse at completion and a receipt undoes the batch',
    (t) async {
      final api = DrawerApi(board().json())
        ..pending = Completer<Map>()
        ..starting = {
          'activities': [
            {'summary': '查看原件', 'status': 'done'},
            {'summary': '制作笔记', 'status': 'running'},
          ],
        };
      await fixture.open(t, api);
      await show(t);
      await query(t, '请制作笔记卡');
      await t.tap(find.text('制作笔记…'));
      await t.pump();
      expect(find.text('查看原件'), findsOneWidget);
      api.proposals.add({
        'id': 'batch',
        'title': '笔记',
        'operations': [],
        'decision': {'state': 'accepted'},
      });
      api.pending!.complete({
        'state': 'done',
        'answer': '已添加笔记卡。',
        'activities': [
          {'summary': '查看原件', 'status': 'done'},
          {'summary': '制作笔记', 'status': 'done'},
        ],
        'canvas_receipt': {
          'task': 'batch',
          'state': 'accepted',
          'added': 1,
          'title': '笔记',
          'card_id': 'notes',
        },
      });
      await t.pumpAndSettle();
      expect(find.text('查看原件'), findsNothing);
      expect(find.text(l10n.workspaceSteps(2)), findsOneWidget);
      await t.tap(find.text(l10n.workspaceUndo));
      await t.pumpAndSettle();
      expect(api.actions, contains('undone'));
      await fixture.close(t);
    },
  );
  testWidgets('quiz undo persists only after the daemon confirms removal', (
    t,
  ) async {
    final api = DrawerApi(board().json())
      ..finished = {
        'quiz': {'quiz_id': 'quiz-1', 'title': '练习一', 'count': 1},
      };
    await fixture.open(t, api);
    await show(t);
    await query(t, '请出一道练习题');
    await t.pumpAndSettle();
    final session = api.request!['conversation_id'];
    Map savedQuiz() =>
        api.conversations[session]!['turns'].single['result']['quiz'] as Map;
    final undo = find.widgetWithText(TextButton, l10n.workspaceUndo);
    Future<void> tapUndo() async {
      await t.ensureVisible(undo);
      await t.tap(undo);
      await t.pumpAndSettle();
    }

    api.quizUndo = (_) async => {'undone': false};
    await tapUndo();
    expect(find.text(l10n.bridgeRetained), findsOneWidget);
    expect(savedQuiz()['undone'], isNot(true));
    expect(undo, findsOneWidget);

    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    api.quizUndo = (_) async => throw StateError('offline');
    await tapUndo();
    expect(find.text(l10n.studyUndoFailure), findsOneWidget);
    expect(find.textContaining('offline'), findsNothing);
    expect(savedQuiz()['undone'], isNot(true));
    expect(undo, findsOneWidget);

    await t.pump(const Duration(seconds: 3));
    await t.pumpAndSettle();
    api.quizUndo = (body) async {
      expect(body, {
        'session_id': session,
        'turn_id': api.request!['turn_id'],
        'quiz_id': 'quiz-1',
      });
      return {'undone': true};
    };
    await tapUndo();
    expect(savedQuiz()['undone'], isTrue);
    expect(find.text(l10n.commonUndone), findsOneWidget);
    expect(undo, findsNothing);
    await fixture.close(t);
    await fixture.open(t, api, resetPreferences: false);
    await show(t);
    expect(find.text(l10n.commonUndone), findsOneWidget);
    expect(undo, findsNothing);
    await fixture.close(t);
  });

  testWidgets('visual recovery enables images and retries the same turn', (
    t,
  ) async {
    final api = DrawerApi(board().json())
      ..finished = {
        'recovery_action': {'type': 'enable_visuals'},
      };
    await fixture.open(t, api);
    await show(t);
    await t.tap(byKey('study-skills'));
    await t.pumpAndSettle();
    await t.tap(byKey('drawer-visuals'));
    await t.pumpAndSettle();
    await query(t, '扫描页里写了什么？');
    await t.pumpAndSettle();
    final id = api.request!['turn_id'];
    expect(api.request!['drawer']['allow_visuals'], isFalse);
    api.finished = {
      'recovery_action': {'type': 'configure_vision'},
    };
    await t.tap(find.text(l10n.workspaceEnableRetry));
    await t.pumpAndSettle();
    expect(api.request!['drawer']['allow_visuals'], isTrue);
    expect(api.request!['turn_id'], id);
    expect(find.text(l10n.workspaceConfigureVision), findsOneWidget);
    await fixture.close(t);
  });
  testWidgets(
    'streaming across 400 characters and drawer reflow preserve reading position',
    (t) async {
      final api = DrawerApi(board().json())
        ..answer =
            'Previous answer with text wrapping across the drawer. ' * 100;
      await fixture.open(t, api);
      await show(t);
      await query(t, 'Previous question');
      await t.pumpAndSettle();
      api.pending = Completer<Map>();
      await query(t, 'Anchored question');
      final question = byKey("drawer-turn-${api.request!['turn_id']}");
      final position = Scrollable.of(t.element(question)).position;
      Future<void> partial(int length) async {
        api.pending!.complete({
          'id': 'job',
          'state': 'running',
          'partial_answer': 'w' * length,
        });
        api.pending = Completer<Map>();
        await t.pump(const Duration(milliseconds: 180));
        await t.pump(const Duration(milliseconds: 180));
        await t.pump();
      }

      await partial(399);
      final extent = position.maxScrollExtent;
      await partial(400);
      expect((position.maxScrollExtent - extent).abs(), lessThan(40));
      final y = t.getTopLeft(question).dy;
      await t.drag(byKey('drawer-resize-handle'), const Offset(-100, 0));
      await t.pump();
      expect(t.getTopLeft(question).dy, closeTo(y, 2));
      api.pending!.complete({
        'id': 'job',
        'state': 'done',
        'answer': 'Finished',
      });
      await t.pumpAndSettle();
      await fixture.close(t);
    },
  );

  testWidgets('Enter sends a non-composing drawer question', (t) async {
    final api = DrawerApi(board().json());
    await fixture.open(t, api);
    await show(t);
    await t.enterText(byKey('drawer-input'), 'Keyboard question');
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(api.request?['question'], 'Keyboard question');
    await fixture.close(t);
  });

  testWidgets('single teaching block pin inherits state, deduplicates and undoes once', (t) async {
    final api = DrawerApi(citations.canvas().json())
      ..evidence = [citations.evidence('e1', 'far', end: 4, quote: 'Far ')]
      ..answer = '```ui:steps\ntitle: Lesson\n1. Start | detail [[e:e1]]\n```\n```ui:actions\n- ask: more\n```';
    final key = await fixture.open(t, api);
    await show(t);
    await query(t, 'Explain');
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ActionChip, 'more'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(byKey('drawer-input')).controller!.text, 'more');
    expect(api.request?['question'], 'Explain');
    await t.tap(find.text('Start', findRichText: true).last);
    await t.pumpAndSettle();
    final doc = key.currentState!.document!;
    final before = doc.camera;
    await t.tap(find.text('[1]').first);
    await t.pumpAndSettle();
    expect(doc.camera, isNot(before));
    for (var i = 0; i < 2; i++) {
      await t.tap(find.byTooltip(l10n.fabricPin));
      await t.pumpAndSettle();
    }
    final pinned = doc.cards.where((c) => c.pinnedAnswer).single;
    expect(pinned.text, startsWith('# Lesson\n\n```ui:steps'));
    expect(pinned.text, isNot(contains('actions')));
    expect(pinned.text, isNot(contains('[[e:')));
    expect(pinned.responses.values, contains('1'));
    final mounted = byKey('study-card/${pinned.id}');
    expect(find.descendant(of: mounted, matching: find.text('Lesson', findRichText: true)), findsOneWidget);
    expect(find.descendant(of: mounted, matching: find.text(l10n.fabricSteps)), findsOneWidget);
    expect(pinned.sources.single.objectId, 'far');
    expect(pinned.sources.single.quote, 'Far ');
    expect(api.signals.single['kind'], 'answer_pasted');
    expect(api.signals.single['source_id'],matches(RegExp(r'#[a-f0-9]{16}$')));
    await doc.undo();
    await t.pumpAndSettle();
    expect(doc.cards.where((c) => c.pinnedAnswer), isEmpty);
    await fixture.close(t);
  });
  testWidgets('a long sectioned explanation can be pasted as one note', (
    t,
  ) async {
    final api = DrawerApi(board().json())
      ..answer = '## A\n${'explain ' * 280}\n## B\nMore.';
    final key = await fixture.open(t, api);
    await show(t);
    await query(t, 'Explain');
    await t.pumpAndSettle();
    final scrollBtn = byKey('drawer-scroll-bottom');
    if (scrollBtn.evaluate().isNotEmpty) {
      await t.tap(scrollBtn);
      await t.pumpAndSettle();
    }
    await t.ensureVisible(find.byTooltip('贴到画布'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('贴到画布'));
    await t.pumpAndSettle();
    expect(api.proposals, isEmpty);
    expect(
      key.currentState!.document!.cards.where((c) => c.pinnedAnswer),
      hasLength(1),
    );
    await fixture.close(t);
  });
  testWidgets(
    'drawer overlays the unchanged viewport and keeps pinned paper interactive',
    (t) async {
      const fontPath = String.fromEnvironment('COURSIVE_SCREENSHOT_FONT');
      if (fontPath.isNotEmpty) {
        await t.runAsync(() async {
          final text = ByteData.sublistView(await File(fontPath).readAsBytes());
          for (final family in ['Roboto', 'HarmonyOS Sans SC', 'Ahem']) {
            await (FontLoader(family)..addFont(Future.value(text))).load();
          }
          await (FontLoader('MaterialIcons')
                ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
              .load();
        });
      }
      final capture = GlobalKey(), api = DrawerApi(board().json());
      SharedPreferences.setMockInitialValues({
        'study.viewport.v1:lec:fixture': jsonEncode({'x': 0, 'y': 0, 'z': 1}),
      });
      final key = await fixture.open(
        t,
        api,
        capture: capture,
        resetPreferences: false,
      );
      final doc = key.currentState!.document!;
      final paper = byKey('study-input'),
          rect = t.getRect(paper),
          camera = doc.camera,
          zoom = doc.zoom;
      final prefs = await SharedPreferences.getInstance();
      final before = {
        for (final k in prefs.getKeys().where(
          (k) => k.contains('study.viewport.v1'),
        ))
          k: prefs.get(k),
      };
      await show(t);
      expect(t.getSize(byKey('canvas-drawer')).width, 420);
      expect(t.getRect(paper), rect);
      await t.tapAt(const Offset(760, 540));
      await t.pumpAndSettle();
      expect(byKey('canvas-drawer'), findsNothing);
      await show(t);
      await t.tap(byKey('drawer-more'));
      await t.pumpAndSettle();
      await t.tap(find.text('钉住抽屉'));
      await t.pumpAndSettle();
      await t.tapAt(const Offset(760, 540));
      await t.pumpAndSettle();
      expect(byKey('canvas-drawer'), findsOneWidget);
      await t.tap(byKey('study-tool-pen'));
      await t.pumpAndSettle();
      await t.dragFrom(
        const Offset(300, 680),
        const Offset(110, 18),
        kind: ui.PointerDeviceKind.stylus,
      );
      await t.pumpAndSettle();
      expect(doc.strokes, isNotEmpty);
      expect((t.getRect(paper), doc.camera, doc.zoom), (rect, camera, zoom));
      final after = {
        for (final k in prefs.getKeys().where(
          (k) => k.contains('study.viewport.v1'),
        ))
          k: prefs.get(k),
      };
      expect(after, before);
      await addFile(t);
      await query(t, '页表有什么作用？');
      await t.pumpAndSettle();
      expect(api.request!['drawer']['chips'].single['path'], '讲义/虚拟内存.md');
      const output = String.fromEnvironment('COURSIVE_DRAWER_SCREENSHOT');
      if (output.isNotEmpty) {
        await t.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: 1);
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(output).writeAsBytes(png!.buffer.asUint8List());
          image.dispose();
        });
      }
      t.view.physicalSize = const Size(350, 760);
      await t.pumpAndSettle();
      expect(t.getSize(byKey('canvas-drawer')).width, 350);
      expect(t.takeException(), isNull);
      await fixture.close(t);
    },
  );
  testWidgets(
    'turn chips survive rejection, archive on admission, and do not leak into the next question',
    (t) async {
      final api = DrawerApi(board().json());
      final key = await fixture.open(t, api);
      await show(t);
      expect(api.reads, isEmpty);
      await addFile(t);
      api.reject = true;
      await query(t, '先解释这个文件');
      await t.pumpAndSettle();
      expect(find.byType(InputChip), findsOneWidget);
      expect(
        t.widget<TextField>(byKey('drawer-input')).controller!.text,
        '先解释这个文件',
      );
      api.reject = false;
      api.pending = Completer();
      await query(t, '先解释这个文件');
      expect(find.byType(InputChip), findsNothing);
      expect(api.request!['drawer']['chips'], hasLength(1));
      await addFile(t);
      expect(find.byType(InputChip), findsOneWidget);
      api.pending!.complete({
        'id': 'job',
        'state': 'done',
        'answer': api.answer,
      });
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('移除此资料'));
      await t.pumpAndSettle();
      api.pending = null;
      await query(t, '另一件事');
      await t.pumpAndSettle();
      final turns = api.conversations.values.single['turns'] as List;
      expect(turns.last['chips'], isEmpty);
      expect(turns[turns.length - 2]['chips'], hasLength(1));
      expect(api.request!['drawer']['chips'], isEmpty);
      expect(api.signals, isEmpty);
      expect(
        key.currentState!.document!.cards.where(
          (c) => c.type == 'conversation',
        ),
        isEmpty,
      );
      await t.tap(find.byTooltip('贴到画布').last);
      await t.pumpAndSettle();
      final card = key.currentState!.document!.cards.last;
      expect(
        (card.type, card.text, card.documentId),
        ('text', api.answer, turns.last['id']),
      );
      expect(api.signals.single['kind'], 'answer_pasted');
      await t.tap(find.byTooltip('贴到画布').last);
      await t.pumpAndSettle();
      expect(api.signals, hasLength(1));
      expect(
        key.currentState!.document!.cards.where((c) => c.pinnedAnswer),
        hasLength(1),
      );
      await fixture.close(t);
    },
  );
  testWidgets(
    'a drawer citation locates a remote source and a pasted answer keeps its exact anchor',
    (t) async {
      final api = DrawerApi(citations.canvas().json())
        ..answer = '第一句 [[e:e1]]'
        ..evidence = [citations.evidence('e1', 'far', end: 4, quote: 'Far ')];
      final key = await fixture.open(t, api);
      final doc = key.currentState!.document!;
      final frame = find.byKey(const ValueKey('study-card/text'));
      final selectable = t.widget<SelectableText>(
        find.descendant(of: frame, matching: find.byType(SelectableText)).first,
      );
      selectable.onSelectionChanged!(
        const TextSelection(baseOffset: 0, extentOffset: 4),
        SelectionChangedCause.drag,
      );
      await t.tap(byKey('study-ai-tab'));
      await t.pumpAndSettle();
      await query(t, '解释这个词');
      await t.pumpAndSettle();
      expect(api.request!['drawer']['chips'].single['object_id'], 'text');
      final camera = doc.camera;
      await t.tap(find.widgetWithText(ActionChip, 'Card far'));
      await t.pumpAndSettle();
      expect(doc.camera, isNot(camera));
      final center =
          doc.cards.firstWhere((c) => c.id == 'far').rect.center * doc.zoom +
          doc.camera;
      expect(center.dx, greaterThan(0));
      expect(center.dx, lessThan(t.getRect(byKey('canvas-drawer')).left));
      expect(center.dy, inInclusiveRange(0.0, 1100.0));
      expect(doc.canUndo, isFalse);
      await t.tap(find.byTooltip('贴到画布'));
      await t.pumpAndSettle();
      final card = doc.cards.singleWhere((c) => c.pinnedAnswer);
      expect(card.sources.map((a) => a.objectId), ['text', 'far']);
      expect(card.text, '第一句 ');
      expect(card.rect.left, greaterThan(doc.cards.first.rect.right));
      expect(api.signals.single['card_id'], card.id);
      await fixture.close(t);
    },
  );
  testWidgets(
    'multi-card answers are staged, accepted by the learner and undone as one batch',
    (t) async {
      final api = DrawerApi(board().json())
        ..keepIntent = 'cards'
        ..answer = '## 页表\n${'长' * 305}\n## 缺页\n内核读取缺失页。\n## 总结\n再检查一次。';
      final key = await fixture.open(t, api);
      await show(t);
      await query(t, '用两张卡片整理');
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('预览待确认草稿'));
      await t.pumpAndSettle();
      final parts = api.proposals.single['operations'] as List;
      expect(parts.map((p) => p['height']), [850, 260, 260]);
      for (var i = 1; i < parts.length; i++) {
        expect(parts[i]['x'], parts.first['x']);
        expect(
          parts[i]['y'],
          greaterThan(parts[i - 1]['y'] + parts[i - 1]['height']),
        );
      }
      expect(api.signals, isEmpty);
      expect(key.currentState!.document!.cards, hasLength(1));
      await t.tap(byKey('study-tool-pen'));
      await t.pumpAndSettle();
      final start = t.getCenter(find.text('全部接受'));
      final stylus = await t.startGesture(
        start,
        kind: ui.PointerDeviceKind.stylus,
      );
      await stylus.moveBy(const Offset(3, 1));
      await stylus.up();
      expect(key.currentState!.document!.strokes, isEmpty);
      await t.pumpAndSettle();
      expect(api.actions, ['accepted']);
      expect(api.signals.single['kind'], 'proposal_accepted');
      expect(api.signals.single['source_id'], api.proposals.single['id']);
      await t.tap(find.byTooltip('撤销').first);
      await t.pumpAndSettle();
      expect(api.actions, ['accepted', 'undone']);
      expect(api.signals, hasLength(1));
      await fixture.close(t);
    },
  );
  testWidgets(
    'an explicit correction uses the learner question and requested scope',
    (t) async {
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      await show(t);
      await query(t, '今后请先给数学定义。');
      await t.pumpAndSettle();
      expect(api.signals, isEmpty);
      await t.tap(find.byTooltip('记住这条纠正'));
      await t.pumpAndSettle();
      await t.tap(find.text('记住这条纠正 · 仅此画布'));
      await t.pumpAndSettle();
      expect(api.signals.single['kind'], 'explicit_correction');
      expect(api.signals.single['scope'], 'canvas');
      expect(api.signals.single['summary'], '今后请先给数学定义。');
      await fixture.close(t);
    },
  );
  testWidgets('an error leaves a new composer draft unscoped', (t) async {
    final api = DrawerApi(board().json());
    await fixture.open(t, api);
    await show(t);
    await addFile(t);
    api.pending = Completer();
    await query(t, 'Question about the file');
    expect(find.byType(InputChip), findsNothing);
    await t.enterText(byKey('drawer-input'), 'Independent question');
    api.pending!.complete({'id': 'job', 'state': 'error', 'error': 'offline'});
    await t.pumpAndSettle();
    expect(find.byType(InputChip), findsNothing);
    api.pending = null;
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    expect(api.request!['question'], 'Independent question');
    expect(api.request!['drawer']['chips'], isEmpty);
    await fixture.close(t);
  });

  testWidgets(
    'a restored job keeps control if another question is typed while loading',
    (t) async {
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      await show(t);
      await query(t, '原来的问题');
      await t.pumpAndSettle();
      final session = api.request!['conversation_id'] as String;
      await fixture.close(t);
      final turn = api.conversations[session]!['turns'].single as Map;
      turn['state'] = 'running';
      turn['result'] = {'run_id': 'saved-job'};
      api.restoring = Completer<List<String>>();
      api.pending = Completer<Map>();
      await fixture.open(t, api);
      await show(t);
      await t.enterText(byKey('drawer-input'), '下一轮的问题');
      await t.pump();
      await t.tap(find.byTooltip('发送问题'));
      await t.pump();
      api.restoring!.complete([session]);
      await t.pump();
      expect(find.byTooltip('停止'), findsOneWidget);
      api.pending!.complete({
        'id': 'saved-job',
        'state': 'done',
        'answer': '恢复后的回答',
      });
      await t.pumpAndSettle();
      expect(api.conversations[session]!['turns'].single['answer'], '恢复后的回答');
      expect(
        t.widget<TextField>(byKey('drawer-input')).controller!.text,
        '下一轮的问题',
      );
      await fixture.close(t);
    },
  );
  testWidgets(
    'historical aside is read-only and continuation leaves the original sidecar intact',
    (t) async {
      final boardDoc = board()
        ..cards.add(
          StudyCard(
            id: 'archive',
            type: 'conversation',
            layer: 'main',
            conversationId: 'old',
            rect: const Rect.fromLTWH(600, 300, 410, 230),
            generation: 'markdown-aside',
            title: '旧旁问',
            sources: [
              StudyAnchor(
                id: 'source',
                objectId: 'notes',
                kind: 'text',
                start: 0,
                end: 3,
                quote: '虚拟页',
              ),
            ],
          ),
        );
      final api = DrawerApi(boardDoc.json());
      api.conversations['old'] = {
        'id': 'old',
        'revision': 3,
        'draft': '未发出的旧草稿',
        'turns': [
          {
            'id': 'old-turn',
            'question': '原来的问题',
            'answer': '原来的答案',
            'state': 'done',
          },
        ],
      };
      final before = jsonEncode(api.conversations['old']);
      await fixture.open(t, api);
      final old = byKey('study-card/archive');
      expect(
        find.descendant(of: old, matching: find.byType(TextField)),
        findsNothing,
      );
      expect(
        find.descendant(of: old, matching: find.text('未发出的旧草稿')),
        findsOneWidget,
      );
      await t.tap(find.text('在右侧小 C 继续'));
      await t.pumpAndSettle();
      expect(
        find.descendant(
          of: byKey('canvas-drawer'),
          matching: find.text('原来的问题'),
        ),
        findsOneWidget,
      );
      expect(
        t.widget<TextField>(byKey('drawer-input')).controller!.text,
        '未发出的旧草稿',
      );
      await query(t, '继续解释');
      await t.pumpAndSettle();
      expect(api.request!['continued_turn_ids'], hasLength(1));
      expect(api.request!['drawer']['chips'].single['quote'], '虚拟页');
      expect(jsonEncode(api.conversations['old']), before);
      await fixture.close(t);
    },
  );
  testWidgets(
    'draft writes survive fullscreen, disposal and a switch to another session',
    (t) async {
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      await show(t);
      await t.enterText(byKey('drawer-input'), 'debounced');
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      final session = api.conversations.keys.single;
      expect(api.conversations[session]!['draft'], 'debounced');
      await t.enterText(byKey('drawer-input'), 'before fullscreen');
      await fixture.open(t, api, fullscreen: true);
      expect(byKey('drawer-input'), findsNothing);
      expect(api.conversations[session]!['draft'], 'before fullscreen');
      api.responses['${api.canvasPath('other')}/document'] = board()
          .json();
      await fixture.open(t, api, notebookId: 'other');
      await show(t);
      expect(
        t.widget<TextField>(byKey('drawer-input')).controller!.text,
        isEmpty,
      );
      await t.enterText(byKey('drawer-input'), 'another notebook');
      await fixture.open(t, api);
      await show(t);
      expect(
        t.widget<TextField>(byKey('drawer-input')).controller!.text,
        'before fullscreen',
      );
      expect(
        api.conversations.values.map((c) => c['draft']),
        contains('another notebook'),
      );
      await fixture.close(t);
    },
  );

  testWidgets(
    'narrow citation reveals the target and a pinned drawer leaves a visible margin',
    (t) async {
      for (final pin in [true, false]) {
        final api = DrawerApi(citations.canvas().json())
          ..answer = '[[e:e1]]'
          ..evidence = [citations.evidence('e1', 'far', end: 4, quote: 'Far ')];
        final key = await fixture.open(t, api);
        t.view.physicalSize = const Size(600, 760);
        await t.pumpAndSettle();
        await show(t);
        if (pin) {
          await t.tap(byKey('drawer-more'));
      await t.pumpAndSettle();
      await t.tap(find.text('钉住抽屉'));
          await t.pumpAndSettle();
        }
        await query(t, 'source');
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(ActionChip, 'Card far'));
        await t.pumpAndSettle();
        final d = key.currentState!.document!;
        final center =
            d.cards.firstWhere((c) => c.id == 'far').rect.center * d.zoom +
            d.camera;
        expect(byKey('canvas-drawer'), pin ? findsOneWidget : findsNothing);
        final edge = pin ? t.getRect(byKey('canvas-drawer')).left : 600.0;
        expect(center.dx, inInclusiveRange(0.0, edge));
        expect(center.dy, inInclusiveRange(0.0, 760.0));
        await fixture.close(t);
      }
    },
  );

  testWidgets(
    'drawer rechecks file ranges and distinguishes missing and stale originals',
    (t) async {
      final api = DrawerApi(board().json())
        ..answer = '[[e:e1]]'
        ..evidence = [
          {
            'id': 'e1',
            'source_id': 'file-fixture',
            'kind': 'exact_text',
            'status': 'verified',
            'label': 'long.md',
            'anchor': {
              'id': 'file-fixture',
              'kind': 'text',
              'original_path': 'long.md',
              'start': 20,
              'end': 6530,
              'fingerprint': 'hash',
            },
          },
        ];
      await fixture.open(t, api);
      await show(t);
      await query(t, 'file');
      await t.pumpAndSettle();
      final link = find.widgetWithText(ActionChip, 'long.md');
      await t.tap(link);
      await t.pumpAndSettle();
      expect(api.verifiedEnd, 6530);
      expect(find.text('verified preview'), findsOneWidget);
      await t.tap(find.text('关闭'));
      await t.pumpAndSettle();
      for (final code in [412, 404]) {
        api.fileError = code;
        await t.tap(link);
        await t.pumpAndSettle();
        expect(
          find.textContaining(code == 412 ? '来源已失效' : '来源已移除'),
          findsOneWidget,
        );
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
      }
      await fixture.close(t);
    },
  );

  testWidgets(
    'drawer timestamp seeks and a changed PDF page does not navigate',
    (t) async {
      final d = citations.canvas()
        ..cards.addAll([
          StudyCard(
            id: 'video',
            type: 'lecture',
            layer: 'main',
            rect: const Rect.fromLTWH(1200, 150, 480, 300),
            title: 'lecture',
          ),
          StudyCard(
            id: 'pdf',
            type: 'pdfdoc',
            layer: 'main',
            rect: const Rect.fromLTWH(1700, 150, 360, 450),
            title: 'pdf',
            source: 'deck.pdf',
            page: 1,
            pageCount: 2,
            text: 'first',
          ),
        ]);
      final player = fixture.FixturePlayer();
      final api = DrawerApi(d.json())
        ..answer = '来源 [[e:e1]] [[e:e2]]'
        ..evidence = [
          {
            'id': 'e1',
            'source_id': 'lecture-video',
            'label': 'recording',
            'kind': 'timestamped_transcript',
            'status': 'verified',
            'anchor': {
              'id': 'lecture-video',
              'canvasId': 'lec:fixture',
              'objectId': 'video',
              'kind': 'video',
              'time_start_ms': 512000,
              'time_end_ms': 515000,
            },
          },
          citations.evidence('e2', 'pdf', anchor: {'kind': 'pdf', 'page': 2}),
        ];
      final key = await fixture.open(t, api, player: player);
      await show(t);
      await query(t, 'sources');
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ActionChip, 'recording'));
      await t.pumpAndSettle();
      expect(player.seekedMs, 512000);
      expect(player.pausedAfterCitation, isTrue);
      final camera = key.currentState!.document!.camera;
      api.pageText = 'current original has changed';
      await t.tap(find.widgetWithText(ActionChip, 'Card pdf'));
      await t.pumpAndSettle();
      expect(api.pageReads, greaterThan(0));
      expect(find.textContaining('来源已失效'), findsOneWidget);
      expect(key.currentState!.document!.camera, camera);
      await fixture.close(t);
    },
  );

  testWidgets(
    'collapsing a streaming drawer and switching canvas isolate the pending result',
    (t) async {
      final api = DrawerApi(board().json())..pending = Completer<Map>();
      await fixture.open(t, api);
      await show(t);
      await query(t, 'old question');
      final old = api.request!['conversation_id'];
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(byKey('canvas-drawer'), findsNothing);
      api.responses['${api.canvasPath('different')}/document'] = board()
          .json();
      await fixture.open(t, api, notebookId: 'different');
      await show(t);
      api.pending!.complete({
        'id': 'job',
        'state': 'done',
        'answer': 'old answer',
      });
      await t.pumpAndSettle();
      expect(find.text('old answer'), findsNothing);
      expect(
        api.conversations[old]!['turns'].single['question'],
        'old question',
      );
      await fixture.close(t);
    },
  );

  testWidgets(
    'Tab, Enter and Escape open the drawer, send a question and dismiss it',
    (t) async {
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      bool focusedWithin(Finder finder) {
        final target = finder.evaluate().single;
        final focus = FocusManager.instance.primaryFocus?.context;
        if (focus == null) return false;
        var found = focus == target;
        focus.visitAncestorElements((element) {
          if (element == target) found = true;
          return !found;
        });
        return found;
      }

      Future<void> tabTo(Finder finder) async {
        for (var i = 0; i < 120 && !focusedWithin(finder); i++) {
          await t.sendKeyEvent(LogicalKeyboardKey.tab);
          await t.pump();
        }
        expect(focusedWithin(finder), isTrue);
      }

      await tabTo(byKey('drawer-capsule'));
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      await tabTo(byKey('drawer-input'));
      t.testTextInput.enterText('keyboard question');
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump(const Duration(milliseconds: 400));
      await t.pumpAndSettle();
      expect(api.request?['question'], 'keyboard question');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(byKey('canvas-drawer'), findsNothing);
      await fixture.close(t);
    },
  );

  testWidgets(
    'passage chip shows selected quote in composer and bubble, and restores on turn error',
    (t) async {
      final api = DrawerApi(citations.canvas().json());
      await fixture.open(t, api);
      final frame = find.byKey(const ValueKey('study-card/text'));
      final selectable = t.widget<SelectableText>(
        find.descendant(of: frame, matching: find.byType(SelectableText)).first,
      );
      selectable.onSelectionChanged!(
        const TextSelection(baseOffset: 0, extentOffset: 4),
        SelectionChangedCause.drag,
      );
      await t.tap(byKey('study-ai-tab'));
      await t.pumpAndSettle();
      expect(find.byType(InputChip), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(InputChip),
          matching: find.textContaining('“'),
        ),
        findsOneWidget,
      );
      api.pending = Completer<Map>();
      await query(t, '给我讲讲');
      api.pending!.complete({
        'id': 'job',
        'state': 'error',
        'error': 'auth expired',
      });
      await t.pumpAndSettle();
      // User bubble keeps the quoted passage snippet.
      expect(
        find.descendant(
          of: byKey('canvas-drawer'),
          matching: find.textContaining('“'),
        ),
        findsAtLeastNWidgets(2),
      );
      // Failed turn restores the passage chip so the learner can retry directly.
      expect(find.byType(InputChip), findsOneWidget);
      api.pending = null;
      await query(t, '再讲一遍');
      await t.pumpAndSettle();
      final sentChip = api.request!['drawer']['chips'].single as Map;
      expect(sentChip['object_id'], 'text');
      expect((sentChip['quote'] as String).trim(), isNotEmpty);
      await t.tap(find.byTooltip('贴到画布'));
      await t.pumpAndSettle();
      final pinned = find.byTooltip('返回原文');
      expect(pinned, findsOneWidget);
      await t.tap(pinned);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await fixture.close(t);
    },
  );

  testWidgets(
    'drawer supports SelectionArea, IME-safe Enter, live streaming, thinking toggle, regenerate, resize and new chat',
    (t) async {
      final api = DrawerApi(citations.canvas().json());
      await fixture.open(t, api);
      await show(t);

      // 1. SelectionArea is present inside the drawer
      expect(
        find.descendant(
          of: byKey('canvas-drawer'),
          matching: find.byType(SelectionArea),
        ),
        findsOneWidget,
      );

      // 2. IME composing Enter does NOT send
      final inputField = t.widget<TextField>(byKey('drawer-input'));
      await t.tap(byKey('drawer-input'));
      await t.pump();
      inputField.controller!.value = const TextEditingValue(
        text: 'nihao',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      );
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump(const Duration(milliseconds: 200));
      expect(api.request, isNull);
      inputField.controller!.clear();

      // 3. Live streaming partial_answer + generating indicator + collapsible thinking
      api.pending = Completer<Map>();
      await query(t, '讲讲这个概念');
      expect(api.request, isNotNull);
      final firstTurnId = api.request!['turn_id'] as String;
      api.pending!.complete({
        'id': 'job',
        'state': 'running',
        'answer': '',
        'partial_answer': '流式第一段内容',
        'thinking': '先思考定义和直觉',
        'thinking_ms': 2400,
      });
      api.pending = Completer<Map>();
      await t.pump(const Duration(milliseconds: 160));
      expect(
        find.textContaining('流式第一段内容', findRichText: true),
        findsOneWidget,
      );
      expect(byKey('drawer-generating'), findsOneWidget);
      expect(byKey('drawer-thinking-$firstTurnId'), findsOneWidget);
      expect(find.text('先思考定义和直觉'), findsNothing);
      await t.tap(byKey('drawer-thinking-$firstTurnId'));
      await t.pump();
      expect(find.text('先思考定义和直觉'), findsOneWidget);

      // Complete streaming with a long response and verify it does NOT hijack scroll to bottom
      final longAnswer = [
        '## 开头标题',
        for (var i = 1; i <= 35; i++) '这是第 $i 段用于验证不强拽滚动条的回答正文。',
      ].join('\n\n');
      api.pending!.complete({
        'id': 'job',
        'state': 'done',
        'answer': longAnswer,
        'thinking': '先思考定义和直觉',
        'thinking_ms': 2400,
      });
      await t.pumpAndSettle();
      expect(byKey('drawer-generating'), findsNothing);
      expect(byKey('drawer-scroll-bottom'), findsOneWidget);
      expect(find.textContaining('开头标题', findRichText: true), findsOneWidget);

      // 4. Tap scroll-to-bottom button, then regenerate
      await t.tap(byKey('drawer-scroll-bottom'));
      await t.pumpAndSettle();
      api.pending = null;
      api.answer = '重新生成后的精简回答';
      await t.ensureVisible(byKey('drawer-regenerate-$firstTurnId'));
      await t.pumpAndSettle();
      await t.tap(byKey('drawer-regenerate-$firstTurnId'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      expect(api.request!['question'], '讲讲这个概念');
      expect(
        find.textContaining('重新生成后的精简回答', findRichText: true),
        findsOneWidget,
      );

      // 5. Drag left edge handle to resize drawer wider
      final beforeWidth = t.getSize(byKey('canvas-drawer')).width;
      await t.drag(byKey('drawer-resize-handle'), const Offset(-100, 0));
      await t.pumpAndSettle();
      expect(t.getSize(byKey('canvas-drawer')).width, greaterThan(beforeWidth));

      // 6. New chat clears conversation after confirmation
      await t.tap(byKey('drawer-new-chat'));
      await t.pumpAndSettle();
      await t.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, '开启新对话'),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('重新生成后的精简回答', findRichText: true),
        findsNothing,
      );
      await query(t, 'fresh independent question');
      await t.pumpAndSettle();
      final fresh = api.conversations[api.request!['conversation_id']]!;
      expect(fresh['turns'].single['question'], 'fresh independent question');
      expect(fresh['inactiveTurns'] ?? [], isEmpty);
      expect(fresh['turnOrder'], hasLength(1));
      expect(find.text('2/2'), findsNothing);
      expect(
        api.conversations.values.any(
          (c) =>
              c['turns'].any((v) => v['id'] == firstTurnId) ||
              (c['inactiveTurns'] ?? []).any((v) => v['id'] == firstTurnId),
        ),
        isTrue,
      );
      await fixture.close(t);
    },
  );
}
