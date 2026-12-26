import 'package:coursive/core/api.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/study_canvas/reference_picker.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/widgets/markdown_editing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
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
