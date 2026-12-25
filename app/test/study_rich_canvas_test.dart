import 'package:coursive/features/library/markdown_focus_reader.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_viewport_culling.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;

StudyCard _reader(int i, String text) => StudyCard(
  id: 'card-$i',
  type: 'text',
  layer: 'main',
  format: 'markdown',
  title: 'NLP $i',
  text: text,
  rect: Rect.fromLTWH(450 + 2200.0 * i, 200, 490, 320),
);

void main() {
  test(
    'dense scene counts visible expanded rich text at the weight boundary',
    () {
      final doc = StudyDocument();
      final first = _reader(0, 'a' * 8000);
      final second = _reader(1, 'b' * 7999);
      doc.cards.addAll([first, second]);
      expect(studyDenseScene(doc), isFalse);
      second.text += 'x';
      expect(studyDenseScene(doc), isTrue);
      second.collapsed = true;
      expect(studyDenseScene(doc), isFalse);
      second.collapsed = false;
      second.format = 'text';
      expect(studyDenseScene(doc), isFalse);
      second.format = 'markdown';
      doc.layers.first.visible = false;
      expect(studyDenseScene(doc), isFalse);
    },
  );

  test('structured math and tables contribute weight below the card count threshold', () {
    final doc = StudyDocument();
    doc.cards.add(
      StudyCard(
        id: 'explanation',
        type: 'explanation',
        layer: 'main',
        rect: const Rect.fromLTWH(0, 0, 300, 300),
        blocks: [
          StudyBlock(type: 'paragraph', text: 'p' * 15000),
          StudyBlock(type: 'math', text: 'a+b'),
          StudyBlock(type: 'table', rows: List.filled(8, ['x', 'y'])),
        ],
      ),
    );
    expect(studyDenseScene(doc), isTrue);
    doc.cards.single.blocks.removeLast();
    expect(studyDenseScene(doc), isFalse);
  });

  test('short cards and ink retain their existing count thresholds', () {
    final doc = StudyDocument();
    doc.cards.addAll(List.generate(31, (i) => _reader(i, 'short')));
    expect(studyDenseScene(doc), isFalse);
    doc.cards.add(_reader(31, 'short'));
    expect(studyDenseScene(doc), isTrue);
    doc.cards.clear();
    StudyStroke stroke(int i) =>
        StudyStroke(id: 's$i', layer: 'main', points: [], color: 0, width: 1);
    doc.strokes.addAll(List.generate(511, stroke));
    expect(studyDenseScene(doc), isFalse);
    doc.strokes.add(stroke(511));
    expect(studyDenseScene(doc), isTrue);
  });

  testWidgets(
    'Android pans and pinches twelve long Markdown readers with a bounded snapshot',
    (t) async {
      final paragraph = 'Attention 权重与上下文。' * 140;
      final text =
          '## Attention\n\n'
          r'$$Q K^T / \sqrt{d}$$'
          '\n\n| Q | K |\n|---|---|\n| 1 | 2 |\n\n$paragraph';
      final doc = StudyDocument()
        ..camera = Offset.zero
        ..zoom = 1
        ..cards.addAll(List.generate(12, (i) => _reader(i, text)));
      final api = fixture.FixtureApi(doc.json());
      api.responses['${api.canvasPath('lec:fixture')}/reading/card/card-0'] =
          {'bookmark': null};
      final key = await fixture.open(t, api);
      final live = key.currentState!.document!;
      await t.tap(find.byKey(const ValueKey('study-tool-pan')));
      await t.pumpAndSettle();
      final card = find.byKey(const ValueKey('study-card/card-0'));
      final body = find
          .descendant(of: card, matching: find.byType(CoursiveMarkdown))
          .first;
      final initialBody = t.widget(body);
      final world = find
          .ancestor(
            of: card,
            matching: find.byWidgetPredicate(
              (w) => w is SnapshotWidget && w.mode == SnapshotMode.permissive,
            ),
          )
          .first;
      bool frozen() =>
          t.widget<SnapshotWidget>(world).controller.allowSnapshotting;
      expect(frozen(), isFalse);
      expect(find.byKey(const ValueKey('study-card/card-11')), findsNothing);
      const origin = Offset(1150, 740);
      final pan = await t.startGesture(origin);
      await pan.moveBy(const Offset(-225, 0));
      await t.pump();
      await t.pump();
      expect(live.camera.dx, lessThan(-192));
      expect(frozen(), isTrue);
      final size = t.getSize(world);
      final scale = MediaQuery.devicePixelRatioOf(t.element(world));
      expect(
        size.width * size.height * scale * scale,
        lessThanOrEqualTo(1.25 * 1024 * 1024 + 1),
      );
      expect(size.longestSide * scale, lessThanOrEqualTo(3072));
      expect(t.widget(body), same(initialBody));
      await pan.up();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 350));
      expect(frozen(), isFalse);
      expect(t.widget(body), same(initialBody));

      final left = await t.startGesture(const Offset(900, 720), pointer: 2);
      final right = await t.startGesture(const Offset(1100, 720), pointer: 3);
      await right.moveBy(const Offset(70, 0));
      await t.pump();
      await t.pump();
      expect(live.zoom, greaterThan(1));
      expect(frozen(), isTrue);
      await right.up();
      await left.up();
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 350));
      expect(frozen(), isFalse);
      expect(t.widget(body), same(initialBody));
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      await t.tap(
        find.descendant(
          of: card,
          matching: find.byTooltip(l10n.studyOpenMaterial),
        ),
      );
      await t.pumpAndSettle();
      final reader = t.widget<MarkdownFocusReader>(
        find.byType(MarkdownFocusReader),
      );
      expect(reader.document.body, text);
      await fixture.close(t);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
