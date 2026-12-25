import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:coursive/features/study_canvas/pdf_selection.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_pdf.dart' as pdf;

const _boxes = [
  {'start': 0, 'end': 4, 'x': .2, 'y': .3, 'w': .2, 'h': .1},
  {'start': 5, 'end': 6, 'x': .5, 'y': .3, 'w': .1, 'h': .1},
];

class _Api extends pdf.PDFApi {
  _Api() : super((sheet()..cards.add(pdf.pdf())).json());
  bool stale = false, scan = false;
  String? replacement;
  int? returnedCount;
  @override
  Future<dynamic> studyPDFPage(String id, String source, int page) async => {
    ...pdf.page(page),
    'boxes': scan ? [] : _boxes,
    'count': returnedCount ?? 3,
    'text': scan ? '' : replacement ?? 'Page $page',
  };
  @override
  Future<dynamic> studyContext(String id, Map<String, dynamic> query) async {
    selection = query;
    return {
      'sources': [
        {
          'anchor': {
            'id': 'object-pdf',
            'kind': 'pdf',
            'objectId': 'pdf',
            'document_id': 'study-assets/book/source.pdf',
            'fingerprint': sha256.convert(utf8.encode('Page 2')).toString(),
            'page': 2,
            'start': 0,
            'end': 6,
            'quote': stale ? 'Edited' : 'Page 2',
          },
        },
      ],
    };
  }
}

Future<void> _select(WidgetTester t) async {
  final surface = find.byKey(const ValueKey('pdf-selection/pdf/2'));
  final box = t.renderObject<RenderBox>(surface);
  Offset at(double x) =>
      box.localToGlobal(Offset(x * box.size.width, .35 * box.size.height));
  final g = await t.startGesture(at(.25), kind: PointerDeviceKind.mouse);
  await g.moveTo(at(.4));
  await t.pump();
  await g.moveTo(at(.55));
  await g.up();
  await t.pumpAndSettle();
}

