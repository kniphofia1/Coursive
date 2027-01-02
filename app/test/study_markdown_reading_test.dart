import 'dart:async';

import 'package:coursive/core/locator.dart' show Locator;

import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show LinkTextSpan;

import 'package:coursive/features/study_canvas/model/markdown_passage_locator.dart';
import 'package:coursive/features/study_canvas/model/study_document.dart';
import 'package:coursive/features/study_canvas/study_drawer_view.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/md_reader.dart';
import 'package:coursive/widgets/toast.dart';
import 'package:coursive/widgets/ui_fabric/components/plot.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_pdf.dart' as pdf;

const line = 'process and process';
StudyCard imported([String source = 'assets/source.MARKDOWN']) => StudyCard(
  id: 'md',
  type: 'text',
  layer: 'main',
  source: source,
  title: '复习资料',
  rect: const Rect.fromLTWH(240, 200, 530, 400),
  text: '# CPU\n\n**process** and process\n\n${List.filled(18, '阅读下一段').join('\n\n')}',
);

Future<void> selectWord(WidgetTester t, int from, int to) => selectRange(
  t,
  t.renderObject<RenderParagraph>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line).first),
  from,
  to,
);

Future<void> selectRange(
  WidgetTester t,
  RenderParagraph paragraph,
  int from,
  int to, {
  ui.PointerDeviceKind kind = ui.PointerDeviceKind.mouse,
}) async {
  final rect = paragraph.getBoxesForSelection(TextSelection(baseOffset: from, extentOffset: to));
  final start = paragraph.localToGlobal(rect.first.toRect().centerLeft + const Offset(.2, 0));
  final end = paragraph.localToGlobal(rect.last.toRect().centerRight - const Offset(.2, 0));
  final pointer = await t.startGesture(start, kind: kind);
  await pointer.moveTo(Offset.lerp(start, end, .5)!);
  await t.pump();
  await pointer.moveTo(end);
  await pointer.up();
  await t.pumpAndSettle();
}

class _ReadingApi extends fixture.FixtureApi {
  _ReadingApi(super.doc);
  final records = <String, Map>{};
  @override
  Future<Map?> studyReadingPosition(String board, String material) async => records['$board/$material'];
  @override
  Future<void> saveStudyReadingPosition(String board, String material, Map mark) async {
    records['$board/$material'] = Map.of(mark);
  }
}

class _AsideApi extends fixture.FixtureApi {
  _AsideApi(super.doc);
  String? answer;

  @override
  Future<dynamic> studyContext(String id, Map<String, dynamic> query) async {
    final result = await super.studyContext(id, query) as Map;
    if ((query['objects'] as List?)?.contains('md') == true) {
      (result['sources'] as List).single['anchor'] = {'objectId': 'md'};
    }
    return result;
  }

  @override
  Future<dynamic> canvasRun(String id) async => {
    'state': 'done',
    'answer': answer ?? '旁问回答：${request!['question']}',
    'context_key': 'test',
    'schema_version': 2,
    'evidence': <dynamic>[],
  };
}

class _NotebookAsideApi extends _AsideApi {
  _NotebookAsideApi(super.doc);
  static const id = '0123456789abcdef0123456789abcdef';
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      path == '${canvasPath(id)}/document' ? doc : super.get(path, query);
  @override
  Future<dynamic> put(String path, Object body) async {
    if (path == '${canvasPath(id)}/document') return saveStudyCanvas(id, (body as Map).cast());
    return super.put(path, body);
  }
}

class _PendingAsideApi extends _AsideApi {
  _PendingAsideApi(super.doc);
  final reply = Completer<Map>();
  int polls = 0, cancellations = 0;
  @override
  Future<dynamic> canvasRun(String id) {
    polls++;
    return reply.future;
  }

  @override
  Future<dynamic> cancelCanvasRun(String id) async {
    cancellations++;
    return {};
  }
}

class _LinkedHandoutApi extends fixture.FixtureApi {
  _LinkedHandoutApi(super.doc, this.body);
  String body;

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path != '/api/notes/handout') return super.get(path, query);
    return {'body': body, 'title': '已重命名的讲义', 'course_id': 'test-course', 'id': 'handout'};
  }

  @override
  Future<dynamic> put(String path, Object value) async {
    final update = value as Map;
    expect(path, '/api/notes');
    expect(update['base_body'], body);
    expect(update['base_title'], '已重命名的讲义');
    expect(update['title'], '已重命名的讲义');
    body = (update['body'] as String).replaceFirst(RegExp(r'^\n+'), '');
    return {...update, 'body': body};
  }
}

