import 'package:coursive/features/study_canvas/anchor_graph.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
        rect: Rect.fromLTWH(
          (i % 6 - 3) * 500.0,
          (i ~/ 6 - 2) * 380.0,
          440,
          320,
        ),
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
        points: [
          const InkPoint(Offset(20, 50), .5),
          const InkPoint(Offset(140, 50), .5),
        ],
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
Finder _under(Finder root, Type type) =>
    find.descendant(of: root, matching: find.byType(type));
final _main = _reader('md25');
List<(String, Rect)> _visible(WidgetTester t) {
  final root = t.renderObject<RenderBox>(_main);
  final result = <(String, Rect)>[];
  for (final child in _under(_main, RichText).evaluate()) {
    final p = child.renderObject! as RenderParagraph;
    final rect = MatrixUtils.transformRect(
      p.getTransformTo(root),
      Offset.zero & p.size,
    );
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
  testWidgets(
    'find reads the whole source and a pen marks the same line near the end',
    (t) async {
      final source = _scene();
      addTearDown(source.dispose);
      final key = await fixture.open(
        t,
        fixture.FixtureApi(source.json()),
        notebook: true,
      );
      final d = key.currentState!.document!;
      await _tool(t, 'pan');
      final reader = t.element(_main);
      final c = t.widget<SingleChildScrollView>(_main).controller!;
      final zoom = d.zoom;
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      await t.enterText(
        find.byKey(const ValueKey('canvas-command-search')),
        'Unique final lesson',
      );
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('card/md25')), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(d.zoom, greaterThan(zoom));
      expect(t.element(_main), same(reader));
      expect(t.getCenter(_main).dx, closeTo(800, 50));
      c.jumpTo(1580);
      await t.pumpAndSettle();
      expect(c.offset, 1580);
      expect(d.paperScroll['md25'], 1580);
      final rows = _visible(t);
      await _tool(t, 'pen');
      expect(c.offset, 1580);
      expect(d.paperScroll['md25'], 1580);
      expect(_visible(t).map((e) => e.$1), rows.map((e) => e.$1));
      final mark = t.getCenter(_main);
      final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final contact = await t.startGesture(
        mark,
        kind: PointerDeviceKind.stylus,
      );
      await contact.moveBy(const Offset(30, 12));
      await contact.up();
      await t.pumpAndSettle();
      final stroke = d.strokes.last;
      expect(stroke.space, InkSpace.markdown);
      expect(stroke.anchor, 'md25');
      expect(stroke.points.first.p.dy, greaterThan(2500));
      final point = d.worldStroke(stroke).points.first.p;
      expect(
        (origin + point * d.zoom + d.camera - mark).distance,
        lessThan(.01),
      );
      await _tool(t, 'pan');
      expect(c.offset, 1580);
      expect(d.paperScroll['md25'], 1580);
      expect(_visible(t).map((e) => e.$1), rows.map((e) => e.$1));
      expect(d.inkOnCard('md25'), hasLength(2));
      await fixture.close(t);
    },
  );
}
