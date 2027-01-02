// Office previews use the daemon even where PDFs use the native viewer.
import 'dart:convert';
import 'dart:typed_data';

import 'package:coursive/features/study_canvas/model/study_document.dart';
import 'package:coursive/features/study_canvas/model/study_transform.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'package:crypto/crypto.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_pdf.dart';

String _previewFile(String source, int page) =>
    'spaces/test/canvases/board/.study-cache/${sha256.convert(utf8.encode(source))}/page-$page-a1b2c3d4e5f6.png';

class _Api extends PDFApi {
  _Api(super.doc);
  final pages = <String>[];
  String? openedFolder, uploadedTo;

  @override
  Future<Map> listCanvasFolder(String id, [String path = '', String query = '']) async {
    openedFolder = id;
    throw StateError('Original moved');
  }

  @override
  Future<dynamic> importStudyAsset(String id, String name, Stream<List<int>> data, int length) async {
    expectSync(await data.single, [1]);
    uploadedTo = id;
    return {
      'objects': [
        StudyCard(
          id: 'word',
          layer: 'main',
          type: 'pdfdoc',
          rect: const Rect.fromLTWH(0, 0, 600, 486),
          title: name,
          source: 'materials/$name',
          page: 1,
          pageCount: 3,
          pageAspect: 1.5,
          text: 'Page 1',
        ).json(),
      ],
    };
  }

  @override
  Future<dynamic> studyPDFPage(String id, String source, int number) async {
    expectSync(source, uploadedTo == null ? 'materials/进程.pptx' : 'materials/notes.DOCX');
    pages.add('$number');
    return {
      ...page(number),
      'file': _previewFile(source, number),
      'count': 3,
      'boxes': [
        {'start': 0, 'end': 6, 'x': .2, 'y': .3, 'w': .4, 'h': .1},
      ],
    };
  }
}

