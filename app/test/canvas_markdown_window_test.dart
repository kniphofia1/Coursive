import 'package:coursive/features/study_canvas/anchor_graph.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/markdown_selection.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyDocument _scene() {
  final d = sheet()
    ..zoom = .11
    ..camera = const Offset(760, 530);
  for (var i = 0; i < 26; i++) {
    final id = 'md$i';
    final title = 'Chapter $i';
    final text = List.generate(
      22,
      (n) => '## 第 $n 节\n\n**重点** 内容 $n 介绍系统的调用，以及等待与运行。\n\n- 说明 $n\n- 对比 $n',
    ).join('\n\n');
    d.cards.add(
      StudyCard(
        id: id,
        type: 'text',
        layer: 'main',
        format: 'markdown',
        title: title,
        rect: Rect.fromLTWH((i % 6 - 3) * 500.0, (i ~/ 6 - 2) * 380.0, 440, 320),
        text: i < 23
            ? title
            : i == 25
            ? '$text\n\n## Last chapter\n\nUnique final lesson'
            : text,
      ),
    );
    d.strokes.add(
      StudyStroke(
        id: 'ink$i',
        layer: 'main',
        anchor: id,
        space: InkSpace.markdown,
        width: 2,
        color: 0xff6334ca,
        points: [const InkPoint(Offset(20, 50), .5), const InkPoint(Offset(140, 50), .5)],
      ),
    );
  }
  d.connections.add(
    StudyConnection(
      'linked',
      'md23',
      'md24',
      '',
      anchorLink: AnchorLink(
        'edge',
        Locator.read({'kind': 'text', 'card': 'md23', 'start': 3, 'end': 6})!,
        Locator.read({'kind': 'text', 'card': 'md24', 'start': 3, 'end': 6})!,
        AnchorRelation.expand,
        'shared',
      ),
    ),
  );
  return d;
}

Finder _reader(String id) => find.byKey(PageStorageKey('study-reader/$id'));
Finder _under(Finder root, Type type) => find.descendant(of: root, matching: find.byType(type));
final _main = _reader('md25');
final _tail = find.descendant(of: _main, matching: find.textContaining('Unique final lesson', findRichText: true));

List<(String, Rect)> _visible(WidgetTester t) {
  final root = t.renderObject<RenderBox>(_main);
  final result = <(String, Rect)>[];
  for (final child in _under(_main, RichText).evaluate()) {
    final p = child.renderObject! as RenderParagraph;
    final rect = MatrixUtils.transformRect(p.getTransformTo(root), Offset.zero & p.size);
    if (rect.overlaps(Offset.zero & root.size)) {
      result.add((p.text.toPlainText(), rect));
    }
  }
  return result;
}

Future<void> _tool(WidgetTester t, String tool) async {
  await t.tap(find.byKey(ValueKey('study-tool-$tool')));
  await t.pumpAndSettle();
}