void main() {
  test('native glyphs preserve occurrence and UTF-16 offsets, drift rejects the alignment', () {
    final boxes = alignPdfBoxes('🌱 go go', [
      for (final word in ['🌱', 'go', 'go']) {'text': word},
    ]);
    expect(boxes.map((b) => b['start']), [0, 3, 6]);
    expect(
      alignPdfBoxes('go now', [
        {'text': 'go'},
      ]),
      isEmpty,
    );
  });
  testWidgets('backwards drag excludes the extra paper margin', (t) async {
    const key = ValueKey('pdf-selection/pdf/2');
    await t.pumpWidget(MaterialApp(home: SizedBox.expand(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(80, 60, 120, 140),
        child: PdfTextSurface(
          key: key, cardId: 'pdf', page: 2,
          load: () async => PdfTextGeometry('Page 2', _boxes),
          toolbar: (value, at, close) => Center(child: Text(value.quote)),
          unavailable: (_) => fail('page unavailable'),
        ),
      ),
    )));
    expect(t.getRect(find.byKey(key)), const Rect.fromLTWH(80, 60, 600, 400));
    Future<void> dragTo(double x) async {
      final g = await t.startGesture(const Offset(410, 200), kind: PointerDeviceKind.mouse);
      await g.moveTo(const Offset(340, 200));
      await t.pump();
      await g.moveTo(Offset(x, 200));
      await g.up();
      await t.pumpAndSettle();
    }
    await dragTo(60);
    expect(find.text('Page 2'), findsNothing);
    await dragTo(220);
    expect(find.text('Page 2'), findsOneWidget);
  });
  test('drag endpoints stay on the sheet at every zoom', () {
    final geometry = PdfTextGeometry('Page 2', _boxes);
    for (final scale in [.25, 1.0, 3.5]) {
      final paper = const Size(600, 400) * scale;
      for (final to in const [Offset(-1, 0), Offset(600, 140), Offset(330, 400)]) {
        expect(geometry.select('book', 14, paper, const Offset(330, 140) * scale, to * scale), isNull);
      }
      expect(
        geometry
            .select(
              'book',
              14,
              paper,
              const Offset(330, 140) * scale,
              const Offset(140, 140) * scale,
            )
            ?.quote,
        'Page 2',
      );
      expect(
        geometry.select(
          'book',
          14,
          paper,
          const Offset(630, 140) * scale,
          const Offset(150, 140) * scale,
        ),
        isNull,
      );
    }
  });
  testWidgets(
    'rotated, scaled sheet selects through its local transform and ignores pen input',
    (t) async {
      var loads = 0;
      for (final turns in [0, 1, 2, 3]) {
        await t.pumpWidget(
          MaterialApp(
            home: Center(
              child: Transform.scale(
                scale: 1.25,
                child: RotatedBox(
                  quarterTurns: turns,
                  child: SizedBox(
                    width: 300,
                    height: 200,
                    child: PdfTextSurface(
                      key: const ValueKey('pdf-selection/pdf/2'),
                      cardId: 'pdf',
                      page: 2,
                      load: () async {
                        loads++;
                        return PdfTextGeometry('Page 2', _boxes);
                      },
                      toolbar: (value, at, close) => Center(
                        child: TextButton(
                          onPressed: close,
                          child: Text(value.quote),
                        ),
                      ),
                      unavailable: (_) => fail('page unavailable'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.drag(
          find.byType(PdfTextSurface),
          const Offset(30, 0),
          kind: PointerDeviceKind.stylus,
        );
        expect(find.text('Page 2'), findsNothing);
        if (turns == 0) expect(loads, 0);
        await _select(t);
        expect(find.text('Page 2'), findsOneWidget);
        await t.tap(find.text('Page 2'));
        await t.pumpAndSettle();
      }
    },
  );
  testWidgets(
    'verified PDF aside persists with its source and jumps back after reopen',
    (t) async {
      final api = _Api();
      final key = await fixture.open(t, api);
      await _select(t);
      await t.tap(find.text(l10n.studyPdfAnnotate));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      expect(d.cards.last.passageNote, isTrue);
      expect(d.cards.last.sources.single.page, 2);
      expect(d.cards.last.sources.single.quote, 'Page 2');
      expect(api.selection?['object_pages'], {'pdf': 2});
      await t.enterText(find.byType(TextField).last, 'my annotation');
      await t.pump();
      await key.currentState!.flush();
      await fixture.close(t);
      final saved = StudyDocument.fromJson(api.doc);
      expect(saved.cards.last.text, 'my annotation');
      saved.cards.first.page = 1;
      api.doc = saved.json();
      final reopened = await fixture.open(t, api);
      await t.tap(find.byTooltip(l10n.studyBackToPassage).first);
      await t.pumpAndSettle();
      expect(reopened.currentState!.document!.cards.first.page, 2);
      await fixture.close(t);
    },
  );
  for (final damage in ['changed quote', 'shifted text', 'missing page', 'removed sheet']) {
    testWidgets('stale PDF anchor refuses $damage without navigating', (t) async {
      final api = _Api();
      final key = await fixture.open(t, api);
      await _select(t);
      await t.tap(find.text(l10n.studyPdfAnnotate));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'keep me');
      await t.pump();
      await key.currentState!.flush();
      await fixture.close(t);
      final saved = StudyDocument.fromJson(api.doc);
      final card = saved.cards.first;
      card.page = damage == 'changed quote' ? 2 : 1;
      card.textBoxes = [];
      card.text = 'Old text';
      if (damage == 'changed quote') api.replacement = 'Edited';
      if (damage == 'shifted text') api.replacement = 'Page 2 on a different sheet';
      if (damage == 'missing page') card.pageCount = 1;
      if (damage == 'removed sheet') api.returnedCount = 2;
      api.doc = saved.json();
      final reopened = await fixture.open(t, api);
      await t.tap(find.byTooltip(l10n.studyBackToPassage).first);
      await t.pumpAndSettle();
      expect(find.textContaining(l10n.studyEvidenceStale), findsWidgets);
      final current = reopened.currentState!.document!.cards.first;
      expect(current.page, card.page);
      expect(current.text, isNot(api.replacement));
      await fixture.close(t);
    });
  }
  testWidgets(
    'linked excerpt and its edge undo together, stale quotes do not write',
    (t) async {
      final api = _Api()..stale = true;
      final key = await fixture.open(t, api);
      final d = key.currentState!.document!;
      await _select(t);
      await t.tap(find.text(l10n.studyPdfLink));
      await t.pumpAndSettle();
      expect(d.cards, hasLength(1));
      api.stale = false;
      await _select(t);
      await t.tap(find.text(l10n.studyPdfLink));
      await t.pumpAndSettle();
      expect(d.cards.last.text, 'Page 2');
      expect(d.connections, hasLength(1));
      d.undo();
      expect(d.cards, hasLength(1));
      expect(d.connections, isEmpty);
      await fixture.close(t);
    },
  );
  testWidgets('ask attaches the selected page and quote without a screenshot', (
    t,
  ) async {
    final api = _Api();
    await fixture.open(t, api);
    await _select(t);
    await t.tap(find.text(l10n.studyPdfAsk));
    await t.pumpAndSettle();
    expect(api.selection?['object_pages'], {'pdf': 2});
    expect(api.selection?['selection'], {
      'object_id': 'pdf',
      'start': 0,
      'end': 6,
    });
    expect(
      find.descendant(
        of: find.byType(InputChip),
        matching: find.textContaining('Page 2'),
      ),
      findsOneWidget,
    );
    expect(api.uploadedSnapshot, isNull);
    await fixture.close(t);
  });
  testWidgets(
    'scans offer guidance and the ink tool removes the selection layer',
    (t) async {
      final api = _Api()..scan = true;
      await fixture.open(t, api);
      await _select(t);
      expect(find.textContaining(l10n.studyPdfScanHint), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      expect(find.byType(PdfTextSurface), findsNothing);
      await fixture.close(t);
    },
  );
}
