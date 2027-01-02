import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:coursive/features/player/pdf_dock.dart';
import 'package:coursive/features/study_canvas/model/study_document.dart';
import 'package:coursive/features/study_canvas/scope/canvas_ports.dart';
import 'package:coursive/features/study_canvas/scope/reader_ink.dart';
import 'package:coursive/features/study_canvas/selection/study_widget_card.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/pdf_dock.dart' show TestPDF;
import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

// Card faces are kept across toolbar and selection updates. These tests change
// what a face reads from outside its card and expect the canvas to follow.

class _Player extends fixture.FixturePlayer {
  bool loading = false;
  @override
  bool get mediaLoading => loading;
}

class _FolderApi extends fixture.FixtureApi {
  _FolderApi(super.doc);
  @override
  Future<Map> listCanvasFolder(String id, [String path = '', String query = '']) async => {
    'library_dir': 'materials',
    'canvas_dir': 'canvases/fixture',
    'items': <dynamic>[],
  };
}

CanvasScope _scope(WidgetTester t) => t.widget<WidgetWorkbench>(find.byType(WidgetWorkbench)).owner;

Future<void> _frames(WidgetTester t) async {
  // A loading spinner and an open player never settle.
  for (var i = 0; i < 20; i++) {
    await t.pump(const Duration(milliseconds: 50));
  }
}

Future<StateSetter> _host(WidgetTester t, StudyCanvas Function() canvas) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load();
  t.view.physicalSize = const Size(1600, 1100);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late StateSetter update;
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (_, set) {
            update = set;
            return StudyCanvasSurface(prefs: prefs, child: canvas());
          },
        ),
      ),
    ),
  );
  await _frames(t);
  return update;
}

StudyCard _card(String id, String type, double x, {String text = '', String source = '', int pages = 0}) => StudyCard(
  id: id,
  type: type,
  layer: 'main',
  format: type == 'text' ? 'text' : '',
  text: text,
  source: source,
  page: pages > 0 ? 1 : 0,
  pageCount: pages,
  rect: Rect.fromLTWH(x, 220, 560, 420),
);

