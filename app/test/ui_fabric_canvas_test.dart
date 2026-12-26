import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/study_canvas/canvas_config.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_ui_fabric_bridge.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_parser.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';

import 'support/study_canvas.dart' as fixture;

const source = '🌳 before\n```ui:steps\n1. Focus | Formula\n```\nAfter';
StudyCard card() => StudyCard(
  id: 'study',
  type: 'text',
  format: 'markdown',
  layer: 'main',
  rect: const Rect.fromLTWH(170, 120, 460, 440),
  text: source,
);

void main() {
  test(
    'v9 response storage filters saved and projected state independently',
    () {
      final c = card();
      final hash = fabricBlocks(c.text).single.hash;
      var writes = 0;
      final store = CanvasCardFabricStateStore(c, () => writes++);
      store.write(c.id, hash, 'steps', '1');
      store.write(c.id, hash, 'bad.key', 'x');
      store.write(c.id, hash, 'input', '界' * 171);
      expect(writes, 1);
      final saved = StudyCard.fromJson(c.json());
      expect(saved.text, source);
      expect(saved.contentText, source);
      expect(saved.text.indexOf('After'), source.indexOf('After'));
      expect(
        CanvasCardFabricStateStore(saved, () {}).snapshot(c.id, hash)['steps'],
        '1',
      );
      saved.text = 'edited';
      expect(saved.json()['responses'], isEmpty);
      expect(StudyDocument.currentFormatVersion, 10);
    },
  );
  test(
    'live response quota is reclaimed before save or another interaction',
    () {
      final c = card()..responses['0'] = 'exercise';
      final store = CanvasCardFabricStateStore(c, () {});
      for (var i = 0; i < 70; i++) {
        c.text = source.replaceFirst('Focus', 'Focus $i');
        final hash = fabricBlocks(c.text).single.hash;
        store.write(c.id, hash, 'steps', '$i');
        expect(store.snapshot(c.id, hash)['steps'], '$i');
      }
      c.json();
      expect(c.responses, hasLength(2));
      c.text = 'plain';
      c.json();
      expect(c.responses, {'0': 'exercise'});
    },
  );

  testWidgets('view source and filter work without persisting to a locked card', (
    t,
  ) async {
    final c = card()
      ..text =
          '$source\n\n| a | b |\n|---|---|\n${List.generate(8, (i) => '| row$i | $i |').join('\n')}';
    var changes = 0;
    final host = UiFabricContext(
      UiFabricSurface.canvas,
      scopeId: c.id,
      store: CanvasCardFabricStateStore(
        c,
        () => changes++,
        editable: () => false,
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: CoursiveMarkdown(c.text, fabric: host),
          ),
        ),
      ),
    );
    await t.tap(find.byIcon(Icons.more_horiz_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('查看源码'));
    await t.pumpAndSettle();
    expect(find.byType(SelectableText), findsOneWidget);
    await t.enterText(find.byType(TextField), 'row3');
    await t.pumpAndSettle();
    expect(find.text('row3', findRichText: true), findsWidgets);
    expect(find.text('row0', findRichText: true), findsNothing);
    expect(c.responses, isEmpty);
    expect(changes, 0);
  });

  test('whole-answer promotion strips only chat metadata and migrates state', () {
    const answer =
        '```ui:steps\n1. Focus | Test [[e:e1]]\n```\n```ui:actions\n- ask: More\n```[[next:ask]]';
    final c = card()..text = studyCanvasAnswer(answer);
    final b = fabricBlocks(answer).first;
    final store = UiFabricSessionStore()..write('turn', b.hash, 'steps', '1');
    migrateFabricState(c, store, 'turn');
    expect(c.responses.values.single, '1');
    expect(c.text, contains('ui:steps'));
    expect(c.text, isNot(contains('ui:actions')));
    expect(c.text, isNot(contains('[[')));
  });
  testWidgets(
    'only the selection tool outside a pinch or snapshot is interactive',
    (t) async {
      final c = card();
      final store = CanvasCardFabricStateStore(c, () {});
      for (final tool in StudyTool.values) {
        for (final flags in [(true, false), (false, true), (false, false)]) {
          final host = UiFabricContext(
            UiFabricSurface.canvas,
            scopeId: c.id,
            store: store,
            interactive: canvasFabricInteractive(
              tool,
              pinching: flags.$1,
              snapshotting: flags.$2,
            ),
          );
          await t.pumpWidget(
            MaterialApp(
              home: Scaffold(body: CoursiveMarkdown(c.text, fabric: host)),
            ),
          );
          await t.tapAt(t.getCenter(find.text('Focus', findRichText: true)));
          await t.pumpAndSettle();
          expect(
            c.responses.isNotEmpty,
            tool == StudyTool.select && !flags.$1 && !flags.$2,
          );
          c.responses.clear();
        }
      }
    },
  );
  for (final lasso in [false, true]) {
    testWidgets(
      'canvas question attaches just the ${lasso ? "enclosed block" : "chosen step"} without sending',
      (t) async {
        final doc = StudyDocument()
          ..zoom = 1
          ..camera = Offset.zero
          ..cards.add(card());
        await fixture.open(t, fixture.FixtureApi(doc.json()));
        final focus = find.text('Focus', findRichText: true);
        if (lasso) {
          await t.tap(find.byKey(const ValueKey('study-tool-region')));
          await t.pumpAndSettle();
          await t.tap(find.byTooltip('自由套索'));
          await t.pumpAndSettle();
          final rect = t.getRect(focus).inflate(8);
          final pen = await t.startGesture(
            rect.topLeft,
            kind: PointerDeviceKind.stylus,
          );
          for (final p in [
            rect.topRight,
            rect.bottomRight,
            rect.bottomLeft,
            rect.topLeft,
          ]) {
            await pen.moveTo(p);
            await t.pump();
          }
          await pen.up();
          await t.pumpAndSettle();
          await t.tap(find.text('问 AI').last);
        } else {
          expect(find.text('此步不懂'), findsOneWidget);
          await t.tap(focus);
          await t.pumpAndSettle();
          expect(find.text('此步不懂'), findsNothing);
          await t.tap(focus);
          await t.pumpAndSettle();
          await t.tap(find.text('此步不懂'));
        }
        await t.pumpAndSettle();
        final chip = find.byType(InputChip);
        expect(
          find.descendant(
            of: chip,
            matching: find.textContaining(
              lasso ? 'ui:steps' : 'Focus | Formula',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: chip, matching: find.textContaining('before')),
          findsNothing,
        );
        expect(
          t
              .widget<TextField>(find.byKey(const ValueKey('drawer-input')))
              .controller!
              .text,
          isEmpty,
        );
        await fixture.close(t);
      },
    );
  }
  testWidgets(
    'stylus marks the paper through the component without revealing a step',
    (t) async {
      final doc = StudyDocument()
        ..zoom = 1
        ..camera = Offset.zero
        ..cards.add(card());
      final key = await fixture.open(t, fixture.FixtureApi(doc.json()));
      final start = t.getCenter(find.text('Focus', findRichText: true));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final pen = await t.startGesture(start, kind: PointerDeviceKind.stylus);
      await pen.moveBy(const Offset(50, 12));
      await pen.up();
      await t.pumpAndSettle();
      final saved = key.currentState!.document!;
      expect(saved.strokes, isNotEmpty);
      expect(saved.cards.first.responses, isEmpty);
      await fixture.close(t);
    },
  );
}