Finder annotationInput() => find.descendant(of: find.byType(TextFormField), matching: find.byType(TextField));
void main() {
  testWidgets('focused ink follows the paper beyond the card viewport and read mode still selects', (t) async {
    final source = imported()..text += '\n\n${'Long paragraph.\n\n' * 120}';
    final key = await fixture.open(t, _ReadingApi((sheet()..cards.add(source)).json()));
    final d = key.currentState!.document!;
    Finder control(String id) => find.byKey(ValueKey(id));
    Future<void> tap(Finder f) => t.tap(f).then((_) => t.pumpAndSettle());
    await tap(find.byTooltip('展开阅读或播放').first);
    final at = t.getCenter(find.byType(MarkdownReader));
    await t.dragFrom(at, const Offset(0, -2800));
    await t.pumpAndSettle();
    await tap(control('study-tool-pen'));
    await t.dragFrom(at, const Offset(50, 0), kind: ui.PointerDeviceKind.mouse);
    await t.pump();
    final stroke = d.strokes.single;
    expect((stroke.anchor, stroke.space), ('md', InkSpace.markdown));
    expect(stroke.points.first.p.dy, greaterThan(2500));
    await tap(control('study-tool-eraser'));
    await t.dragFrom(at, const Offset(50, 0), kind: ui.PointerDeviceKind.stylus);
    await t.pumpAndSettle();
    expect(d.strokes, isEmpty);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(d.strokes.single.id, stroke.id);
    await tap(control('study-tool-select'));
    await t.dragFrom(at, const Offset(0, 3600));
    await t.pumpAndSettle();
    await selectWord(t, 0, 7);
    expect(find.text('加注释'), findsOneWidget);
    await tap(find.byType(BackButton));
    final card = d.cardById('md')!, before = d.worldStroke(stroke);
    d.transformCards({'md'}, card.rect, const Rect.fromLTWH(100, 200, 1060, 800));
    expect(d.worldStroke(d.strokes.single).width, closeTo(2 * before.width, .001));
    expect(d.worldStroke(stroke).points.first.p.dx, closeTo(100 + 2 * (before.points.first.p.dx - 240), .001));
    await fixture.close(t);
  });

  test('pinned text preserves legacy resized frames and round-trips automatic height', () {
    final saved = imported().json()..['generation'] = 'canvas-turn:q:a';
    saved['quarter_turns'] = 1;
    saved['content_scale'] = 2;
    saved['w'] = 1280;
    expect(StudyCard.fromJson(saved).expandedH, 1280);
    for (final width in [240, 300]) {
      saved['w'] = width;
      expect(StudyCard.fromJson(saved).fitsAsideHeight, isTrue);
    }
    for (final width in [480, 600]) {
      saved['w'] = width;
      expect(StudyCard.fromJson(saved).expandedH, width);
    }
    saved['w'] = 482;
    saved['fit_content'] = true;
    expect(StudyCard.fromJson(StudyCard.fromJson(saved).json()).fitsAsideHeight, isTrue);
    saved['type'] = 'practice';
    final practice = StudyCard.fromJson(saved);
    expect(practice.pinnedAnswer, isTrue);
    expect(practice.derivedAsideCard, isFalse);
  });

  testWidgets('scaled manual answer keeps its canvas height through folding and a saved round trip', (t) async {
    final answer = imported().json()
      ..['generation'] = 'canvas-turn:q:a'
      ..['content_scale'] = 1.5
      ..['w'] = 520.0
      ..['h'] = 360.0;
    final api = _AsideApi((sheet()..cards.add(StudyCard.fromJson(answer))).json());
    final frame = find.byKey(const ValueKey('study-card/md'));
    var key = await fixture.open(t, api);
    await t.tap(find.descendant(of: frame, matching: find.byTooltip('收起')));
    await t.pumpAndSettle();
    expect(key.currentState!.document!.cards.single.contentRect.height, 60);
    await key.currentState!.flush();
    await fixture.close(t);
    key = await fixture.open(t, api);
    await t.tap(find.descendant(of: frame, matching: find.byTooltip('展开模块')));
    await t.pumpAndSettle();
    final reopened = key.currentState!.document!.cards.single;
    expect(reopened.contentRect.height, 360);
    expect(reopened.expandedH, 360);
    expect(reopened.expandedLayoutHeight, 240);
    await fixture.close(t);
  });

  testWidgets('selection crosses a timestamp chip in a frontmatter lecture', (t) async {
    const excerpt = '进😀** [01:23] *结束';
    final source = imported()..text = '---\nschema: coursive/note@1\n---\n- **$excerpt*';
    final key = await fixture.open(t, _AsideApi((sheet()..cards.add(source)).json()));
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    final paragraph = t.renderObject<RenderParagraph>(
      find
          .byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().startsWith('进😀') && w.text.toPlainText().contains('\uFFFC'),
          )
          .first,
    );
    await selectRange(t, paragraph, 0, paragraph.text.toPlainText().length);
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    final anchor = key.currentState!.document!.cards.last.sources.single;
    expect((anchor.start, anchor.end), (source.text.indexOf(excerpt), source.text.indexOf(excerpt) + excerpt.length));
    expect(anchor.quote, excerpt);
    await fixture.close(t);
  });

  testWidgets('a pinned Markdown answer fits, folds and opens beside its source', (t) async {
    final source = imported();
    final at = source.text.lastIndexOf('process');
    final pin = StudyCard(
      id: 'answer',
      type: 'text',
      layer: 'main',
      title: '回答',
      text: '**解释**',
      rect: const Rect.fromLTWH(800, 200, 400, 240),
      generation: 'canvas-turn:q:a',
      sources: [StudyAnchor(id: 'object-md', objectId: 'md', kind: 'text', quote: 'process', start: at, end: at + 7)],
    );
    final key = await fixture.open(t, _AsideApi((sheet()..cards.addAll([source, pin])).json()));
    final live = key.currentState!.document!.cards.last;
    final frame = find.byKey(const ValueKey('study-card/answer'));
    expect(live.rect.height, lessThan(120));
    await t.tap(find.descendant(of: frame, matching: find.byTooltip('收起')));
    await t.pumpAndSettle();
    expect(live.rect.height, 40);
    expect(live.rect.width, lessThan(400));
    await t.tap(find.descendant(of: frame, matching: find.byTooltip('展开模块')));
    await t.pumpAndSettle();
    expect(live.rect.width, 400);
    await t.tap(find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.studyCardMore));
    await t.pumpAndSettle();
    await t.tap(find.text('本文旁注'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(MenuItemButton, '回答'));
    await t.pumpAndSettle();
    expect(find.byWidgetPredicate((w) => w is CoursiveMarkdown && w.data == '**解释**'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '返回原文'), findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('inline LaTeX preserves later selection offsets and whole-card sidebar answers omit back-to-passage', (
    t,
  ) async {
    final source = imported()..text = '# 注意力\n\n缩放因子 \$\\sqrt{d_k}\$ 防止梯度消失\n\n多头注意力并行子空间';
    final cardPin = StudyCard(
      id: 'whole-answer',
      type: 'text',
      layer: 'main',
      title: '整卡总结',
      text: '总结正文',
      rect: const Rect.fromLTWH(800, 200, 400, 240),
      generation: 'canvas-turn:q:whole',
      sources: [StudyAnchor(id: 'object-md', objectId: 'md', kind: 'text')],
    );
    final key = await fixture.open(t, _AsideApi((sheet()..cards.addAll([source, cardPin])).json()));
    final paragraph = t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == '多头注意力并行子空间').first,
    );
    final boxes = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 5));
    final start = paragraph.localToGlobal(boxes.first.toRect().centerLeft + const Offset(.2, 0));
    final end = paragraph.localToGlobal(boxes.last.toRect().centerRight - const Offset(.2, 0));
    final pointer = await t.startGesture(start, kind: ui.PointerDeviceKind.mouse);
    await pointer.moveTo(Offset.lerp(start, end, .5)!);
    await t.pump();
    await pointer.moveTo(end);
    await pointer.up();
    await t.pumpAndSettle();
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    final note = key.currentState!.document!.cards.singleWhere((c) => c.passageNote);
    expect(note.sources.single.quote, '多头注意力');
    expect(note.sources.single.start, source.text.indexOf('多头注意力'));

    await t.tap(find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.studyCardMore));
    await t.pumpAndSettle();
    await t.tap(find.text('本文旁注'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(MenuItemButton, '整卡总结'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '返回原文'), findsNothing);
    await fixture.close(t);
  });

  testWidgets('narrow components and a sorted table keep the passage offsets around them', (t) async {
    final source = imported()
      ..rect = const Rect.fromLTWH(240, 200, 400, 900)
      ..text =
          '# 对比\n\n```ui:compare\ncols: 方法 | 适用\n夹逼 | 有界\n洛必达 | 0/0 型\nverdict: 先放缩\n```\n\n'
          '| 名 | 值 |\n| --- | --- |\n| 乙 | 2 |\n| 甲 | 1 |\n\n多头注意力并行子空间';
    final key = await fixture.open(t, _AsideApi((sheet()..cards.add(source)).json()));
    await t.tap(find.text('值', findRichText: true));
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(find.text('甲', findRichText: true)).dy,
      lessThan(t.getTopLeft(find.text('乙', findRichText: true)).dy),
    );
    final paragraph = t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == '多头注意力并行子空间').first,
    );
    await selectRange(t, paragraph, 0, 5);
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    final note = key.currentState!.document!.cards.singleWhere((c) => c.passageNote);
    expect(note.sources.single.quote, '多头注意力');
    expect(note.sources.single.start, source.text.indexOf('多头注意力'));
    await fixture.close(t);
  });

  testWidgets('standalone canvas opens in select tool and keeps the selected passage and its answer together', (
    t,
  ) async {
    final api = _NotebookAsideApi((sheet()..cards.add(imported())).json());
    final state = (await fixture.open(t, api, notebookId: _NotebookAsideApi.id)).currentState!;
    await selectWord(t, 0, 7);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();
    expect(state.document!.cards.where((c) => c.canvasAside), isEmpty);
    await t.enterText(find.byKey(const ValueKey('drawer-input')), '这是什么意思？');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    final chip = api.request!['drawer']['chips'].single;
    expect((chip['object_id'], chip['quote']), ('md', 'process'));
    expect(api.request?['context_scope'], 'selected');
    expect(api.conversations.values.single['turns'].single['answer'], '旁问回答：这是什么意思？');
    await fixture.close(t);
  });

  testWidgets('arrow pen selects a passage without long press or ink', (t) async {
    final api = _NotebookAsideApi((sheet()..cards.add(imported())).json());
    final state = (await fixture.open(t, api, notebookId: _NotebookAsideApi.id)).currentState!;
    final paragraph = t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line).first,
    );
    await selectRange(t, paragraph, 0, 7, kind: ui.PointerDeviceKind.stylus);
    expect(state.document!.strokes, isEmpty);
    expect(find.text('旁问'), findsOneWidget);
    expect(find.text(l10n.studyAddAnnotation), findsOneWidget);
    await fixture.close(t);
  });

  test('recognizes daemon asset suffix even after a title change', () {
    expect(imported('assets/source.md').readerCard, isTrue);
    expect(StudyCard.fromJson(imported().json()).markdownReader, isTrue);
    expect(imported('assets/source.txt').markdownReader, isFalse);
  });

  testWidgets('Escape can recover a new text selection without writing or recording an edit', (t) async {
    final api = _AsideApi(sheet().json());
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final initial = doc.cards.length;
    final editor = find.byKey(const ValueKey('study-inline-text'));
    final recover = find.text(l10n.studyCanvasRecoverDraft);
    await t.tap(find.byTooltip(l10n.studyInsertTextNote));
    await t.pumpAndSettle();
    await t.enterText(editor, '第一段\n第二段');
    const selection = TextSelection(baseOffset: 4, extentOffset: 7);
    t.widget<TextField>(editor).controller!.selection = selection;
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(editor, findsNothing);
    expect(doc.cards, hasLength(initial));
    expect(doc.canUndo, isFalse);
    expect(recover, findsOneWidget);
    await t.tap(recover);
    await t.pumpAndSettle();
    final field = t.widget<TextField>(editor);
    expect(field.controller!.text, '第一段\n第二段');
    expect(field.controller!.selection, selection);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(doc.canUndo, isFalse);
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    expect(doc.cards.last.text, '第一段\n第二段');
    await doc.undo();
    expect(doc.cards, hasLength(initial));
    expect(doc.canUndo, isFalse);
    await fixture.close(t);
  });

  testWidgets('a locked layer explains why recovery is blocked without creating a card', (t) async {
    final key = await fixture.open(t, _AsideApi(sheet().json()));
    final doc = key.currentState!.document!;
    await t.tap(find.byTooltip(l10n.studyInsertTextNote));
    await t.pumpAndSettle();
    final editor = find.byKey(const ValueKey('study-inline-text'));
    await t.enterText(editor, '取消后锁定图层');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    doc.layers.firstWhere((layer) => layer.id == doc.activeLayer).locked = true;
    await t.tap(find.text(l10n.studyCanvasRecoverDraft));
    await t.pumpAndSettle();
    expect(find.text(l10n.studyLocked), findsOneWidget);
    expect(editor, findsNothing);
    expect(doc.cards, isEmpty);
    expect(doc.canUndo, isFalse);
    await fixture.close(t);
  });

  testWidgets('a held canvas contact keeps the recovery action available for retry', (t) async {
    await fixture.open(t, _AsideApi(sheet().json()));
    await t.tap(find.byTooltip(l10n.studyInsertTextNote));
    await t.pumpAndSettle();
    final editor = find.byKey(const ValueKey('study-inline-text'));
    await t.enterText(editor, 'Retry me');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    final finger = await t.startGesture(t.getCenter(find.byKey(const ValueKey('study-input'))));
    await t.tap(find.text(l10n.studyCanvasRecoverDraft));
    await t.pumpAndSettle();
    expect(find.text(l10n.studyCanvasDraftBusy), findsOneWidget);
    expect(editor, findsNothing);
    await finger.up();
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.studyCanvasRecoverDraft));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(editor).controller!.text, 'Retry me');
    await fixture.close(t);
  });

  testWidgets('inline recovery expires and an unchanged editor leaves no action', (t) async {
    await fixture.open(t, _AsideApi(sheet().json()));
    final insert = find.byTooltip(l10n.studyInsertTextNote);
    final recover = find.text(l10n.studyCanvasRecoverDraft);
    await t.tap(insert);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    expect(recover, findsNothing);
    await t.tap(insert);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('study-inline-text')), '临时输入');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    expect(recover, findsOneWidget);
    await t.pump(const Duration(seconds: 16));
    await t.pumpAndSettle();
    expect(recover, findsNothing);
    await fixture.close(t);
  });

  testWidgets('new text edits inline and cancels without an empty card', (t) async {
    final api = _AsideApi(sheet().json());
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final initialCount = doc.cards.length;
    final field = find.byKey(const ValueKey('study-inline-text'));
    final insert = find.byTooltip(l10n.studyInsertTextNote);
    await t.tap(insert);
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await t.enterText(field, '取消这份草稿');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    expect(doc.cards.length, initialCount);
    expect(find.text(l10n.studyCanvasRecoverDraft), findsOneWidget);
    await t.tap(insert);
    await t.pumpAndSettle();
    expect(find.text(l10n.studyCanvasRecoverDraft), findsNothing);
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await t.enterText(field, '课堂笔记\n保存第二行');
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyS);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(field, findsNothing);
    expect(doc.cards.length, initialCount + 1);
    expect(doc.cards.last.text, '课堂笔记\n保存第二行');
    expect(await key.currentState!.flush(), isTrue);
    expect(StudyDocument.fromJson(api.doc).cards.last.text, doc.cards.last.text);
    await fixture.close(t);
  });

  testWidgets('a linked handout can be edited twice across a canvas refresh', (t) async {
    final source = imported()
      ..generation = 'linked-note'
      ..documentId = 'handout';
    final api = _LinkedHandoutApi((sheet()..cards.add(source)).json(), source.text);
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final editor = find.byKey(const ValueKey('study-inline-text'));
    Future<void> edit() async {
      final frame = find.byKey(const ValueKey('study-card/md'));
      await t.tap(find.descendant(of: frame, matching: find.byTooltip(l10n.studyCardMore)));
      await t.pumpAndSettle();
      await t.tap(find.text('编辑 Markdown').hitTestable());
      await t.pumpAndSettle();
    }

    await edit();
    final first = '${source.text}第一次编辑';
    await t.enterText(editor, '\n\n$first');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    expect(api.body, first);
    expect(doc.cards.singleWhere((c) => c.id == source.id).text, first);
    await edit();
    expect(t.widget<TextField>(editor).controller!.text, first);
    final second = '$first再写几个字';
    await t.enterText(editor, second);
    // Undoing an unrelated layout change restores new instances of the same cards.
    doc.checkpoint();
    doc.undo();
    await t.pumpAndSettle();
    expect(editor, findsOneWidget);
    expect(t.widget<TextField>(editor).controller!.text, second);
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    expect(api.body, second);
    await edit();
    await t.enterText(editor, '我的草稿');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    expect(api.body, second);
    doc.checkpoint();
    await doc.undo();
    api.body = '外部修改';
    await t.tap(find.text(l10n.studyCanvasRecoverDraft));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(editor).controller!.text, '我的草稿');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    expect(api.body, '外部修改');
    expect(t.widget<TextField>(editor).controller!.text, '我的草稿');
    await t.tap(find.byTooltip(l10n.commonCancel));
    await t.pumpAndSettle();
    // The recovery pill can temporarily cover the first menu item on Linux.
    final recovery = Toast.of(key.currentContext!).current!;
    expect(recovery.action, l10n.studyCanvasRecoverDraft);
    await t.pump(recovery.lifetime);
    await t.pumpAndSettle();
    expect(find.text(l10n.studyCanvasRecoverDraft), findsNothing);
    await edit();
    expect(t.widget<TextField>(editor).controller!.text, '外部修改');
    await fixture.close(t);
  });

  testWidgets('focused reading keeps a passage note, question and the canvas position', (t) async {
    final api = _AsideApi((sheet()..cards.add(imported())).json());
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final camera = doc.camera, zoom = doc.zoom;
    final openReader = find.descendant(
      of: find.byKey(const ValueKey('study-card/md')),
      matching: find.byTooltip('展开阅读或播放'),
    );
    await t.tap(openReader);
    await t.pumpAndSettle();
    final reader = find.byType(MarkdownReader);
    final readerState = t.state(reader);
    await selectWord(t, 12, 19);
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    expect(t.state(reader), same(readerState));
    await t.enterText(annotationInput(), '这一处的批注');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    final note = doc.cards.singleWhere((c) => c.passageNote);
    expect(note.sources.single.start, imported().text.lastIndexOf('process'));
    expect(note.text, '这一处的批注');
    await t.tap(find.byTooltip('返回原文'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('收起'));
    await t.pumpAndSettle();
    expect(find.text('这一处的批注'), findsNothing);

    await selectWord(t, 0, 7);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();
    expect(t.state(reader), same(readerState));
    expect(doc.cards.where((c) => c.passageAside), isEmpty);
    final input = find.byType(TextField);
    final control = t.widget<TextField>(input).controller!;
    expect(control.text, isEmpty);
    await t.enterText(input, '还没发送的问题');
    t.view.physicalSize = const Size(600, 900);
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller, same(control));
    t.view.viewInsets = const FakeViewPadding(bottom: 320);
    await t.pumpAndSettle();
    expect(t.getRect(reader).height, greaterThan(120));
    expect(t.getBottomRight(input).dy, lessThanOrEqualTo(580));
    t.view.resetViewInsets();
    await t.pumpAndSettle();
    expect(doc.camera, camera);
    expect(doc.zoom, zoom);
    await t.tap(find.byTooltip('收起小 C'));
    await t.pumpAndSettle();
    expect(t.state(reader), same(readerState));
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('drawer-capsule')));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller, same(control));
    expect(control.text, '还没发送的问题');
    expect(doc.camera, camera);
    expect(doc.zoom, zoom);
    await fixture.close(t);
  });

  testWidgets('ordinary Markdown resumes the same repeated passage after a width change', (t) async {
    final source = imported();
    source.text = List.generate(
      60,
      (i) =>
          '## 章节 $i\n\n'
          '这是重复出现的正文。\n\n${List.filled(14, '说明 $i').join('，')}',
    ).join('\n\n');
    final api = _ReadingApi((sheet()..cards.add(source)).json());
    await fixture.open(t, api);
    final open = find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放'));
    await t.tap(open);
    await t.pumpAndSettle();
    final reader = find.byType(MarkdownReader);
    t.widget<MarkdownReader>(reader).controller.jumpToSection(36);
    await t.pumpAndSettle();
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(api.records.values.single['section'], 36);
    expect(api.records.values.single['heading'], contains('36'));
    final saved = Map.of(api.records.values.single);
    await t.tap(open);
    t.view.physicalSize = const Size(560, 850);
    await t.pumpAndSettle();
    final reopened = t.widget<MarkdownReader>(reader).controller;
    expect(reopened.current, 36);
    expect(api.records.values.single, saved);
    await fixture.close(t);
  });

  testWidgets('narrow reader keeps the canvas table layout and old note names', (t) async {
    final source = imported();
    const token = 'processControlBlockWithoutAnySpacesBetweenItsWords';
    const quote = '保存和恢复寄存器';
    source.text =
        '# 调度\n\n| 字段 | 含义 | 原文 |\n| --- | --- | --- |\n'
        '| $token | $quote，进程切换时需要恢复现场。 | 课堂讲解 |';
    StudyCard note(String id, String title, String anchor, {String header = ''}) => StudyCard(
      id: id,
      type: 'text',
      layer: 'main',
      generation: 'markdown-annotation',
      collapsed: true,
      rect: const Rect.fromLTWH(900, 400, 320, 40),
      title: title,
      headerTitle: header,
      sources: [StudyAnchor(id: id, objectId: source.id, kind: 'text', quote: anchor)],
    );
    final cards = [source, note('custom', '历史标题', quote, header: '我的考试重点'), note('legacy', '未记录原句的批注', '')];
    await fixture.open(t, _AsideApi((sheet()..cards.addAll(cards)).json()));
    final size = t.getSize(find.byType(Table));
    await t.tap(find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放')));
    await t.pumpAndSettle();
    t.view.physicalSize = const Size(400, 850);
    await t.pumpAndSettle();
    final reader = find.byType(MarkdownReader);
    final table = find.descendant(of: reader, matching: find.byType(Table));
    final bounds = t.getRect(reader);
    expect(t.getSize(table), size);
    expect(
      find.ancestor(
        of: table,
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && axisDirectionToAxis(w.axisDirection) == Axis.horizontal,
        ),
      ),
      findsOneWidget,
    );
    final last = find.descendant(
      of: table,
      matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().trim() == '课堂讲解'),
    );
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    expect(t.getRect(last).right, lessThanOrEqualTo(bounds.right));
    await t.tap(find.byTooltip(l10n.studyCardMore));
    await t.pumpAndSettle();
    await t.tap(find.text('本文旁注'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(MenuItemButton, '我的考试重点'), findsOneWidget);
    expect(find.widgetWithText(MenuItemButton, '未记录原句的批注'), findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('reader sidebar reopens existing notes and returns to a distant repeated passage', (t) async {
    final source = imported();
    source.text = List.generate(45, (i) => '## 章节 $i\n\n同一段文字\n\n解释 $i').join('\n\n');
    final at = source.text.indexOf('同一段文字', source.text.indexOf('## 章节 32\n'));
    final note = StudyCard(
      id: 'local-note',
      type: 'text',
      layer: 'main',
      title: '第 32 节的注释',
      text: '读到这里时要比较前一个例子。',
      collapsed: true,
      generation: 'markdown-annotation',
      rect: const Rect.fromLTWH(820, 260, 330, 40),
      sources: [
        StudyAnchor(
          id: 'md-0-0-5',
          objectId: source.id,
          kind: 'text',
          start: at,
          end: at + 5,
          quote: '同一段文字',
          fingerprint: textFingerprint(source.text),
        ),
      ],
    );
    final key = await fixture.open(t, _AsideApi((sheet()..cards.addAll([source, note])).json()));
    final doc = key.currentState!.document!, camera = key.currentState!.document!.camera;
    final open = find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放'));
    await t.tap(open);
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.studyCardMore));
    await t.pumpAndSettle();
    await t.tap(find.text('本文旁注'));
    await t.pumpAndSettle();
    expect(find.text(note.title), findsNothing);
    await t.tap(find.widgetWithText(MenuItemButton, '同一段文字'));
    await t.pumpAndSettle();
    expect(find.text(note.text), findsOneWidget);
    final reader = find.byType(MarkdownReader);
    void expectCentered() {
      final rect = t.getRect(reader);
      final paragraph = find.descendant(
        of: reader,
        matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == '同一段文字'),
      );
      final center = paragraph
          .evaluate()
          .map((e) => e.renderObject as RenderParagraph)
          .map((p) => p.localToGlobal(p.size.center(Offset.zero)).dy)
          .reduce((a, b) => (a - rect.center.dy).abs() < (b - rect.center.dy).abs() ? a : b);
      expect(center, closeTo(rect.center.dy, 4));
      final heading = find.descendant(
        of: reader,
        matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().trim() == '章节 32'),
      );
      expect(heading, findsOneWidget);
      expect(t.getRect(heading).bottom, inInclusiveRange(rect.top, center));
    }

    expectCentered();
    t.view.physicalSize = const Size(600, 900);
    await t.pumpAndSettle();
    expectCentered();
    await t.drag(reader, const Offset(0, 480));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('返回原文'));
    await t.pumpAndSettle();
    expectCentered();
    // Rebuilding the cited section after normal navigation must leave the
    // user's explicit heading jump at the top, even with the aside still open.
    final controller = t.widget<MarkdownReader>(reader).controller;
    controller.jumpToSection(0);
    await t.pumpAndSettle();
    controller.jumpToSection(32);
    await t.pumpAndSettle();
    final heading = find.descendant(
      of: reader,
      matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().trim() == '章节 32'),
    );
    expect(t.getRect(heading).top - t.getRect(reader).top, inInclusiveRange(0, 64));
    expect(doc.cards.singleWhere((c) => c.passageNote).collapsed, isTrue);
    expect(doc.camera, camera);
    await fixture.close(t);
  });

  testWidgets('collapsing the reader aside preserves its in-flight answer off screen', (t) async {
    final api = _PendingAsideApi((sheet()..cards.add(imported())).json());
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!, camera = key.currentState!.document!.camera;
    await t.tap(find.descendant(of: find.byKey(const ValueKey('study-card/md')), matching: find.byTooltip('展开阅读或播放')));
    await t.pumpAndSettle();
    await selectWord(t, 0, 7);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), '在这句话里是什么意思');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    for (var i = 0; i < 10 && api.polls == 0; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(api.polls, 1);
    expect(doc.cards.where((c) => c.canvasAside), isEmpty);
    await t.tap(find.byTooltip('收起小 C'));
    await t.pump();
    await t.tap(find.byType(BackButton));
    await t.pump();
    expect(api.cancellations, 0);
    api.reply.complete({
      'state': 'done',
      'answer': '这是原问题的完整回复。',
      'context_key': 'test',
      'schema_version': 2,
      'evidence': <dynamic>[],
    });
    await t.pumpAndSettle();
    final turn = (api.conversations.values.single['turns'] as List).single;
    expect(turn['state'], 'done');
    expect(turn['answer'], '这是原问题的完整回复。');
    expect(api.polls, 1);
    expect(api.cancellations, 0);
    expect(doc.camera, camera);
    await fixture.close(t);
  });

  testWidgets('each long reply keeps its question and opening in the drawer', (t) async {
    final api = _AsideApi((sheet()..cards.add(imported())).json());
    final key = await fixture.open(t, api);
    await selectWord(t, 0, 7);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();

    final doc = key.currentState!.document!;
    final camera = doc.camera, zoom = doc.zoom;
    final frame = find.byKey(const ValueKey('canvas-drawer'));
    final input = find.byKey(const ValueKey('drawer-input'));
    final send = find.byTooltip('发送问题');
    for (final (question, opening) in [('什么是 PCB？', '第一则回答的开头。'), ('它和上下文切换有什么关系？', '追问回答的开头。')]) {
      api.answer = [opening, for (var i = 1; i <= 40; i++) '用于模拟较长回复的第 $i 段。'].join('\n\n');
      await t.enterText(input, question);
      await t.pump();
      await t.tap(send);
      await t.pumpAndSettle();

      final saved = (api.conversations.values.single['turns'] as List).last;
      expect(saved['question'], question);
      expect(saved['answer'], startsWith(opening));
      expect(find.descendant(of: frame, matching: find.text(opening, findRichText: true)), findsOneWidget);
      expect(doc.camera, camera);
      expect(doc.zoom, zoom);
    }
    await fixture.close(t);
  });

  testWidgets('a contents link scrolls only its own Markdown canvas card', (t) async {
    const heading = '9. 按需分页、缺页异常与页面置换';
    final text =
        '# 操作系统\n\n[去第九节](#9-按需分页缺页异常与页面置换)'
        '\n\n${List.filled(35, '前面章节的内容。').join('\n\n')}'
        '\n\n## $heading\n\n${List.filled(18, '分页的解释。').join('\n\n')}';
    final duplicate = StudyCard(
      id: 'other',
      type: 'text',
      layer: 'main',
      source: 'assets/other.md',
      title: '另一份讲义',
      rect: const Rect.fromLTWH(810, 200, 530, 400),
      text: text,
    );
    final api = fixture.FixtureApi((sheet()..cards.addAll([imported()..text = text, duplicate])).json());
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final camera = doc.camera, zoom = doc.zoom;
    final source = find.byKey(const ValueKey('study-card/md'));
    await t.tap(find.descendant(of: source, matching: find.text('去第九节', findRichText: true)));
    await t.pumpAndSettle();
    final cardScroll = find.descendant(of: source, matching: find.byType(Scrollable)).first;
    expect(find.text('找不到链接指向的标题'), findsNothing);
    expect(t.state<ScrollableState>(cardScroll).position.pixels, greaterThan(0));
    expect(find.descendant(of: source, matching: find.text(heading, findRichText: true).hitTestable()), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('study-card/other')),
        matching: find.text('去第九节', findRichText: true).hitTestable(),
      ),
      findsOneWidget,
    );
    expect(doc.camera, camera);
    expect(doc.zoom, zoom);
    expect(doc.edit, 0);
    expect(find.text('这个链接无法打开'), findsNothing);
    await fixture.close(t);
  });

  testWidgets('the selected Markdown corner scales fixed-width text and independently grows the viewport', (t) async {
    final card = imported()..text = List.filled(70, 'lecture').join(' ');
    final api = fixture.FixtureApi((sheet()..cards.add(card)).json());
    final key = await fixture.open(t, api);
    final current = key.currentState!.document!.cards.single;
    final input = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    await t.tapAt(input + current.rect.topLeft + const Offset(90, 18));
    await t.pumpAndSettle();
    final grip = find.byKey(const ValueKey('study-resize-handle-2'));
    RenderParagraph paragraph() => t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().contains('lecture lecture')).first,
    );
    final previousHeight = paragraph().size.height, original = current.rect;
    await t.drag(grip, const Offset(160, 0));
    await t.pumpAndSettle();
    expect(current.rect.width, closeTo(original.width + 160, .01));
    expect(current.rect.height, original.height);
    expect(paragraph().size.height, previousHeight);
    expect(current.paperWidth, 760);
    await t.drag(grip, const Offset(0, 80));
    await t.pumpAndSettle();
    expect(current.rect.height, closeTo(original.height + 80, .01));
    expect(current.rect.width, closeTo(original.width + 160, .01));
    expect(current.contentScale, 1);
    await key.currentState!.flush();
    expect(StudyDocument.fromJson(api.doc).cards.single.rect, current.rect);
    await fixture.close(t);
  });

  for (final component in [
    '~~~ui:compare\ncols: kind | value\none | 1\ntwo | 2\n~~~',
    '| rank | tag |\n| --- | --- |\n| 10 | first |\n| 2 | second |',
    '~~~ui:flow\nB[Middle] -> C[End]\nA[Start] -> B\n~~~',
  ]) {
    testWidgets('prose selection survives reordered content ${component.split('\n').first}', (t) async {
      final card = imported()
        ..rect = const Rect.fromLTWH(180, 120, 400, 600)
        ..text = '**process** and process\n\n$component\n\nEnd of lesson';
      final api = _AsideApi((sheet()..cards.add(card)).json());
      final key = await fixture.open(t, api);
      if (component.startsWith('|')) {
        await t.tap(find.text('rank'));
        await t.pumpAndSettle();
      }
      await selectWord(t, 12, 19);
      await t.tap(find.text('加注释'));
      await t.pumpAndSettle();
      await t.enterText(annotationInput().last, '处理');
      await t.tap(find.byTooltip(l10n.commonSave));
      await t.pumpAndSettle();
      final source = key.currentState!.document!.cards
          .singleWhere((c) => c.generation == 'markdown-annotation')
          .sources
          .single;
      expect((source.start, source.quote), (card.text.lastIndexOf('process'), 'process'));
      await fixture.close(t);
    });
  }

  testWidgets('a different annotation on each occurrence survives reopening', (t) async {
    final api = _AsideApi((sheet()..cards.add(imported())).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    expect(find.byType(CoursiveMarkdown), findsOneWidget);
    Future<void> annotate(int from, String value) async {
      await selectWord(t, from, from + 7);
      await t.tap(find.text('加注释'));
      await t.pumpAndSettle();
      await t.enterText(annotationInput(), value);
      await t.tap(find.byTooltip(l10n.commonSave));
      await t.pumpAndSettle();
    }

    await annotate(0, '进程');
    await annotate(12, '处理');
    final notes = d.cards.where((c) => c.generation == 'markdown-annotation');
    expect(notes.map((n) => n.text), ['进程', '处理']);
    expect(notes.map((n) => n.sources.single.id).toSet(), hasLength(2));
    expect(notes.every((n) => n.sources.single.quote == 'process'), isTrue);
    final raw = d.cards.first.text;
    expect(notes.map((n) => n.sources.single.start), [raw.indexOf('process'), raw.lastIndexOf('process')]);
    expect(raw, imported().text);
    await selectWord(t, 12, 19);
    await t.tap(find.text('编辑 Markdown'));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    final editor = find.byKey(const ValueKey('study-inline-text'));
    expect(t.widget<TextField>(editor).focusNode!.hasFocus, isTrue);
    final control = t.widget<TextField>(editor).controller!;
    expect(control.selection.textInside(control.text), 'process');
    await t.enterText(editor, '# 新标题\n\n$raw');
    await t.tap(find.byTooltip(l10n.commonSave).last);
    await t.pumpAndSettle();
    expect(d.cards.first.text, startsWith('# 新标题'));
    expect(notes.last.sources.single.start, d.cards.first.text.lastIndexOf('process'));
    expect(await key.currentState!.flush(), isTrue);
    await fixture.close(t);
    final reopened = await fixture.open(t, api);
    await selectWord(t, 12, 19);
    await t.tap(find.text('编辑注释 · 处理'));
    await t.pumpAndSettle();
    final field = t.widget<TextField>(annotationInput());
    expect(field.controller!.text, '处理');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    await selectWord(t, 0, 7);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();
    expect(t.widget<TextField>(find.byType(TextField).last).controller!.text, isEmpty);
    expect(api.request, isNull, reason: 'opening an aside must not send a draft');
    expect(reopened.currentState!.document!.cards.where((c) => c.canvasAside), isEmpty);
    final input = find.byKey(const ValueKey('drawer-input'));
    await t.enterText(input, '进程是什么？');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    final turn = api.conversations.values.single['turns'].single;
    expect(turn['chips'].single['anchor']['start'], raw.indexOf('process') + '# 新标题\n\n'.length);
    expect(turn['answer'], '旁问回答：进程是什么？');
    await fixture.close(t);
    await fixture.open(t, api);
    await t.tap(find.byKey(const ValueKey('drawer-capsule')));
    await t.pumpAndSettle();
    expect(find.text('进程是什么？'), findsOneWidget);
    expect(api.conversations.values.single['turns'], hasLength(1));
    await fixture.close(t);
  });

  testWidgets('a focus reader aside ignores canvas LOD and carries picks to a pinned answer', (t) async {
    final source = imported();
    final aside = StudyCard(
      id: 'aside',
      type: 'conversation',
      layer: 'main',
      generation: 'markdown-aside',
      conversationId: 'aside',
      title: '旁问 · process',
      rect: const Rect.fromLTWH(820, 200, 420, 360),
      sources: [StudyAnchor(id: 'md-0-5-12', objectId: source.id, kind: 'text', quote: 'process')],
    );
    final api = _AsideApi((sheet()..cards.addAll([source, aside])).json());
    final turn = {
      'id': 'plots',
      'state': 'done',
      'question': 'Practice',
      'answer': '~~~ui:check\nq: Value?\na: *eight | nine\n~~~\n~~~ui:plot\nexpr: x\n~~~',
    };
    api.conversations['aside'] = {
      'revision': 1,
      'query': {
        'objects': ['md'],
      },
      'turns': [turn],
    };
    final key = await fixture.open(t, api);
    final doc = key.currentState!.document!;
    final owner = t.widget<CanvasHistoricalAside>(find.byType(CanvasHistoricalAside).first).owner;
    owner.reader.openMaterialReader(doc.cards.first);
    await t.pumpAndSettle();
    doc.zoom = .3;
    owner.reader.showPassageCard(doc.cards.last);
    await t.pumpAndSettle();
    expect(find.byType(FabricPlot), findsOneWidget);
    final host = t.widget<FabricPlot>(find.byType(FabricPlot)).expressions;
    expect(host, isNotEmpty);
    final asideBody = t
        .widgetList<CoursiveMarkdown>(find.byType(CoursiveMarkdown))
        .singleWhere((w) => w.data.contains('ui:plot'));
    expect(asideBody.fabric!.surface, UiFabricSurface.reader);
    expect(asideBody.fabric!.canInteract, isNull);
    await t.tap(find.text('eight', findRichText: true));
    await t.pumpAndSettle();
    expect(find.text('回答正确'), findsOneWidget);
    owner.drawer.pinAnswer(turn, 'aside');
    await t.pumpAndSettle();
    final card = doc.cards.singleWhere((c) => c.pinnedAnswer);
    expect(card.responses.entries.single.key, endsWith('.pick0'));
    expect(card.responses.values.single, '0');
    await fixture.close(t);
  });

  testWidgets('a long aside fits up to its scrollable height limit', (t) async {
    final source = imported();
    final aside = StudyCard(
      id: 'aside',
      type: 'conversation',
      layer: 'main',
      generation: 'markdown-aside',
      conversationId: 'aside',
      title: '旁问 · process',
      rect: const Rect.fromLTWH(820, 200, 420, 160),
      sources: [StudyAnchor(id: 'md-0-5-12', objectId: source.id, kind: 'text', quote: 'process')],
    );
    final api = _AsideApi((sheet()..cards.addAll([source, aside])).json());
    api.conversations[aside.conversationId] = {
      'revision': 1,
      'query': {
        'objects': [source.id],
      },
      'turns': [
        {
          'id': 'long',
          'state': 'done',
          'question': '「process」\n为什么？',
          'answer': List.generate(40, (i) => '第 $i 段完整解释。').join('\n\n'),
        },
      ],
    };
    final key = await fixture.open(t, api);
    final card = key.currentState!.document!.cards.last;
    final frame = find.byKey(const ValueKey('study-card/aside'));
    expect(card.title, '旁问 · process');
    expect(card.rect.height, 440);
    expect(find.descendant(of: frame, matching: find.byType(TextField)), findsNothing);
    final list = find.descendant(of: frame, matching: find.byType(Scrollable)).first;
    expect(t.state<ScrollableState>(list).position.maxScrollExtent, greaterThan(0));
    expect(find.text('在右侧小 C 继续').hitTestable(), findsOneWidget);
    expect(key.currentState!.document!.canUndo, isFalse);
    await fixture.close(t);
  });

  testWidgets('annotation header opens a fresh AI conversation without sending', (t) async {
    final handout = imported();
    final firstWord = handout.text.indexOf('process');
    final note = StudyCard(
      id: 'annotation',
      type: 'text',
      layer: 'main',
      generation: 'markdown-annotation',
      title: 'process',
      headerTitle: '进程笔记',
      text: '进程',
      rect: const Rect.fromLTWH(240, 100, 410, 350),
      sources: [
        StudyAnchor(
          id: 'source-range',
          objectId: handout.id,
          kind: 'text',
          start: firstWord,
          end: firstWord + 7,
          quote: 'process',
        ),
      ],
    );
    final api = _AsideApi((sheet()..cards.addAll([handout, note])).json());
    final key = await fixture.open(t, api);
    final frame = find.byKey(const ValueKey('study-card/annotation'));
    Finder inCard(Finder matching) => find.descendant(of: frame, matching: matching);
    for (final label in ['返回原文', '收起', '更多']) {
      expect(inCard(find.byTooltip(label)), findsOneWidget);
    }
    expect(inCard(find.byIcon(Icons.notes_rounded)), findsNothing);
    expect(inCard(find.byIcon(Icons.drag_indicator_rounded)), findsNothing);

    final d = key.currentState!.document!;
    final card = d.cards.singleWhere((c) => c.passageNote);
    expect(inCard(find.byTooltip('编辑注释')), findsNothing);
    expect(inCard(find.byTooltip('新对话')), findsNothing);
    expect(card.rect.height, lessThan(120));
    final width = card.rect.width;
    await t.tap(inCard(find.byTooltip('收起')));
    await t.pumpAndSettle();
    expect(card.collapsed, isTrue);
    expect(card.rect.width, lessThan(width));
    expect(card.rect.height, lessThan(50));
    final title = inCard(find.byWidgetPredicate((widget) => widget is RichText && widget.text.toPlainText() == '进程笔记'));
    expect(t.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
    await t.tap(inCard(find.byTooltip('展开模块')));
    await t.pumpAndSettle();
    expect(card.rect.width, width);
    expect(card.rect.height, lessThan(120));
    await t.tap(inCard(find.byTooltip(l10n.studyCardMore)));
    await t.pumpAndSettle();
    await t.tap(find.text('编辑注释'));
    await t.pumpAndSettle();
    await t.enterText(annotationInput(), List.filled(24, '多行注释').join('\n'));
    await t.pumpAndSettle();
    expect(card.rect.height, inInclusiveRange(300, 440));
    expect(inCard(find.byTooltip(l10n.commonSave)).hitTestable(), findsOneWidget);
    await t.enterText(annotationInput(), '短注释');
    await t.pumpAndSettle();
    expect(inCard(find.byTooltip(l10n.commonSave)).hitTestable(), findsOneWidget);
    await t.tap(inCard(find.byTooltip(l10n.commonSave)));
    await t.pumpAndSettle();
    expect(card.rect.height, lessThan(120));
    expect(card.text, '短注释');
    for (var i = 0; i < 2; i++) {
      // Each new card can move the reading area. Return to the annotation before asking again.
      if (i > 0) {
        final doc = key.currentState!.document!;
        doc.camera = const Offset(800, 500) - card.rect.center * doc.zoom;
        doc.changed();
        await t.pumpAndSettle();
      }
      await t.tap(inCard(find.byTooltip(l10n.studyCardMore)));
      await t.pumpAndSettle();
      await t.tap(find.text('新对话'));
      await t.pumpAndSettle();
    }
    expect(d.cards.where((c) => c.type == 'conversation').map((c) => c.conversationId).toSet(), isEmpty);
    expect(find.byType(InputChip), findsOneWidget);
    expect(api.request, isNull);
    await fixture.close(t);
  });

  testWidgets('dashed Markdown links keep their action and ordinary strike-through', (t) async {
    final handout = imported()..text = '~~删去~~ [资料](https://example.test/)';
    await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(handout)).json()));
    final paragraph = t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == '删去 资料').first,
    );
    final spans = <TextSpan>[];
    paragraph.text.visitChildren((span) {
      if (span is TextSpan) spans.add(span);
      return true;
    });
    final strike = spans.firstWhere((span) => span.text == '删去');
    expect(strike.style?.decoration, TextDecoration.lineThrough);
    expect(strike.style?.decorationStyle, isNot(TextDecorationStyle.dashed));
    // The link container can own the decoration while the leaf owns text.
    LinkTextSpan? link;
    void findLink(InlineSpan span) {
      if (span is! TextSpan) return;
      if (span is LinkTextSpan) link = span;
      for (final child in span.children ?? const <InlineSpan>[]) {
        findLink(child);
      }
    }

    findLink(paragraph.text);
    expect(link?.style?.decorationStyle, TextDecorationStyle.dashed);
    expect(link?.onTap, isNotNull);
    await fixture.close(t);
  });

  testWidgets('saved marks follow each occurrence when Markdown wraps and a note is removed', (t) async {
    final handout = imported();
    handout.text += '\n\n[回到标题](#cpu)';
    final rawStart = handout.text.indexOf('process');
    final fingerprint = textFingerprint(handout.text);
    StudyCard mark(String id, int offset, bool note) => StudyCard(
      id: id,
      type: note ? 'text' : 'conversation',
      layer: 'main',
      generation: note ? 'markdown-annotation' : 'markdown-aside',
      conversationId: note ? '' : id,
      rect: Rect.fromLTWH(note ? 800 : 1150, 200, 320, 200),
      sources: [
        StudyAnchor(
          id: 'md-0-$offset-${offset + 7}',
          objectId: handout.id,
          kind: 'text',
          fingerprint: note ? 'source-$fingerprint' : fingerprint,
          start: note ? rawStart : 0,
          end: note ? rawStart + 7 : 0,
          quote: 'process',
        ),
      ],
    );
    // The renderer includes the heading and its following newline and space
    // in the selectable offsets.
    final api = _AsideApi((sheet()..cards.addAll([handout, mark('n', 5, true), mark('a', 17, false)])).json());
    final key = await fixture.open(t, api);
    final source = find.byKey(const ValueKey('markdown/md/-1'));
    final overlay = find
        .descendant(
          of: source,
          matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter != null),
        )
        .first;
    final words = find
        .descendant(of: source, matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line))
        .first;
    List<Rect> boxes(int start, int end, {ui.BoxHeightStyle heightStyle = ui.BoxHeightStyle.tight}) {
      final paragraph = t.renderObject<RenderParagraph>(words);
      final transform = paragraph.getTransformTo(t.renderObject(overlay));
      return paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: end),
            boxHeightStyle: heightStyle,
          )
          .map((box) => MatrixUtils.transformRect(transform, box.toRect()))
          .toList();
    }

    (ui.Path, ui.Path) paths() {
      final canvas = TestRecordingCanvas();
      final box = t.renderObject<RenderBox>(overlay);
      t.widget<CustomPaint>(overlay).foregroundPainter!.paint(canvas, box.size);
      final paths = canvas.invocations
          .where((call) => call.invocation.memberName == #drawPath)
          .map((call) => call.invocation.positionalArguments.first as ui.Path)
          .toList();
      return (paths[0], paths[1]);
    }

    void verifyMarks({required bool hasNote}) {
      final (highlight, dash) = paths();
      final annotation = boxes(0, 7).first;
      final aside = boxes(12, 19, heightStyle: ui.BoxHeightStyle.max).first;
      expect(highlight.contains(annotation.center), hasNote);
      expect(highlight.contains(aside.center), isFalse);
      expect(dash.getBounds().left, closeTo(aside.left, .01));
      expect(dash.getBounds().top, closeTo(aside.bottom + 1, .01));
      expect(dash.computeMetrics().length, greaterThan(1));
    }

    verifyMarks(hasNote: true);
    final d = key.currentState!.document!;
    final sourceCard = d.cards.first;
    sourceCard.paperWidth = 170;
    d.changed();
    await t.pumpAndSettle();
    expect(boxes(12, 19).first.top, greaterThan(boxes(0, 7).first.top));
    verifyMarks(hasNote: true);
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();
    verifyMarks(hasNote: true);
    d.cards.removeWhere((c) => c.id == 'n');
    d.changed();
    await t.pumpAndSettle();
    verifyMarks(hasNote: false);
    await fixture.close(t);
  });

  testWidgets('a Markdown aside draws one level dash pattern per line', (t) async {
    const passage = '寄存器 Register 通过 EAX 保存当前状态。';
    final handout = imported()..text = '**寄存器 Register** 通过 `EAX` 保存当前状态。';
    final aside = StudyCard(
      id: 'aside',
      type: 'conversation',
      layer: 'main',
      generation: 'markdown-aside',
      conversationId: 'aside',
      rect: const Rect.fromLTWH(820, 200, 320, 200),
      sources: [
        StudyAnchor(
          id: 'md-0-0-${passage.length}',
          objectId: handout.id,
          kind: 'text',
          fingerprint: textFingerprint(handout.text),
          quote: passage,
        ),
      ],
    );
    final key = await fixture.open(t, _AsideApi((sheet()..cards.addAll([handout, aside])).json()));
    final source = find.byKey(const ValueKey('markdown/md/-1'));
    final overlay = find
        .descendant(
          of: source,
          matching: find.byWidgetPredicate((w) => w is CustomPaint && w.foregroundPainter != null),
        )
        .first;
    final words = find
        .descendant(
          of: source,
          matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == passage),
        )
        .first;
    List<Offset> dashStarts() {
      final canvas = TestRecordingCanvas();
      t.widget<CustomPaint>(overlay).foregroundPainter!.paint(canvas, t.getSize(overlay));
      final drawUnderline = canvas.invocations.where((call) => call.invocation.memberName == #drawPath).last;
      final path = drawUnderline.invocation.positionalArguments.first as ui.Path;
      return [for (final dash in path.computeMetrics()) dash.getTangentForOffset(0)!.position];
    }

    final paragraph = t.renderObject<RenderParagraph>(words);
    final selection = TextSelection(baseOffset: 0, extentOffset: passage.length);
    final tight = paragraph.getBoxesForSelection(selection);
    expect(tight.map((b) => b.bottom).toSet(), hasLength(greaterThan(1)));
    final dashes = dashStarts();
    expect(dashes.map((p) => p.dy).toSet(), hasLength(1));
    for (var i = 1; i < dashes.length; i++) {
      expect(dashes[i].dx - dashes[i - 1].dx, closeTo(7, .01));
    }

    final doc = key.currentState!.document!;
    doc.cards.first.paperWidth = 220;
    doc.changed();
    await t.pumpAndSettle();
    final lines = paragraph
        .getBoxesForSelection(selection, boxHeightStyle: ui.BoxHeightStyle.max)
        .map((b) => b.bottom)
        .toSet();
    expect(lines, hasLength(greaterThan(1)));
    expect(dashStarts().map((p) => p.dy).toSet(), hasLength(lines.length));
    await fixture.close(t);
  });

  testWidgets('returning from a note centers and highlights its specific Markdown occurrence', (t) async {
    final source = imported()
      ..text = [line, ...List.filled(26, '阅读下一段'), line, ...List.filled(26, '继续阅读')].join('\n\n');
    final key = await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(source)).json()));
    final card = find.byKey(const ValueKey('study-card/md'));
    final scrollable = find.descendant(of: card, matching: find.byType(Scrollable)).first;
    ScrollPosition position() => t.state<ScrollableState>(scrollable).position;
    final passages = find.byWidgetPredicate((widget) => widget is RichText && widget.text.toPlainText() == line);
    final paragraph = t.renderObject<RenderParagraph>(passages.last);
    final word = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 12, extentOffset: 19)).single.toRect();
    position().jumpTo(position().maxScrollExtent / 2);
    await t.pump();
    final start = paragraph.localToGlobal(word.centerLeft + const Offset(.2, 0));
    final end = paragraph.localToGlobal(word.centerRight - const Offset(.2, 0));
    final pointer = await t.startGesture(start, kind: ui.PointerDeviceKind.mouse);
    await pointer.moveTo(Offset.lerp(start, end, .5)!);
    await t.pump();
    await pointer.moveTo(end);
    await pointer.up();
    await t.pumpAndSettle();
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    final anchor = key.currentState!.document!.cards.last.sources.single;
    expect(anchor.start, source.text.lastIndexOf('process'));
    position().jumpTo(0);
    await t.tap(find.byKey(const ValueKey('study-tool-pan')));
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('返回原文'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(position().pixels, greaterThan(0));
    expect(find.text('返回原处'), findsNothing);
    final paint = find
        .descendant(
          of: find.byKey(const ValueKey('markdown/md/-1')),
          matching: find.byWidgetPredicate((widget) => widget is CustomPaint && widget.foregroundPainter != null),
        )
        .first;
    final layer = t.renderObject<RenderBox>(paint);
    final target = t.renderObject<RenderParagraph>(passages.last);
    final viewport = RenderAbstractViewport.of(target) as RenderBox;
    expect(target.localToGlobal(word.center, ancestor: viewport).dy, closeTo(viewport.size.height / 2, .75));
    final targetRect = MatrixUtils.transformRect(target.getTransformTo(layer), word);
    expect(paint, paints..rrect(rrect: RRect.fromRectAndRadius(targetRect.inflate(2), const Radius.circular(4))));
    await t.pumpAndSettle();
    await fixture.close(t);
  });

  testWidgets('passage anchors track scroll and a reading highlight never edits Markdown', (t) async {
    final original = imported();
    final key = await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(original)).json()));
    final d = key.currentState!.document!;
    await selectWord(t, 0, 7);
    await t.tap(find.byKey(const ValueKey('mark-yellow')));
    await t.pumpAndSettle();
    final card = d.cards.single;
    expect(card.text, original.text);
    expect(card.readingMarks.single['style'], 'yellow');
    expect(StudyDocument.fromJson(d.json()).cards.single.readingMarks, card.readingMarks);
    final view = d.passageViews[card.id]!;
    final point = Locator.read({
      'kind': 'text',
      'card': card.id,
      'start': card.text.indexOf('process'),
      'end': card.text.indexOf('process') + 7,
      'quote': 'process',
    })!;
    final before = view.passageRect(point)!;
    final scroll = t
        .state<ScrollableState>(
          find
              .descendant(of: find.byKey(const PageStorageKey('study-reader/md')), matching: find.byType(Scrollable))
              .first,
        )
        .position;
    scroll.jumpTo(80);
    await t.pumpAndSettle();
    expect(before.top - view.passageRect(point)!.top, closeTo(80, .01));
    await d.undo();
    expect(d.cards.single.readingMarks, isEmpty);
    await fixture.close(t);
  });

  testWidgets('passage selection offers only app actions and standard text actions', (t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.processText, (call) async {
      expect(call.method, 'ProcessText.queryTextActions');
      return {'com.example.search': '外部搜索', 'com.example.ask': '外部问答'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.processText, null));
    final key = await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(imported())).json()));
    final paragraph = t.renderObject<RenderParagraph>(
      find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == line).first,
    );
    final word = paragraph.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 7));
    if (defaultTargetPlatform == TargetPlatform.android) {
      await t.longPressAt(paragraph.localToGlobal(word.first.toRect().center));
      await t.pumpAndSettle();
    } else {
      await selectWord(t, 0, 7);
    }
    final region = t.state<SelectableRegionState>(find.byType(SelectableRegion));
    expect(region.contextMenuButtonItems.map((item) => item.label), containsAll(['外部搜索', '外部问答']));
    for (final label in ['加注释', '旁问', '编辑 Markdown']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.byIcon(Icons.circle), findsAtLeastNWidgets(4));
    expect(find.byIcon(Icons.format_underline), findsOneWidget);
    expect(find.byIcon(Icons.strikethrough_s), findsOneWidget);
    expect(find.text('外部搜索'), findsNothing);
    expect(find.text('外部问答'), findsNothing);
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(annotationInput(), findsOneWidget);
    expect(key.currentState!.document!.cards.last.sources.single.quote, 'process');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    await fixture.close(t);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.macOS, TargetPlatform.windows}));

  testWidgets('a cross-format quotation stays readable without inventing a source offset', (t) async {
    final api = _AsideApi((sheet()..cards.add(imported())).json());
    final key = await fixture.open(t, api);
    await selectWord(t, 0, 11);
    await t.tap(find.text('加注释'));
    await t.pumpAndSettle();
    await t.enterText(annotationInput(), '跨格式的摘句');
    await t.tap(find.byTooltip(l10n.commonSave));
    await t.pumpAndSettle();
    final a = key.currentState!.document!.cards.last.sources.single;
    expect(a.quote, 'process** and');
    expect(a.start, imported().text.indexOf(a.quote));
    expect(a.end, a.start + a.quote.length);
    await selectWord(t, 0, 11);
    expect(find.text('编辑注释 · 跨格式的摘句'), findsOneWidget);
    await t.tap(find.text('旁问'));
    await t.pumpAndSettle();
    final input = find.byKey(const ValueKey('drawer-input'));
    expect(t.widget<TextField>(input).controller!.text, isEmpty);
    await t.enterText(input, '这是什么意思？');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    final chip = api.request!['drawer']['chips'].single;
    expect((chip['object_id'], chip['quote']), (a.objectId, 'process and'));
    expect((chip['anchor']['start'], chip['anchor']['end']), (a.start, a.end));
    expect(api.conversations.values.single['turns'].single['question'], '这是什么意思？');
    await fixture.close(t);
  });

  for (final doc in ['markdown', 'pdf']) {
    testWidgets('horizontal $doc drag pans and vertical drags respect actual scroll range', (t) async {
      final card = doc == 'pdf' ? pdf.pdf() : imported();
      final key = await fixture.open(t, pdf.PDFApi((sheet()..cards.add(card)).json()));
      final d = key.currentState!.document!;
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final original = d.cards.single.rect;
      await t.tap(find.byKey(const ValueKey('study-tool-pan')));
      await t.pumpAndSettle();
      await t.dragFrom(origin + original.center, const Offset(65, 45));
      await t.pumpAndSettle();
      expect(d.camera, const Offset(65, 45));
      expect(d.cards.single.rect, original);
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      final where = origin + original.center + d.camera;
      await t.dragFrom(where, const Offset(0, -55));
      await t.pumpAndSettle();
      expect(d.camera, Offset(65, doc == 'markdown' ? 45 : -10));
      if (doc == 'markdown') {
        final scroller = find
            .descendant(of: find.byKey(const PageStorageKey('study-reader/md')), matching: find.byType(Scrollable))
            .first;
        expect(t.state<ScrollableState>(scroller).position.pixels, greaterThan(0));
      } else {
        await t.tap(find.byTooltip('下一页'));
        await t.pumpAndSettle();
        expect(d.cards.single.page, greaterThan(card.page));
      }
      expect(d.strokes, isEmpty);
      await fixture.close(t);
    });
  }
}