void main() {
  for (final type in ['knowledge', 'pdf']) {
    testWidgets('opened $type uses the reader dock and keeps ink on its card', (t) async {
      final card = _card('page', type, 200)..pageAspect = 2;
      if (type == 'knowledge') card.blocks.add(StudyBlock(type: 'paragraph', text: 'A passage'));
      await fixture.open(t, fixture.FixtureApi((sheet()..cards.add(card)).json()));
      final s = _scope(t), d = s.document!, live = d.cardById(card.id)!;
      Finder control(String id) => find.byKey(ValueKey(id));
      Future<void> tap(Finder f) => t.tap(f).then((_) => t.pumpAndSettle());
      if (card.generated) s.scene.setCardCollapsed(live, true);
      s.reader.openMaterialReader(live);
      d.checkpoint();
      await d.undo();
      await t.pumpAndSettle();
      final handle = control('study-dock-handle-pens');
      expect(t.getCenter(handle).dy, lessThan(115));
      await t.dragFrom(t.getCenter(handle), const Offset(-790, 450));
      await t.pumpAndSettle();
      expect(t.getCenter(handle).dx, lessThan(100));
      await tap(control('study-pen-4'));
      await tap(control('study-pen-color-${0xff6254d7}'));
      await tap(find.byTooltip('笔宽 32'));
      await t.tapAt(const Offset(1200, 600));
      await t.pumpAndSettle();
      final at = t.getCenter(find.byType(ReaderInk));
      await t.tapAt(at, kind: PointerDeviceKind.stylus);
      await t.pump();
      final ink = d.strokes.single;
      expect((ink.anchor, ink.tool, ink.color), (card.id, 'highlighter', 0xff6254d7));
      expect((ink.space, ink.page), type == 'pdf' ? (InkSpace.pdf, 1) : (InkSpace.world, 0));
      expect(d.worldStroke(ink).points.first.p.dy, closeTo(card.rect.center.dy + 18, .01));
      s.tools.eraserMode = type == 'pdf' ? 'lasso' : 'stroke';
      await tap(control('study-tool-eraser'));
      final erase = await t.startGesture(at + const Offset(-30, 12), kind: PointerDeviceKind.mouse);
      await erase.moveBy(const Offset(60, 0));
      await erase.moveBy(const Offset(0, 60));
      await erase.up();
      expect(d.strokes, isEmpty);
      await t.pumpAndSettle();
      await tap(control('study-tool-select'));
      if (type == 'knowledge') expect(find.byType(SelectionArea), findsOneWidget);
      d.cards.clear();
      d.changed();
      expect(s.reader.focusedMaterial, isNull);
      await t.pumpAndSettle();
      expect(t.getCenter(handle).dy, greaterThan(1000));
      await fixture.close(t);
    });
  }

  testWidgets('the lecture card follows its player into loading, playing and fullscreen', (t) async {
    final api = fixture.FixtureApi((sheet()..cards.add(_card('lecture', 'lecture', 200))).json());
    final player = _Player()..loading = true;
    final view = GlobalKey();
    var fullscreen = false;
    final update = await _host(
      t,
      () => StudyCanvas(
        api: api,
        ctl: player,
        video: SizedBox(key: view, child: Text('fullscreen: $fullscreen')),
        panel: const SizedBox(),
        fullscreen: fullscreen,
        onClassic: () {},
        onAsk: (_) {},
        onBack: () {},
      ),
    );
    expect(find.text('fullscreen: false'), findsNothing);
    update(() => player.loading = false);
    await _frames(t);
    expect(find.text('fullscreen: false'), findsOneWidget);
    // The player page moves one keyed view between the card and the overlay.
    for (final next in [true, false]) {
      update(() => fullscreen = next);
      await _frames(t);
      expect(t.takeException(), isNull);
      expect(find.text('fullscreen: $next'), findsOneWidget);
    }
    await fixture.close(t);
  });

  testWidgets('a card added during an import gets its action back afterwards', (t) async {
    await fixture.open(t, fixture.FixtureApi(sheet().json()));
    final s = _scope(t);
    bool enabled() {
      final action = find.descendant(of: find.byTooltip(l10n.canvasPdfExpand), matching: find.byType(InkWell));
      return t.widget<InkWell>(action.first).onTap != null;
    }

    s.update(() => s.repository.importing = true);
    s.document!
      ..cards.add(_card('deck', 'pdfdoc', 200, source: 'deck.pptx', pages: 3))
      ..changed();
    await _frames(t);
    expect(enabled(), isFalse);
    s.update(() => s.repository.importing = false);
    await _frames(t);
    expect(enabled(), isTrue);
    await fixture.close(t);
  });

  testWidgets('linking a passage underlines it in the source card', (t) async {
    final d = sheet()
      ..cards.addAll([_card('from', 'text', 180, text: 'Alpha beta'), _card('to', 'text', 780, text: 'Target')]);
    await fixture.open(t, fixture.FixtureApi(d.json()));
    bool underlined() => t.widgetList<SelectableText>(find.byType(SelectableText)).any((w) {
      final spans = w.textSpan?.children?.whereType<TextSpan>() ?? const <TextSpan>[];
      return spans.any((span) => span.style?.decoration == TextDecoration.underline);
    });
    expect(underlined(), isFalse);
    final link = {
      'id': 'link',
      'relation': 'define',
      'preview': 'Target',
      'source': {'kind': 'text', 'card': 'from', 'start': 0, 'end': 5, 'quote': 'Alpha'},
      'target': {'kind': 'card', 'card': 'to'},
    };
    _scope(t).document!
      ..connections.add(StudyConnection.fromJson({'id': 'link', 'from': 'from', 'to': 'to', 'anchor_link': link}))
      ..changed();
    await t.pumpAndSettle();
    expect(underlined(), isTrue);
    await fixture.close(t);
  });

  testWidgets('PDF pages follow the pen and eraser on the canvas and in the reader', (t) async {
    final root = (await t.runAsync(() => Directory.systemTemp.createTemp('coursive-tools-')))!;
    addTearDown(() => root.deleteSync(recursive: true));
    File('${root.path}/book.pdf').writeAsStringSync('pdf');
    final book = _card('book', 'pdfdoc', 200, source: 'book.pdf', pages: 2)..pdfColumn = 'book';
    final page = _card('page', 'pdf', 800, source: 'book.pdf', pages: 2)..pdfColumn = 'book';
    final api = _FolderApi((sheet()..cards.addAll([book, page])).json());
    await t.runAsync(() async {
      await _host(
        t,
        () => StudyCanvas.notebook(
          api: api,
          id: 'fixture',
          name: 'Notebook',
          pdfLibraryRoot: root.path,
          openCanvasPDF: (_, _) async => TestPDF(),
          onBack: () {},
        ),
      );
      for (var i = 0; i < 100 && find.byType(PDFDock).evaluate().length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await t.pump();
      }
    });
    final s = _scope(t);
    List<PDFDock> docks() => t.widgetList<PDFDock>(find.byType(PDFDock)).toList();
    expect(docks(), hasLength(2));
    s.tools.pickPen(0);
    await _frames(t);
    expect(docks().map((dock) => dock.erasing), everyElement(isFalse));
    s.tools.quickPen(color: 0xff6254d7, width: 6);
    await _frames(t);
    expect(docks().map((dock) => dock.inkColor.toARGB32() & 0xffffff), everyElement(0x6254d7));
    s.tools.chooseTool(StudyTool.eraser);
    await _frames(t);
    expect(docks().map((dock) => dock.erasing), everyElement(isTrue));

    s.reader.openMaterialReader(s.document!.cardById('book')!);
    await _frames(t);
    bool erasing() => docks().singleWhere((dock) => !dock.embedded).erasing;
    expect(erasing(), isFalse);
    expect(find.byKey(const ValueKey('dock-pens')), findsOneWidget);
    for (final label in [l10n.pdfDockPen, l10n.pdfCardEraser]) {
      expect(find.descendant(of: find.byType(PDFDock), matching: find.byTooltip(label)), findsNothing);
    }
    for (final next in [true, false]) {
      await t.tap(find.byKey(ValueKey(next ? 'study-tool-eraser' : 'study-tool-pen')));
      await _frames(t);
      expect(erasing(), next);
    }
    await fixture.close(t);
  });
}
