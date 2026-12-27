import 'dart:convert';
import 'dart:io';

import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/export/markdown_exporter.dart';
import 'package:coursive/features/export/markdown_paper.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/drawer_shortcuts.dart';
import 'package:coursive/widgets/markdown_editing.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('format bar reflects the enclosing tag and is absent in read-only mode', (t) async {
    final c = TextEditingController(text: '**就绪态**');
    addTearDown(c.dispose);
    for (final readOnly in [false, true]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: MarkdownEditing(
                controller: c,
                pick: () async => null,
                readOnly: readOnly,
                builder: (menu, changed) =>
                    TextField(readOnly: readOnly, controller: c, onChanged: changed, contextMenuBuilder: menu),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.byType(TextField));
      await t.pumpAndSettle();
      c.selection = const TextSelection(baseOffset: 2, extentOffset: 5);
      await t.pump();
      final editor = t.state<EditableTextState>(find.byType(EditableText));
      editor.showToolbar();
      await t.pumpAndSettle();
      final bold = find.byKey(const ValueKey(MarkdownOp.bold));
      final italic = find.byKey(const ValueKey(MarkdownOp.italic));
      if (!readOnly) {
        expect(t.widget<IconButton>(bold).isSelected, isTrue);
        expect(t.widget<IconButton>(italic).isSelected, isFalse);
        await t.tap(italic);
        await t.pumpAndSettle();
        expect(c.text, '***就绪态***');
        editor.showToolbar();
        await t.pumpAndSettle();
        final heading = find.byKey(const ValueKey('md-heading'));
        final anchor = t.getRect(heading);
        await t.tap(heading);
        await t.pumpAndSettle();
        final choices = find.byType(PopupMenuItem<MarkdownOp>);
        expect((t.getCenter(choices.at(1)) - anchor.center).distance, lessThan(190));
        await t.tap(choices.at(1));
        await t.pumpAndSettle();
        expect(c.text, '## ***就绪态***');
      } else {
        expect(bold, findsNothing);
        expect(italic, findsNothing);
      }
      editor.hideToolbar();
      await t.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('inline highlight renders selectable text without opening a synthetic link', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: CoursiveMarkdown('==重点=='))));
    await t.pumpAndSettle();
    final highlighted = find.text('重点', findRichText: true);
    expect(highlighted, findsOneWidget);
    await t.tap(highlighted);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  test('source remains verbatim; sidecars restore offscreen ink and page filtering', () async {
    final folder = await Directory.systemTemp.createTemp('paper-');
    addTearDown(() => folder.delete(recursive: true));
    final card = StudyCard(
      id: 'md',
      type: 'text',
      layer: 'main',
      format: 'markdown',
      text: '# A\r\n\r\n  中文  \r\n',
      rect: const Rect.fromLTWH(10, 20, 380, 320),
    );
    final d = StudyDocument()..cards.add(card);
    final mark = StudyStroke(
      id: 's',
      layer: 'main',
      anchor: 'md',
      width: 2,
      color: 0xff223344,
      space: InkSpace.markdown,
      points: [const InkPoint(Offset(60, 2380), .27)],
    );
    d.strokes.add(mark);
    d.paperScroll['md'] = 800;
    Future<ExportSnapshot> capture() => ExportSnapshot.capture(
      d,
      canvasId: 'a',
      title: 'b',
      asset: (_) async => Uint8List(0),
      conversation: (_) async => {},
    );
    final shot = await capture();
    expect(shot.cards.single.bounds.height, greaterThan(1200));
    expect(shot.strokes.single.points.first.p, const Offset(40, 1246));
    await const MarkdownExporter().write(shot, folder, 'lesson');
    File f(String ext) => File('${folder.path}/lesson.$ext');
    expect(await f('md').readAsBytes(), utf8.encode(card.text));
    expect(await f('ink.svg').readAsString(), contains('<svg'));
    expect(jsonDecode(await f('ink.json').readAsString())['strokes'].single, mark.json());
    final page = pdf()..page = 2;
    d.cards.add(page);
    for (int i = 1; i <= 2; i++) {
      d.strokes.add(StudyStroke.pdf(i, [const Offset(.5, .5)], id: 'p$i', documentId: page.id));
    }
    final export = await capture();
    expect(export.strokes.map((s) => s.id), ['s', 'p2']);
    expect(export.strokes.last.points.single.p, InkSurface.pdf(page, page.pageAspect).world(const Offset(.5, .5)));
  });
  test('uninitialized shortcuts seed once and explicit deletion stays empty', () async {
    SharedPreferences.setMockInitialValues({});
    final defaults = await readShortcuts('lesson');
    expect(defaults, isNotEmpty);
    expect(await readShortcuts('lesson'), defaults);
    await writeShortcuts('lesson', []);
    expect(await readShortcuts('lesson'), isEmpty);
  });
  test('prose highlight keeps math and inline or fenced equality literal', () {
    const input = '==重点==\n`x == y == z`\n```\n==literal==\n```\n~~~c\n==c==\n~~~\n\$a==b==c\$';
    expect(prepareMarkdown(input), input.replaceFirst('==重点==', '[重点](coursive-highlight:mark)'));
  });
  test('IME composition, list continuation, headings and inline formatting', () {
    const t = TextEditingValue(text: '正文', selection: TextSelection(baseOffset: 0, extentOffset: 2));
    for (final (op, tag) in [
      (MarkdownOp.bold, '**'),
      (MarkdownOp.italic, '*'),
      (MarkdownOp.highlight, '=='),
      (MarkdownOp.strike, '~~'),
      (MarkdownOp.code, '`'),
    ]) {
      final result = markdownEdit(t, op)!;
      expect(result.text, '$tag正文$tag');
      expect(markdownEdit(result, op), t);
      expect(markdownEdit(t.copyWith(composing: const TextRange(start: 0, end: 2)), op), isNull);
    }
    expect(markdownEdit(t, MarkdownOp.h3)!.text, '### 正文');
    expect(markdownEdit(markdownEdit(t, MarkdownOp.indent)!, MarkdownOp.outdent)!.text, t.text);
    expect(
      markdownEdit(
        const TextEditingValue(text: '1. abc', selection: TextSelection.collapsed(offset: 6)),
        MarkdownOp.newline,
      )!.text,
      '1. abc\n2. ',
    );
  });
  testWidgets('Ctrl+B is a single undo step and [[ consumes only its trigger', (t) async {
    final c = TextEditingController(text: 'test');
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownEditing(
            controller: c,
            pick: () async => const MarkdownLink('A', 'coursive://canvas/b/c'),
            builder: (menu, changed) => TextField(controller: c, contextMenuBuilder: menu, onChanged: changed),
          ),
        ),
      ),
    );
    await t.tap(find.byType(TextField));
    c.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyB);
    expect(c.text, '**test**');
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(c.text, 'test');
    await t.enterText(find.byType(TextField), 'test [[');
    await t.pump();
    expect(c.text, 'test [A](coursive://canvas/b/c)');
  });
  testWidgets('identical chips report their own exact edit offsets', (t) async {
    const link = '[pink](coursive://canvas/a/b)';
    int? start;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoursiveMarkdown(
            '$link $link',
            onRef: (_) {},
            onEditRef: (i, raw, label, url, jump, anchor) {
              start = i;
            },
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.longPress(find.byType(RefChip).last);
    expect(start, link.length + 1);
  });
  testWidgets('full paper is laid out independently from viewport height', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('body'))));
    final c = StudyCard(
      id: 'md',
      type: 'text',
      layer: 'main',
      format: 'markdown',
      text: List.filled(42, '### heading').join('\n\n'),
      rect: const Rect.fromLTWH(0, 0, 280, 140),
    );
    late Future<PaperLayout> task;
    await t.runAsync(() async {
      task = renderPaper(t.element(find.text('body')), c);
    });
    await t.pump();
    final result = await t.runAsync(() => task.timeout(const Duration(seconds: 15)));
    expect(result!.height, greaterThan(1000));
    expect(result.tiles.length, greaterThan(1));
  });
}
