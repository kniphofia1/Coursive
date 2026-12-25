import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;

class _ClipboardApi extends fixture.FixtureApi {
  _ClipboardApi() : super(StudyDocument().json());
  List<int>? uploaded;
  Completer<void>? pending;
  int pages = 1;

  @override
  Future<dynamic> importStudyAsset(
    String lecture, String name, Stream<List<int>> data, int length,
  ) async {
    uploaded = await data.single;
    await pending?.future;
    return {'objects': [
      for (var i = 0; i < pages; i++)
      StudyCard(id: 'photo$i', type: 'image', layer: 'main', title: name,
        rect: const Rect.fromLTWH(0, 0, 150, 100)).json(),
    ]};
  }
}

void main() {
    final Uint8List image = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j8l8AAAAASUVORK5CYII=');
  for (final order in ['before', 'after', 'append', 'move', 'inFlight', 'resize', 'discard']) {
    testWidgets('a delayed paste survives $order without reviving deleted cards', (t) async {
      final api = _ClipboardApi()
        ..pending = Completer<void>()
        ..pages = order == 'append' ? 2 : 1;
      StudyCard text(String id) => StudyCard(
        id: id, type: 'text', layer: 'main',
        rect: const Rect.fromLTWH(180,180,260,120),
      );
      final source = StudyDocument()
        ..cards.addAll([text('a'), text('b')])
        ..connections.add(StudyConnection('ab', 'a', 'b', 'keep'));
      addTearDown(source.dispose);
      api.doc = source.json();
      final board = await fixture.open(t, api, clipboardImage: () async => image);
      final d = board.currentState!.document!;
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      await t.tap(find.text('粘贴').last);
      for (var i=0; i<12 && api.uploaded==null; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(api.uploaded, image);
      final pasted = d.cards.last.id;
      expect(d.cardById(pasted)!.generation, 'import-pending');
      final initial = d.cardById(pasted)!.rect.topLeft;
      const delta = Offset(50, 10);
      StudyTransformSession? inFlight;
      if (order == 'discard') {
        await d.undo();
      } else if (order == 'resize') {
        final slot = d.cardById(pasted)!;
        d.checkpointTransform([slot.copy()], []);
        slot.rect = initial & const Size(450, 200);
        d.changed();
      } else if (order == 'inFlight') {
        inFlight = StudyTransformSession(d, {pasted}, {}, pivot: Offset.zero)
          ..preview(translation: delta);
        addTearDown(inFlight.dispose);
      } else if (order == 'move') {
        final drag = StudyTransformSession(d, {pasted}, {}, pivot: Offset.zero)
          ..preview(translation: delta);
        expect(drag.commit(), isTrue);
        drag.dispose();
      } else if (order == 'append') {
        d.checkpointAppend();
        d.cards.add(text('copy'));
        d.changed();
      } else {
        d.checkpoint();
        d.connections.clear();
        d.cards.removeAt(0);
        d.changed();
        if (order == 'before') await d.undo();
      }
      await t.pump();
      api.pending!.complete();
      await t.pumpAndSettle();
      if (order == 'discard') {
        expect(d.cardById(pasted), isNull);
        expect(d.canUndo, isFalse);
        await fixture.close(t);
        return;
      }
      void checkImport() {
        expect(d.cardById(pasted)!.type, 'image');
        expect(d.cards.where((c) => c.type == 'image'), hasLength(api.pages));
        expect(d.cards.where((c) => c.generation == 'import-pending'), isEmpty);
      }
      checkImport();
      if (inFlight != null) {
        expect(inFlight.commit(), isTrue);
        expect(d.cardById(pasted)!.rect, (initial + delta) & const Size(150, 100));
      }
      if (order != 'before') await d.undo();
      checkImport();
      expect(d.cardById('a'), isNotNull);
      expect(d.connections.single.label, 'keep');
      expect(d.cardById('copy'), isNull);
      expect(d.debugUndoDepth, 1);
      expect(d.cardById(pasted)!.rect, initial & const Size(150, 100));
      d.redo();
      checkImport();
      if (order == 'resize') {
        expect(d.cardById(pasted)!.rect, initial & const Size(450, 200));
      } else if (order == 'move' || order == 'inFlight') {
        expect(d.cardById(pasted)!.rect, (initial + delta) & const Size(150, 100));
      } else if (order == 'append') {
        expect(d.cardById('copy'), isNotNull);
      } else {
        expect(d.cardById('a'), isNull);
        expect(d.connections, isEmpty);
      }
      await d.undo();
      await d.undo();
      expect(d.cardById(pasted), isNull);
      d.redo();
      checkImport();
      await t.pumpAndSettle();
      expect(await board.currentState!.flush(), isTrue);
      final reopened = StudyDocument.fromJson(api.doc);
      addTearDown(reopened.dispose);
      expect(reopened.cardById(pasted)!.type, 'image');
      expect(reopened.cardById(pasted)!.rect, initial & const Size(150, 100));
      expect(reopened.connections.single.label, 'keep');
      await fixture.close(t);
    });
  }

  testWidgets('Paste from the canvas menu imports image bytes as an image card', (t) async {
    final api = _ClipboardApi();
    final board = await fixture.open(t, api, clipboardImage: () async => image);
    await t.tap(find.byTooltip('画布菜单'));
    await t.pumpAndSettle();
    await t.tap(find.text('粘贴').last);
    await t.pumpAndSettle();
    final card = board.currentState!.document!.cards.single;
    expect(card.type, 'image');
    expect(card.title, endsWith('.png'));
    expect(api.uploaded, image);
    await fixture.close(t);
  });
}