void main() {
  testWidgets('cold paper preserves visible rows and scroll, with full text for linked passages', (t) async {
    final source = _scene();
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
    final d = key.currentState!.document!;
    final c = t.widget<SingleChildScrollView>(_main).controller!;
    final end = c.position.maxScrollExtent;
    expect(_tail, findsOneWidget);
    final original = <double, List<(String, Rect)>>{};
    for (final offset in [0.0, 182.0, 931.0, end, 305.0]) {
      c.jumpTo(offset);
      await t.pumpAndSettle();
      original[offset] = _visible(t);
    }
    c.jumpTo(0);
    await t.pumpAndSettle();
    await _tool(t, 'pan');
    final reader = t.element(_main);
    expect(_under(_main, SliverGptMarkdown), findsOneWidget);
    expect(_under(_reader('md23'), SliverGptMarkdown), findsNothing);
    expect(_under(_reader('md24'), SliverGptMarkdown), findsNothing);
    expect(_tail, findsNothing);
    final first = t.element(_under(_main, RichText).first);
    for (final row in original.entries) {
      c.jumpTo(row.key);
      await t.pumpAndSettle();
      expect(t.element(_main), same(reader));
      expect(t.element(_under(_main, RichText).first), same(first));
      expect(d.paperScroll['md25'] ?? 0, closeTo(row.key, 1e-6));
      final observed = _visible(t);
      expect(observed.map((e) => e.$1), row.value.map((e) => e.$1));
      for (var i = 0; i < observed.length; i++) {
        expect(observed[i].$2, rectMoreOrLessEquals(row.value[i].$2, epsilon: 1e-6));
      }
    }
    expect(c.position.maxScrollExtent, closeTo(end, 1e-6));
    await fixture.close(t);
  });

  for (final tallFirst in [true, false]) {
    testWidgets('jump to the end with ${tallFirst ? "tall" : "short"} opening sections', (t) async {
      final source = _scene();
      addTearDown(source.dispose);
      final dense = List.generate(
        12,
        (n) => '## Long heading $n\n\n${List.filled(16, 'A long sentence about the queue.').join(' ')}',
      ).join('\n\n');
      final brief = List.generate(35, (n) => 'Item $n').join('\n\n');
      source.cards.last.text = '${tallFirst ? dense : brief}\n\n${tallFirst ? brief : dense}\n\nUnique final lesson';
      final key = await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
      final d = key.currentState!.document!;
      final c = t.widget<SingleChildScrollView>(_main).controller!;
      final end = c.position.maxScrollExtent;
      await _tool(t, 'pan');
      expect(_tail, findsNothing);
      final estimate = c.position.maxScrollExtent;
      expect(estimate, tallFirst ? greaterThan(end) : lessThan(end));
      c.jumpTo(estimate);
      await t.pumpAndSettle();
      expect(_tail, findsOneWidget);
      expect(c.position.maxScrollExtent, closeTo(end, 1e-6));
      expect(c.offset, closeTo(end, 1e-6));
      expect(d.paperScroll['md25'], closeTo(end, 1e-6));
      expect(_visible(t).last.$1, contains('Unique final lesson'));
      await fixture.close(t);
    });
  }
  testWidgets('search, mouse selection and highlighting find the same occurrence near the end', (t) async {
    final source = _scene();
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
    final d = key.currentState!.document!;
    await _tool(t, 'pan');
    expect(_tail, findsNothing);
    final c = t.widget<SingleChildScrollView>(_main).controller!;
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('canvas-command-search')), 'Unique final lesson');
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    c.jumpTo(c.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(_tail, findsOneWidget);
    final before = t.getRect(_tail);
    await _tool(t, 'select');
    expect(t.getRect(_tail), rectMoreOrLessEquals(before, epsilon: 1e-6));
    final target = t.renderObject<RenderParagraph>(_tail);
    final chars = target.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 6)).single.toRect();
    final start = target.localToGlobal(chars.centerLeft + const Offset(.2, 0));
    final end = target.localToGlobal(chars.centerRight - const Offset(.2, 0));
    final pointer = await t.startGesture(start, kind: PointerDeviceKind.mouse);
    await pointer.moveTo(Offset.lerp(start, end, .5)!);
    await t.pump();
    await pointer.moveTo(end);
    await pointer.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('mark-yellow')));
    await t.pumpAndSettle();
    final card = d.cards.last;
    final anchor = card.readingMarks.single['anchor'];
    expect(anchor['quote'], 'Unique');
    expect(anchor['start'], card.text.indexOf('Unique'));
    await _tool(t, 'pan');
    expect(_under(_main, SliverGptMarkdown), findsNothing);
    expect(t.getRect(_tail), rectMoreOrLessEquals(before, epsilon: 1e-6));
    final point = Locator.read({
      'kind': 'text',
      'card': card.id,
      'start': anchor['start'],
      'end': anchor['end'],
      'quote': 'Unique',
    })!;
    final root = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final mapped = d.passageViews[card.id]!.passageRect(point)!;
    expect((root + d.camera + mapped.center * d.zoom - Offset.lerp(start, end, .5)!).distance, lessThan(.01));
    await fixture.close(t);
  });
  testWidgets('an external citation opens the unmounted last paragraph without a prior link', (t) async {
    final source = _scene();
    addTearDown(source.dispose);
    source.connections.clear();
    source.cards.last.rect = const Rect.fromLTWH(18000, 500, 440, 320);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
    final d = key.currentState!.document!;
    final card = d.cards.last;
    await _tool(t, 'pan');
    expect(_main, findsNothing);
    final owner = t.widget<SelectableMarkdownPassage>(find.byType(SelectableMarkdownPassage).first).owner;
    const quote = 'Unique final lesson';
    final start = card.text.indexOf(quote);
    final anchor = StudyAnchor(
      id: 'external',
      objectId: card.id,
      kind: 'text',
      start: start,
      end: start + quote.length,
      quote: quote,
    );
    await owner.followEvidence({'kind': 'exact_text', 'anchor': anchor.json()});
    await t.pumpAndSettle();
    expect(_tail, findsOneWidget);
    expect(_under(_main, SliverGptMarkdown), findsNothing);
    final c = t.widget<SingleChildScrollView>(_main).controller!;
    expect(c.offset, closeTo(c.position.maxScrollExtent, 1e-6));
    expect(d.paperScroll[card.id], closeTo(c.offset, 1e-6));
    expect(_visible(t).last.$1, quote);
    await fixture.close(t);
  });

  testWidgets('switching from pan to pen retains dormant pages and the paper ink transform', (t) async {
    final source = _scene();
    addTearDown(source.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()), notebook: true);
    final d = key.currentState!.document!;
    await _tool(t, 'pan');
    final windows = find.byType(SliverGptMarkdown).evaluate().length;
    expect(windows, greaterThan(20));
    final reader = t.element(_main);
    final paper = find.byKey(const ValueKey('study-paper-ink/md25'));
    final local = d.inkOnCard('md25').single.points.first.p;
    Offset pin() => t.renderObject<RenderBox>(paper).localToGlobal(local);
    final before = pin();
    await _tool(t, 'pen');
    expect(_tail, findsNothing);
    expect(t.element(_main), same(reader));
    expect(find.byType(SliverGptMarkdown), findsNWidgets(windows));
    expect((pin() - before).distance, lessThan(1e-6));
    final c = t.widget<SingleChildScrollView>(_main).controller!;
    c.jumpTo(1280);
    await t.pumpAndSettle();
    expect((before - pin()).dy, closeTo(1280 * d.zoom, 1e-6));
    final mark = t.getCenter(_main);
    final gesture = await t.startGesture(mark, kind: PointerDeviceKind.stylus);
    await gesture.moveBy(const Offset(13, 4));
    await gesture.up();
    await t.pumpAndSettle();
    expect(d.inkOnCard('md25'), hasLength(2));
    final tip = d.inkOnCard('md25').last.points.first.p;
    final point = t.renderObject<RenderBox>(paper).localToGlobal(tip);
    expect((point - mark).distance, lessThan(.15));
    expect(c.offset, 1280);
    await fixture.close(t);
  });
}
