import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/study_canvas/reference_picker.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/widgets/markdown_editing.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

import 'support/study_canvas.dart' as fixture;

class _Player extends Fake implements LecturePlayer {
  @override
  String get lectureId => 'lecture';
  @override
  List<Bookmark> get bookmarks => [
    Bookmark({'label': 'chapter', 't_ms': 83417}),
  ];
  @override
  List<Slide> get slides => [
    Slide({'idx': 4, 't_sec': 45}),
  ];
  @override
  String slideUrl(Slide s) => 'http://127.0.0.1:9/thumb';
}

class _Api extends Fake implements Api {
  @override
  Future<dynamic> listCanvases({String? packId, String? query, int? limit, int? offset}) async => [];
  @override
  Future<dynamic> unifiedSearch(String q, {String? canvasId, String? packId, int limit = 40}) async => [
    {'kind': 'card', 'canvas_id': 'remote', 'card_id': 'c', 'title': 'foreign'},
  ];
}

class _DelayedApi extends _Api {
  final matches = Completer<List<Map>>();
  bool failListing = false;

  @override
  Future<dynamic> listCanvases({String? packId, String? query, int? limit, int? offset}) async {
    if (failListing) throw StateError('private failure');
    return [
      for (final i in [1, 2]) {'id': 'c$i', 'title': '$query workspace $i'},
    ];
  }

  @override
  Future<dynamic> unifiedSearch(String q, {String? canvasId, String? packId, int limit = 40}) => matches.future;

  @override
  Future<dynamic> studyCanvas(String id) async {
    final doc = StudyDocument()
      ..cards.add(
        StudyCard(
          id: 'inside',
          type: 'text',
          layer: 'main',
          title: 'inside $id',
          rect: const Rect.fromLTWH(0, 0, 240, 160),
        ),
      );
    final snapshot = doc.json();
    doc.dispose();
    return snapshot;
  }
}

void main() {
  testWidgets('rebinding a chip keeps its label and the next tap opens its new target', (t) async {
    final doc = StudyDocument()
      ..cards.addAll([
        StudyCard(
          id: 'paper',
          type: 'text',
          layer: 'main',
          format: 'markdown',
          rect: const Rect.fromLTWH(120, 120, 620, 420),
          title: 'paper',
          text: 'Read [term](coursive://canvas/fixture/old)',
        ),
        StudyCard(
          id: 'new',
          type: 'text',
          layer: 'main',
          title: 'new destination',
          rect: const Rect.fromLTWH(7600, 260, 340, 240),
        ),
      ]);
    addTearDown(doc.dispose);
    final key = await fixture.open(t, fixture.FixtureApi(doc.json()), notebook: true);
    await t.longPress(find.byType(RefChip));
    await t.pumpAndSettle();
    await t.tap(find.text('重新绑定'));
    await t.pumpAndSettle();
    await t.tap(find.text('new destination'));
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    expect(d.cardById('paper')!.text, contains('[term](coursive://canvas/fixture/new'));
    await t.tap(find.byType(RefChip));
    await t.pumpAndSettle();
    final area = Offset.zero & t.getSize(find.byKey(const ValueKey('study-input')));
    expect(area.contains(d.camera + d.cardById('new')!.rect.center * d.zoom), isTrue);
    await fixture.close(t);
  });

  testWidgets('late card search keeps the keyboard on the same remote canvas', (t) async {
    final api = _DelayedApi();
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
    final result = pickReference(t.element(find.text('home')), api);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('canvas-reference-search')), 'new');
    await t.pump(const Duration(milliseconds: 220));
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    api.matches.complete([
      {'kind': 'card', 'canvas_id': 'a', 'card_id': 'b', 'title': 'late card'},
    ]);
    await t.pumpAndSettle();
    expect(find.text('late card'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('inside c2'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    final target = CoursiveRef.parse((await result)!.url) as CanvasRef;
    expect((target.canvasId, target.cardId), ('c2', 'inside'));
  });

  testWidgets('new search immediately clears old canvases and retries only the failed source', (t) async {
    final api = _DelayedApi();
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
    final result = pickReference(t.element(find.text('home')), api);
    await t.pumpAndSettle();
    expect(find.text(' workspace 1'), findsOneWidget);
    api.failListing = true;
    await t.enterText(find.byKey(const ValueKey('canvas-reference-search')), 'next');
    await t.pump();
    expect(find.text(' workspace 1'), findsNothing);
    await t.pump(const Duration(milliseconds: 220));
    await t.pumpAndSettle();
    expect(find.textContaining('private failure'), findsNothing);
    api.failListing = false;
    await t.tap(find.byKey(const ValueKey('retry/canvases')));
    await t.pumpAndSettle();
    expect(find.text('next workspace 1'), findsOneWidget);
    api.matches.complete([
      {'kind': 'card', 'canvas_id': 'a', 'card_id': 'b', 'title': 'late card'},
    ]);
    await t.pumpAndSettle();
    await t.tap(find.text('late card'));
    await t.pumpAndSettle();
    expect((await result)!.url, 'coursive://canvas/a/b');
  });

  test('portal handle keeps its original PDF page and crop', () {
    const url = 'coursive://canvas/far/source?kind=pdf&page=4&rect=0.1,0.2,0.3,0.4';
    final c = StudyCard(
      id: 'portal',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(0, 0, 200, 200),
      portal: url,
    );
    final target = CoursiveRef.parse(cardLink('home', c).url) as CanvasRef;
    expect(target.canvasId, 'far');
    expect(target.page, 4);
    expect(target.locator!.region, const Rect.fromLTWH(.1, .2, .3, .4));
  });
  testWidgets('lecture thumbnail and precise bookmark keep only a Coursive URI', (t) async {
    MarkdownLink? result;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                result = await pickReference(ctx, _Api(), player: _Player());
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    await t.tap(find.textContaining('chapter'));
    await t.pumpAndSettle();
    expect((CoursiveRef.parse(result!.url) as TimeRef).startMs, 83417);
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('PPT'));
    await t.pumpAndSettle();
    expect(result!.url, 'coursive://slide/lecture/4');
  });
  testWidgets('drag a remote hit out of the picker onto the original caret', (t) async {
    final text = TextEditingController();
    addTearDown(text.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => MarkdownEditing(
              controller: text,
              pick: () => pickReference(ctx, _Api(), canvas: 'home'),
              builder: (menu, changed) => TextField(
                key: const ValueKey('editor'),
                controller: text,
                onChanged: changed,
                contextMenuBuilder: menu,
              ),
            ),
          ),
        ),
      ),
    );
    final field = find.byKey(const ValueKey('editor'));
    final to = t.getCenter(field);
    await t.enterText(field, 'body [[');
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'foreign');
    await t.pump(const Duration(milliseconds: 250));
    await t.pumpAndSettle();
    final start = t.getCenter(find.byType(ReferenceHandle));
    final drag = await t.startGesture(start);
    await drag.moveBy(const Offset(-40, 0));
    await t.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await drag.moveTo(to);
    await t.pump();
    await drag.up();
    await t.pumpAndSettle();
    expect(text.text, 'body [foreign](coursive://canvas/remote/c)');
  });
}
