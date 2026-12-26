import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;

void main() {
  const body = 'Select these words in a text card';
  for (final tool in ['pen', 'highlighter', 'eraser']) {
    testWidgets(
      '$tool owns a drag over selectable card text until selection resumes',
      (t) async {
        final board = StudyDocument()
          ..camera = Offset.zero
          ..zoom = 1
          ..cards.add(
            StudyCard(
              id: 'card',
              type: 'text',
              layer: 'main',
              title: 'Paper',
              text: body,
              rect: const Rect.fromLTWH(180, 180, 580, 260),
            ),
          );
        final key = await fixture.open(t, fixture.FixtureApi(board.json()));
        final d = key.currentState!.document!;
        final field = find.descendant(
          of: find.byKey(const ValueKey('study-card/card')),
          matching: find.byType(EditableText),
        );
        final editor = t.state<EditableTextState>(field).renderEditable;
        Offset caret(int index) => editor.localToGlobal(
          editor.getLocalRectForCaret(TextPosition(offset: index)).center,
        );
        final start = caret(1), end = caret(12);
        final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
        Offset world(Offset point) => (point - origin - d.camera) / d.zoom;
        if (tool == 'eraser') {
          d.strokes.add(
            StudyStroke(
              id: 'ink',
              layer: 'main',
              tool: 'pen',
              color: 0xff222222,
              width: 3,
              points: [
                for (var i = 0; i <= 12; i++)
                  InkPoint(world(Offset.lerp(start, end, i / 12)!), 1),
              ],
            ),
          );
          d.changed();
          await t.pump();
        }
        Future<void> drag() async {
          final mouse = await t.startGesture(
            start,
            kind: ui.PointerDeviceKind.mouse,
          );
          for (var i = 1; i <= 12; i++) {
            await mouse.moveTo(Offset.lerp(start, end, i / 12)!);
            await t.pump();
          }
          await mouse.up();
          await t.pumpAndSettle();
        }

        final toolButton = find.byKey(
          ValueKey(tool == 'highlighter' ? 'study-pen-4' : 'study-tool-$tool'),
        );
        await t.tap(toolButton);
        await t.pumpAndSettle();
        await drag();
        expect(field, findsNothing);
        expect(find.text(body), findsWidgets);
        if (tool == 'eraser') {
          expect(d.strokes, isEmpty);
        } else {
          expect(d.strokes.single.tool, tool);
          expect(d.strokes.single.points.length, greaterThan(1));
        }
        await t.tap(find.byKey(const ValueKey('study-tool-select')));
        await t.pumpAndSettle();
        await drag();
        final selected = t.widget<EditableText>(field).controller.selection;
        expect(selected.textInside(body), contains('elect'));
        await t.tap(toolButton);
        await t.pumpAndSettle();
        final previousCamera = d.camera;
        await t.sendEventToBinding(
          PointerScrollEvent(position: start, scrollDelta: const Offset(0, 32)),
        );
        await t.pumpAndSettle();
        expect(d.camera, isNot(previousCamera));
        final beforeZoom = d.zoom;
        final mid =
            t.getCenter(find.byKey(const ValueKey('study-card/card'))) +
            const Offset(0, 45);
        final left = await t.startGesture(
          mid - const Offset(70, 0),
          pointer: 41,
          kind: ui.PointerDeviceKind.touch,
        );
        final right = await t.startGesture(
          mid + const Offset(70, 0),
          pointer: 42,
          kind: ui.PointerDeviceKind.touch,
        );
        await t.pump();
        await left.moveBy(const Offset(-30, 0));
        await right.moveBy(const Offset(30, 0));
        await t.pump();
        await right.up();
        await left.up();
        await t.pumpAndSettle();
        expect(d.zoom, greaterThan(beforeZoom));
        await fixture.close(t);
      },
    );
  }
}
