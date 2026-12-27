import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/features/player/pdf_dock.dart';

import 'package:coursive/features/study_canvas/study_canvas_papers.dart';
import 'package:coursive/features/library/notebooks.dart';

import 'support/shell_fixture.dart' as shell;
import 'support/pdf_dock.dart' show TestPDF;

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/core/reference_navigation.dart';
import 'package:coursive/core/study_reference.dart';

import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_canvas_surface.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';

import 'support/study_canvas.dart' as fixture;

const bookId = '0123456789abcdef0123456789abcdef';
const assetDir = 'notebooks/$bookId/study-assets/abc';

class _NotebookApi extends fixture.FixtureApi {
  _NotebookApi() : super(StudyDocument().json());
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    expect(path, '/api/canvases/$bookId/document');
    return doc;
  }

  @override
  Future<dynamic> put(String path, Object body) async {
    expect(path, '/api/canvases/$bookId/document');
    return doc = {
      ...body as Map<String, dynamic>,
      'revision': (doc['revision'] as int) + 1,
      'base_hash': 'saved',
    };
  }
}

class _ForkApi extends _NotebookApi {
  final forks = <List<String>>[];
  String? fault;
  @override
  Future<dynamic> unifiedSearch(
    String q, {
    String? canvasId,
    String? packId,
    int limit = 40,
  }) async => [
    {'kind': 'card', 'canvas_id': bookId, 'card_id': 'self', 'title': '本画布'},
    {'kind': 'note', 'note_id': 'n1', 'title': '笔记'},
    {
      'kind': 'card',
      'canvas_id': 'lec:one',
      'canvas_title': '第一节',
      'card_id': 'figure',
      'title': '页表图',
    },
  ];
  @override
  Future<dynamic> forkCard(
    String id,
    String sourceCanvasId,
    String sourceCardId,
  ) async {
    forks.add([id, sourceCanvasId, sourceCardId]);
    return {
      'objects': [
        {
          'id': 'copy',
          'type': 'text',
          'layer': 'main',
          'x': 0,
          'y': 0,
          'w': 200,
          'h': 120,
          'title': '页表图',
          'text': '页表',
          'origin': {
            'canvas_id': 'lec:one',
            'card_id': 'figure',
            'revision': 3,
            'forked_at': 1,
          },
        },
      ],
      'strokes': [
        {
          'id': 'ink',
          'layer': 'main',
          'anchor': 'copy',
          'tool': 'pen',
          'color': 0xff333333,
          'width': 2,
          'points': [
            [10, 20, .5],
          ],
        },
        if (fault == 'malformed') {'id': 'bad', 'points': 'truncated'},
        if (fault == 'duplicate') {
          'id': 'ink',
          'layer': 'main',
          'anchor': 'copy',
          'tool': 'pen',
          'color': 0xff333333,
          'width': 2,
          'points': [[15, 25, .6]],
        },
      ],
    };
  }
}

class _MemoryApi extends _NotebookApi {
  final patches = <List<Object>>[];
  @override
  Future<dynamic> canvasMemory(String id) async => {
    'cards': {
      'card': {
        'summary': '页表映射',
        'mastery': 'learning',
        'open_questions': ['为什么分级？'],
      },
    },
  };
  @override
  Future<dynamic> patchCardMemory(
    String id,
    String card,
    Map<String, dynamic> changes,
  ) async => patches.add([id, card, changes]);
}

class _RetryPaper extends TestPDF {
  bool writable = false;
  @override
  Future<void> save() async {
    if (!writable) throw FileSystemException('synthetic write failure');
    await super.save();
  }
}

