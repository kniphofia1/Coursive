import 'dart:math' as math;

import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/player/pdf_dock.dart';
import 'package:coursive/features/study_canvas/canvas_graph_actions.dart';
import 'package:coursive/features/study_canvas/study_canvas_cards.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/canvas_assistant_drawer.dart';
import 'support/pdf_dock.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

class _References extends fixture.FixtureApi {
  _References(super.doc);
  @override
  Future<dynamic> listCanvases({String? packId, String? query, int? limit, int? offset}) async => [];
}

class _Pdf extends TestPDF {
  bool fail = true;
  @override
  Future<void> save() async {
    if (fail) throw StateError('/private/filename.pdf');
    await super.save();
  }
}

void main() {
  test('section labels remain legible for light, warm and dark paper', () {
    for (final paper in [Colors.white, const Color(0xfffff6dd), const Color(0xff191b1f)]) {
      for (final tone in [Colors.amber, Colors.lightGreen, Colors.black, Colors.white, Colors.blueGrey]) {
        final background = Color.alphaBlend(tone.withValues(alpha: .08), paper);
        final foreground = sectionTitleColor(
          tone,
          background,
          paper == Colors.white ? Colors.black : Colors.white,
        );
        final a = background.computeLuminance(), b = foreground.computeLuminance();
        expect((math.max(a, b) + .05) / (math.min(a, b) + .05), greaterThanOrEqualTo(4.5));
      }
    }
  });

  testWidgets('deleted portal can rebind to a local card and undo in one step', (t) async {
    final missing = const CanvasRef('lec:fixture', 'missing').link.toString();
    final d = sheet()
      ..cards = [
        StudyCard(
          id: 'source',
          type: 'text',
          layer: 'main',
          title: 'Destination',
          text: 'Chapter A',
          rect: const Rect.fromLTWH(140, 220, 360, 240),
        ),
        StudyCard(
          id: 'p',
          type: 'text',
          layer: 'main',
          title: 'Portal',
          text: missing,
          portal: missing,
          rect: const Rect.fromLTWH(620, 220, 360, 152),
        ),
      ];
    addTearDown(d.dispose);
    final key = await fixture.open(t, _References(d.json()));
    final current = key.currentState!.document!;
    expect(find.text(l10n.canvasInvalidPortal), findsOneWidget);
    await t.tap(find.text(l10n.mdTarget));
    await t.pumpAndSettle();
    await t.tap(find.text('Destination').last);
    await t.pumpAndSettle();
    final card = current.cardById('p')!;
    expect((CoursiveRef.parse(card.portal) as CanvasRef).cardId, 'source');
    expect(card.text, card.portal);
    expect(find.text(l10n.canvasInvalidPortal), findsNothing);
    await current.undo();
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
    expect(current.cardById('p')!.portal, missing);
    expect(current.canUndo, isFalse);
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });

  testWidgets('folded section counts members and cycles do not resolve recursively', (t) async {
    final cycle = const CanvasRef('lec:fixture', 'p').link.toString();
    final d = sheet()
      ..cards = [
        StudyCard(
          id: 'p',
          type: 'text',
          layer: 'main',
          title: 'Loop',
          text: cycle,
          portal: cycle,
          rect: const Rect.fromLTWH(210, 230, 320, 142),
        ),
      ];
    addTearDown(d.dispose);
    createSection(d, {'p'}, 'Section');
    await fixture.open(t, fixture.FixtureApi(d.json()));
    expect(find.text(l10n.canvasCycle), findsOneWidget);
    await t.tap(find.byTooltip(l10n.canvasSectionClose));
    await t.pumpAndSettle();
    expect(find.text(l10n.canvasSectionCount(1)), findsOneWidget);
    expect(find.text(l10n.canvasCycle), findsNothing);
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });

  testWidgets('tablet palette stays clear of zoom and the expanded assistant', (t) async {
    await fixture.open(t, DrawerApi(sheet().json()));
    t.view.physicalSize = const Size(1194, 834);
    await t.pumpAndSettle();
    await show(t);
    final dock = t.getRect(byKey('study-dock-pens'));
    expect(dock.overlaps(t.getRect(find.byTooltip(l10n.studyZoomOut))), isFalse);
    expect(dock.overlaps(t.getRect(byKey('canvas-drawer'))), isFalse);
    expect(t.getSize(byKey('study-tool-pen')).shortestSide, greaterThanOrEqualTo(44));
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });

  for (final singlePage in [true, false]) {
    testWidgets('PDF save failure keeps working ink and offers a safe retry (single page: $singlePage)', (
      t,
    ) async {
      final pdf = _Pdf()..strokes.add(StudyStroke.pdf(1, [const Offset(.3, .2)]));
      addTearDown(pdf.close);
      final key = GlobalKey<PDFDockState>();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PDFDock(key: key, pdf: pdf, singlePage: singlePage ? 1 : null),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(await key.currentState!.flush(), isFalse);
      await t.pumpAndSettle();
      expect(find.textContaining('/private/'), findsNothing);
      expect(find.text(l10n.canvasPdfSaveFailed), findsOneWidget);
      expect(pdf.dirty, isTrue);
      pdf.fail = false;
      await t.tap(find.text(l10n.commonRetry));
      await t.pumpAndSettle();
      expect(find.text(l10n.canvasPdfSaveFailed), findsNothing);
      expect(pdf.dirty, isFalse);
      expect(pdf.strokes, hasLength(1));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    });
  }
}