void main() {
  test('only a real PDF is native', () {
    StudyCard card(String source, [String type = 'pdfdoc']) =>
        StudyCard(id: 'c', type: type, layer: 'main', rect: Rect.zero, source: source);
    for (final ext in ['PPTX', 'ppt', 'doc', 'DocX']) {
      expect(card('materials/a.$ext').officeSource, isTrue);
      expect(card('materials/a.$ext').nativePdf, isFalse);
    }
    expect(card('materials/a.ppt', 'pdf').officeSource, isTrue);
    expect(card('materials/a.pptx.pdf').nativePdf, isTrue);
    expect(card('materials/a.pptx', 'text').officeSource, isFalse);
  });

  test('a replacement can shrink or grow a document without leaving an invalid page', () {
    final card = pdf()..source = 'materials/notes.docx';
    card.showPage({...page(1), 'count': 1});
    expect((card.page, card.pageCount), (1, 1));
    card.showPage({...page(1), 'count': 5});
    expect((card.page, card.pageCount), (1, 5));
    for (final value in [null, 0, -1, 2.5, '3']) {
      card.showPage({...page(1), 'count': value});
      expect(card.pageCount, 5);
    }
  });

  testWidgets('expanding a deck saves each cached page with its Office original', (t) async {
    final deck = pdf()..source = 'materials/进程.pptx';
    deck.path = _previewFile(deck.source, deck.page);
    final api = _Api((sheet()..cards.add(deck)).json());
    final key = await fixture.open(t, api);
    await t.tap(find.byTooltip(l10n.canvasPdfExpand));
    await t.pumpAndSettle();
    expect(await key.currentState!.flush(), isTrue);
    final saved = StudyDocument.fromJson(api.doc).pdfPages(deck.id);
    expect(saved.map((c) => (c.type, c.page, c.path, c.source)), [
      for (var n = 1; n <= 3; n++) ('pdf', n, _previewFile(deck.source, n), deck.source),
    ]);
    // Pictures never load here, as on a device that has not drawn these pages.
    // Each is asked for once more, and the saved card keeps its path.
    expect(api.pages.where((n) => n == '1').length, 2);
    expect(find.text(l10n.canvasPdfPageFailed), findsWidgets);
    await t.tap(find.text(l10n.canvasPdfReload).first);
    await t.pumpAndSettle();
    expect(api.pages.length, greaterThan(4));
    expect(key.currentState!.document!.pdfPages(deck.id).first.path, _previewFile(deck.source, 1));
    await fixture.close(t);
  });

  Future<GlobalKey<StudyCanvasState>> openNotebook(WidgetTester t, _Api api) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    t.view.physicalSize = const Size(1600, 1100);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final key = GlobalKey<StudyCanvasState>();
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              key: key,
              api: api,
              id: 'fixture',
              name: 'Canvas',
              pdfLibraryRoot: '/nonexistent',
              openCanvasPDF: (_, _) async => fail('a deck reached the native PDF viewer'),
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return key;
  }

  testWidgets('a legacy path-only Office card opens the original without requesting a preview', (t) async {
    final legacy = StudyCard(
      id: 'legacy',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(40, 180, 380, 116),
      generation: 'office-original',
      path: 'materials/notes.docx',
      text: 'Legacy text',
    );
    final api = _Api((sheet()..cards.add(legacy)).json());
    final key = await openNotebook(t, api);
    await t.tap(find.text(l10n.coursewareOpenOriginal));
    await t.pumpAndSettle();
    expect(api.openedFolder, 'fixture');
    expect(api.pages, isEmpty);
    expect(key.currentState!.document!.cards.single.text, legacy.text);
    await fixture.close(t);
  });

  testWidgets('a deck pages, and undo returns to the slide before', (t) async {
    final deck = StudyCard(
      id: 'deck',
      type: 'pdfdoc',
      layer: 'main',
      rect: const Rect.fromLTWH(40, 180, 600, 486),
      title: '进程.pptx',
      source: 'materials/进程.pptx',
      page: 1,
      pageCount: 3,
      pageAspect: 1.5,
      text: 'Page 1',
    );
    final api = _Api((sheet()..cards.add(deck)).json());
    final key = await openNotebook(t, api);
    Finder shown(int n) => find.byWidgetPredicate((w) {
      final image = w is Image ? w.image : null;
      final source = image is ResizeImage ? image.imageProvider : image;
      return source is NetworkImage && source.url.contains('page-$n-a1b2c3d4e5f6.png');
    });
    expect(shown(1), findsOneWidget);
    expect(api.pages, ['1']);
    await t.tap(find.byTooltip(l10n.pdfCardNext));
    await t.pumpAndSettle();
    expect(shown(2), findsOneWidget);
    final d = key.currentState!.document!;
    expect((d.cards.single.page, d.cards.single.text), (2, 'Page 2'));
    await d.undo();
    await t.pumpAndSettle();
    expect((d.cards.single.page, d.cards.single.text), (1, 'Page 1'));
    expect(shown(2), findsNothing);
    expect(shown(1), findsOneWidget);
    await t.tap(find.byTooltip(l10n.studyCardMore).first);
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.coursewareOpenOriginal));
    await t.pumpAndSettle();
    expect(api.openedFolder, 'fixture');
    await fixture.close(t);
  });

  for (final notebook in [false, true]) {
    final id = notebook ? 'nb:fixture' : 'lec:fixture';
    testWidgets('drop Word on $id, select text, write on page 2 and frame a picture', (t) async {
      final api = _Api(sheet().json());
      final key = await fixture.open(t, api, notebookId: notebook ? id : null);
      const point = Offset(500, 300);
      t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
        DropDoneDetails(
          files: [
            DropItemFile.fromData(Uint8List.fromList([1]), path: 'notes.DOCX'),
          ],
          localPosition: point,
          globalPosition: point,
        ),
      );
      await t.pumpAndSettle();
      expect(api.uploadedTo, id);
      final d = key.currentState!.document!, card = d.cards.single;
      expect(card.officeSource, isTrue);
      await t.tap(find.byTooltip(l10n.pdfCardNext));
      await t.pumpAndSettle();
      expect((card.page, card.text, card.textBoxes.length), (2, 'Page 2', 1));
      final page = t.getRect(find.byKey(ValueKey('pdf-selection/${card.id}/2')));
      Offset at(double x, double y) => page.topLeft + Offset(page.width * x, page.height * y);
      await t.dragFrom(at(.25, .35), Offset(page.width * .3, 0), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(find.text(l10n.studyPdfAsk), findsOneWidget);
      expect(find.text(l10n.studyPdfAnnotate), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      await t.dragFrom(at(.25, .5), const Offset(80, 30), kind: PointerDeviceKind.stylus);
      await t.pumpAndSettle();
      final ink = d.strokes.single;
      expect((ink.space, ink.anchor, ink.page), (InkSpace.pdf, card.id, 2));
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip(l10n.pdfCardPrevious));
      await t.pumpAndSettle();
      expect(d.strokeVisible(ink), isFalse);
      final g = await t.startGesture(at(.25, .55), kind: PointerDeviceKind.touch);
      await t.pump(kLongPressTimeout + kPressTimeout);
      await g.moveTo(at(.4, .6));
      await t.pump();
      await g.moveTo(at(.65, .8));
      await t.pump();
      await g.up();
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('study-selection-bar')), findsOneWidget);
      await t.tap(find.text(l10n.studyAskAI).last);
      await t.pumpAndSettle();
      expect(api.selection?['objects'], [card.id]);
      expect(api.selection?['object_pages'], {card.id: 1});
      final region = ((api.selection?['selection'] as Map)['region'] as List).cast<double>();
      expect(
        Rect.fromLTWH(region[0], region[1], region[2], region[3]),
        rectMoreOrLessEquals(const Rect.fromLTWH(.25, .55, .4, .25), epsilon: .01),
      );
      await fixture.close(t);
    });
  }
}