void main() {
  testWidgets(
    'notebook back arrow closes the route even with a source bookmark',
    (t) async {
      final (api, _) = await shell.pump(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => openNotebook(context, bookId, '笔记'),
            child: const Text('打开笔记'),
          ),
        ),
      );
      api.doc =
          (StudyDocument()
                ..cards = [
                  StudyCard(
                    id: 'src',
                    type: 'text',
                    layer: 'main',
                    title: '原文',
                    rect: const Rect.fromLTWH(50, 150, 300, 200),
                  ),
                  StudyCard(
                    id: 'pin',
                    type: 'text',
                    layer: 'main',
                    title: '回答',
                    generation: 'canvas-turn:q:a',
                    rect: const Rect.fromLTWH(420, 180, 400, 240),
                    sources: [
                      StudyAnchor(
                        id: 'object-src',
                        objectId: 'src',
                        kind: 'text',
                      ),
                    ],
                  ),
                ])
              .json();
      await t.tap(find.text('打开笔记'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('返回原文'));
      await t.pumpAndSettle();
      expect(find.text('返回上一视图'), findsOneWidget);
      await t.tap(find.byTooltip('返回').first);
      await t.pumpAndSettle();
      expect(find.text('打开笔记'), findsOneWidget);
      expect(find.byType(StudyCanvas), findsNothing);
    },
  );

  test('offscreen PDF with unsaved ink retries before eviction', () async {
    final papers = StudyCanvasPapers(), pdf = _RetryPaper();
    final lease = papers.acquire('source', 'notes', () async => pdf);
    await lease.document;
    pdf.strokes.add(StudyStroke.pdf(1, [Offset.zero, const Offset(.5, .5)]));
    await lease.release();
    expect(await papers.flushIdle(), isFalse);
    expect(pdf.cache.existsSync(), isTrue);
    final next = papers.acquire(
      'source',
      'notes',
      () => throw StateError('reopened unsaved copy'),
    );
    expect(await next.document, same(pdf));
    pdf.writable = true;
    await next.release();
    expect(pdf.savedCount, 1);
    expect(pdf.cache.existsSync(), isFalse);
    await papers.close();
  });

  test('a PDF and expanded page release one shared native copy after saving its last stroke', () async {
    final copies = <TestPDF>[];
    final papers = StudyCanvasPapers();
    StudyPaperLease acquire() => papers.acquire('source', 'output', () async {
      final pdf = TestPDF();
      copies.add(pdf);
      return pdf;
    });
    final first = acquire(), second = acquire();
    final pdf = await first.document;
    expect(await second.document, same(pdf));
    pdf.strokes.add(StudyStroke.pdf(1, [Offset.zero, const Offset(.3, .6)]));
    await first.release();
    expect(pdf.cache.existsSync(), isTrue);
    await second.release();
    expect(pdf.savedCount, 1);
    expect(pdf.cache.existsSync(), isFalse);
    final reopened = acquire();
    expect(await reopened.document, isNot(same(pdf)));
    expect(copies.length, 2);
    await reopened.release();
    await papers.close();
  });

  testWidgets('card memory edits send only what changed', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load(), api = _MemoryApi();
    final doc = StudyDocument()..zoom = 1;
    doc.cards.add(
      StudyCard(
        id: 'card',
        type: 'text',
        layer: 'main',
        title: '页表',
        text: '页表',
        rect: const Rect.fromLTWH(300, 200, 360, 220),
      ),
    );
    api.doc = doc.json();
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              api: api,
              id: bookId,
              name: 'Test',
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await t.pumpAndSettle();
    await t.tap(find.text('卡片记忆'));
    await t.pumpAndSettle();
    expect(find.text('页表映射'), findsOneWidget);
    await t.tap(find.text('已掌握'));
    await t.pump();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(api.patches, [
      [
        bookId,
        'card',
        {'mastery': 'mastered'},
      ],
    ]);
    await t.pumpWidget(const SizedBox());
  });

  for (final invalid in ['capacity', 'malformed', 'duplicate']) {
    testWidgets('a $invalid fork leaves the entire destination untouched', (t) async {
      final api = _ForkApi()..fault = invalid;
      final key = await fixture.open(t, api, notebookId: bookId);
      final d = key.currentState!.document!;
      if (invalid == 'capacity') {
        // Use valid, offscreen strokes. The incoming card contributes one point.
        final points = List.filled(1000, const InkPoint(Offset(6000, 8000), .5));
        d.strokes.addAll([
          for (var i = 0; i < 500; i++)
            StudyStroke(id: 'legacy-$i', layer: 'main', points: points, width: 1, color: 0xff333333),
        ]);
      }
      final before = (d.cards.length, d.strokes.length, d.inkPointCount, d.debugUndoDepth, d.edit);
      await t.tap(find.byIcon(Icons.more_horiz));
      await t.pumpAndSettle();
      await t.tap(find.text('从其他画布添加卡片…'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, '页表');
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      await t.tap(find.text('页表图'));
      await t.pumpAndSettle();
      expect(api.forks, hasLength(1));
      expect((d.cards.length, d.strokes.length, d.inkPointCount, d.debugUndoDepth, d.edit), before);
      await fixture.close(t);
    });
  }

  testWidgets('a card added from another canvas keeps its origin', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load(), api = _ForkApi();
    final opened = <CoursiveRef>[];
    final key = GlobalKey<StudyCanvasState>();
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      Provider<OpenReference>.value(
        value: (context, ref, {lectureId = '', onSeek, onPlay}) =>
            opened.add(ref),
        child: MaterialApp(
          theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
          home: Scaffold(
            body: StudyCanvasSurface(
              prefs: prefs,
              child: StudyCanvas.notebook(
                key: key,
                api: api,
                id: bookId,
                name: 'Test',
                onBack: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.more_horiz));
    await t.pumpAndSettle();
    await t.tap(find.text('从其他画布添加卡片…'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, '页表');
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(find.text('本画布'), findsNothing);
    expect(find.text('笔记'), findsNothing);
    await t.tap(find.text('页表图'));
    await t.pumpAndSettle();
    expect(api.forks, [
      [bookId, 'lec:one', 'figure'],
    ]);
    final d = key.currentState!.document!;
    final card = d.cards.single;
    expect(card.origin?.canvasId, 'lec:one');
    expect(card.json()['origin'], {
      'canvas_id': 'lec:one',
      'card_id': 'figure',
      'revision': 3,
      'forked_at': 1,
    });
    final ink = d.strokes.single;
    expect(ink.anchor, card.id);
    expect(ink.points.single.p - card.rect.topLeft, const Offset(10, 20));
    await t.tap(find.byIcon(Icons.more_horiz_rounded).first);
    await t.pumpAndSettle();
    await t.tap(find.text('打开来源卡片'));
    await t.pumpAndSettle();
    final ref = opened.single as CanvasRef;
    expect(
      [ref.canvasId, ref.cardId, ref.notebook],
      ['lec:one', 'figure', false],
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('Android canvas recovery uses the document picker', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    final canvasKey = GlobalKey<StudyCanvasState>();
    const channel = MethodChannel('coursive/android');
    final messenger = tester.binding.defaultBinaryMessenger;
    final exports = <File>[];
    var save = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'saveAs');
      expect(call.arguments['name'], '学习画布-$bookId.json');
      expect(call.arguments['mime'], 'application/json');
      final exported = File(call.arguments['path'] as String);
      expect(
        jsonDecode(exported.readAsStringSync()),
        canvasKey.currentState!.document!.json(),
      );
      exports.add(exported);
      return save;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              key: canvasKey,
              api: _NotebookApi(),
              id: bookId,
              name: 'Canvas',
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> export() async {
      await tester.runAsync(() => canvasKey.currentState!.exportRecovery());
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(exports.last.existsSync(), isFalse);
    }

    await export();
    expect(find.text(l10n.studyRecoverySaved), findsNothing);
    save = true;
    await export();
    expect(find.text(l10n.studyRecoverySaved), findsOneWidget);
    expect(exports, hasLength(2));
    expect(exports.first.path, isNot(exports.last.path));
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  Future<void> checkPaper(WidgetTester t, {required bool dense}) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load(), api = _NotebookApi();
    final tmp = await t.runAsync(
      () => Directory.systemTemp.createTemp('coursive-card-test-'),
    );
    addTearDown(() => tmp!.deleteSync(recursive: true));
    final opened = Completer<String>.sync();
    final pdf = TestPDF();
    final doc = StudyDocument()..zoom = 1;
    if (dense) {
      for (var i = 0; i < 512; i++) {
        doc.strokes.add(
          StudyStroke(
            id: 'line$i',
            layer: 'main',
            color: 0xff000000,
            width: 2,
            points: [InkPoint(Offset(i.toDouble(), 760), .5)],
          ),
        );
      }
    }
    doc.cards.add(
      StudyCard(
        id: 'slides',
        type: 'pdfdoc',
        layer: 'main',
        title: 'Lecture.pdf',
        source: '$assetDir/source.pdf',
        path: '$assetDir/page-1.png',
        pageAspect: 1.2,
        rect: const Rect.fromLTWH(220, 180, 580, 420),
        page: 1,
        pageCount: 4,
      ),
    );
    api.doc = doc.json();
    final canvasKey = GlobalKey<StudyCanvasState>();
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              key: canvasKey,
              api: api,
              id: bookId,
              name: 'Canvas',
              pdfLibraryRoot: tmp!.path,
              openCanvasPDF: (src, out) async {
                opened.complete(out);
                return pdf;
              },
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    // Start the reader on the real event loop so recursive directory IO
    // can complete before the next simulated frame.
    final output = await t.runAsync(() async {
      await t.pump();
      final path = await opened.future.timeout(const Duration(seconds: 5));
      // Drain the real microtasks that pass the PDF lease to FutureBuilder.
      await Future<void>.delayed(Duration.zero);
      return path;
    });
    expect(output, endsWith('courseware/Lecture · 批注版.pdf'));
    expect(File(output!).parent.existsSync(), isTrue);
    await t.pump();
    final reader = find.descendant(
      of: find.byKey(const ValueKey('study-card/slides')),
      matching: find.byType(PDFDock),
    );
    expect(reader, findsOneWidget);
    final list = find.descendant(of: reader, matching: find.byType(ListView));
    final before = canvasKey.currentState!.document!.camera;
    await t.drag(list, const Offset(0, -210), kind: PointerDeviceKind.touch);
    await t.pump(const Duration(seconds: 1));
    expect(canvasKey.currentState!.document!.camera, before);
    final pos = t
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    expect(pos.pixels, greaterThan(100));
    expect(pdf.strokes, isEmpty);
    // Zooming far out and coming back in a single
    // pinch must preserve both the open paper and its scroll position.
    final readerState = t.state(reader);
    final scrollBefore = pos.pixels;
    final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
    const focus = Offset(970, 510);
    await pad.panZoomStart(focus);
    await pad.panZoomUpdate(focus, scale: .25);
    await t.pump();
    expect(t.state(reader), same(readerState));
    expect(pos.pixels, closeTo(scrollBefore, .01));
    expect(readerState.mounted, isTrue);
    await pad.panZoomUpdate(focus, scale: 1);
    await pad.panZoomEnd();
    await t.pumpAndSettle();
    expect(t.state(reader), same(readerState));
    expect(pos.pixels, closeTo(scrollBefore, .01));
    final marker = find.byKey(const ValueKey('study-pen-4'));
    final listener = t.renderObject(find.byKey(const ValueKey('study-input')));
    for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.stylus]) {
      final tool = kind == PointerDeviceKind.mouse
          ? find.byKey(const ValueKey('study-pen-1'))
          : marker;
      final hit = t.hitTestOnBinding(t.getCenter(tool)).path;
      expect(hit.any((entry) => identical(entry.target, listener)), isFalse);
      final pick = await t.startGesture(t.getCenter(tool), kind: kind);
      await pick.up();
      await t.pumpAndSettle();
    }
    expect(pdf.strokes, isEmpty);
    expect(canvasKey.currentState!.document!.strokes, hasLength(doc.strokes.length));
    final offset = pos.pixels;
    await t.dragFrom(
      t.getCenter(list),
      const Offset(30, 15),
      kind: PointerDeviceKind.stylus,
    );
    await t.pump();
    expect(pdf.strokes.length, 1);
    await t.pump(const Duration(milliseconds: 650));
    expect(pdf.savedCount, 1);
    final mark = pdf.strokes.single;
    expect(mark.marker && mark.square, isTrue);
    expect(
      mark.color,
      const Color(0xffffd34f).withValues(alpha: .35).toARGB32(),
    );
    expect(mark.width, greaterThan(.003));
    expect(canvasKey.currentState!.document!.strokes, hasLength(doc.strokes.length));
    expect(pos.pixels, offset);
    await t.tap(find.byTooltip('PDF 视图'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '左右翻页'));
    await t.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);
    expect(
      canvasKey.currentState!.document!.cards.single.json()['pdf_paged'],
      true,
    );
    await t.tap(find.byTooltip('PDF 视图'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(CheckedPopupMenuItem<String>, '上下滚动'));
    await t.pumpAndSettle();
    expect(
      find.descendant(of: reader, matching: find.byType(ListView)),
      findsOneWidget,
    );
    await t.pump(const Duration(seconds: 2));
    final activeScroll = t
        .state<ScrollableState>(
          find.descendant(of: list, matching: find.byType(Scrollable)),
        )
        .position;
    final actual = canvasKey.currentState!.document!;
    final center = t.getCenter(list);
    final savedOffset = activeScroll.pixels;
    // The dock and paper share ownership of the same touch sequence.
    await t.sendEventToBinding(
      PointerHoverEvent(position: center, kind: PointerDeviceKind.stylus),
    );
    await t.dragFrom(center, const Offset(0, -60));
    await t.pump();
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    await t.pump(const Duration(milliseconds: 160));
    final palm = await t.startGesture(center, pointer: 701);
    await palm.moveBy(const Offset(0, -35));
    await palm.moveBy(const Offset(0, -28));
    expect(activeScroll.pixels, greaterThan(savedOffset));
    final pen = await t.startGesture(
      center,
      pointer: 702,
      kind: PointerDeviceKind.stylus,
    );
    await t.pump();
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    expect(t.state<PDFDockState>(reader).writing, isTrue);
    await pen.moveBy(const Offset(38, 4));
    await pen.up();
    await palm.up();
    expect(pdf.strokes, hasLength(2));
    final next = await t.startGesture(
      center,
      pointer: 703,
      kind: PointerDeviceKind.stylus,
    );
    expect(t.state<PDFDockState>(reader).writing, isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(t.state<PDFDockState>(reader).writing, isFalse);
    await next.up();
    expect(pdf.strokes, hasLength(2));
    await t.pump(const Duration(milliseconds: 160));
    final reference = pdf.strokes.last;
    final hand = await t.startGesture(center, pointer: 704);
    await hand.moveBy(const Offset(0, -35));
    await hand.moveBy(const Offset(0, -28));
    await t.pump(const Duration(milliseconds: 35));
    expect(activeScroll.pixels, greaterThan(savedOffset));
    final nib = await t.startGesture(
      center,
      pointer: 705,
      kind: PointerDeviceKind.stylus,
    );
    await t.pump();
    await nib.moveBy(const Offset(38, 4));
    await nib.up();
    await hand.up();
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    expect(pdf.strokes, hasLength(3));
    expect(pdf.strokes.last.page, reference.page);
    expect(pdf.strokes.last.points.first.p, reference.points.first.p);
    expect(pdf.strokes.last.points.last.p, reference.points.last.p);
    await t.pump(const Duration(milliseconds: 160));
    final a = await t.startGesture(center - const Offset(60, 0), pointer: 51);
    final b = await t.startGesture(center + const Offset(60, 0), pointer: 52);
    await t.pump();
    await a.moveBy(const Offset(-30, -20));
    await b.moveBy(const Offset(30, 20));
    await t.pump();
    expect(actual.zoom, greaterThan(1.45));
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    await a.up();
    final release = actual.camera;
    await b.moveBy(const Offset(24, 12));
    await t.pump();
    expect(
      (actual.camera - release - const Offset(24, 12)).distance,
      lessThan(.001),
    );
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    await b.up();
    await t.pumpAndSettle();
    final finish = await t.createGesture(kind: PointerDeviceKind.trackpad);
    await finish.panZoomStart(focus);
    await finish.panZoomUpdate(focus, scale: .12);
    await t.pump();
    await finish.panZoomEnd();
    await t.pumpAndSettle();
    expect(t.state(reader), same(readerState));
    expect(activeScroll.pixels, closeTo(savedOffset, 1));
    // Offscreen eviction remains enabled even when a small paper is retained.
    const empty = Offset(180, 600);
    await finish.panZoomStart(empty);
    await finish.panZoomUpdate(empty, pan: const Offset(-3600, 0));
    await finish.panZoomEnd();
    await t.pumpAndSettle();
    expect(find.byType(PDFDock, skipOffstage: false), findsNothing);
    await t.pumpWidget(const SizedBox());
  }

  testWidgets(
    'PDF scroll and ink stay inside the canvas card',
    (t) => checkPaper(t, dense: false),
  );
  testWidgets(
    'dense pinch reversals preserve PDF readers and scroll position',
    (t) => checkPaper(t, dense: true),
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets('draw, pan and reopen a notebook without a lecture player', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load(), api = _NotebookApi();
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    Future<StudyCanvasState> open() async {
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
                id: bookId,
                name: 'Test',
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      return key.currentState!;
    }

    final state = await open();
    expect(state.document!.cards, isEmpty);
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final pen = await t.startGesture(
      const Offset(500, 360),
      kind: PointerDeviceKind.stylus,
    );
    await pen.moveBy(const Offset(75, 64));
    await pen.up();
    await t.pump(const Duration(seconds: 1));
    expect(state.document!.strokes, isNotEmpty);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pump();
    final before = state.document!.camera;
    await t.dragFrom(const Offset(800, 420), const Offset(90, -70));
    final camera = state.document!.camera;
    expect(camera, isNot(before));
    expect(await state.flush(), true);
    final n = state.document!.strokes.length;
    await t.pumpWidget(const SizedBox());
    final reopened = await open();
    expect(reopened.document!.strokes.length, n);
    // The view comes back from this device, not from the shared document.
    expect(reopened.document!.camera, camera);
    expect(api.doc['camera'], isNull);
    await t.pumpWidget(const SizedBox());
  });
}
