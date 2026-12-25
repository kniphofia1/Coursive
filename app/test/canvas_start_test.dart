import 'dart:typed_data';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/core/shell_navigation.dart';
import 'package:coursive/features/home/canvas_start.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/features/materials/materials_page.dart';
import 'package:coursive/features/materials/unified_search.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/shell.dart';
import 'package:coursive/widgets/glass_rail.dart';

import 'support/shell_fixture.dart';

void main() {
  testWidgets(
    'blank start opens directly and closing asks to discard if empty',
    (t) async {
      final (api, _) = await pump(t, const CanvasGrid());
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.canvasStartNew));
      await t.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(StudyCanvas), findsOneWidget);
      expect(api.created, [null]);
      await t.tap(find.byTooltip('返回').first);
      await t.pumpAndSettle();
      expect(find.byType(StudyCanvas), findsNothing);
      expect(api.removed, [fixtureNotebook]);
    },
  );

  testWidgets('an edit kept only as a local draft keeps the new notebook', (
    t,
  ) async {
    final (api, _) = await pump(t, const CanvasGrid());
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.canvasStartNew));
    await t.pumpAndSettle();
    final state = t.state<StudyCanvasState>(find.byType(StudyCanvas));
    api.failSaves = true;
    state.document!.cards.add(
      StudyCard(
        id: 'draft',
        type: 'text',
        layer: 'main',
        rect: const Rect.fromLTWH(20, 20, 300, 150),
      )..text = 'unsaved edit',
    );
    state.document!.changed();
    await t.tap(find.byTooltip('返回').first);
    await t.pumpAndSettle();
    expect(find.byType(StudyCanvas), findsNothing);
    expect(api.removed, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getKeys().where((k) => k.contains(fixtureNotebook)),
      isNotEmpty,
    );
  });

  testWidgets('a dropped file names the canvas and becomes its first card', (
    t,
  ) async {
    final (api, _) = await pump(t, const CanvasGrid());
    await t.pumpAndSettle();
    t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
      DropDoneDetails(
        files: [
          DropItemFile.fromData(
            Uint8List.fromList([65]),
            name: 'Review.md',
            path: 'Review.md',
          ),
        ],
        globalPosition: Offset.zero,
        localPosition: Offset.zero,
      ),
    );
    await t.pumpAndSettle();
    expect(api.created, ['Review']);
    expect(api.uploads, [
      '/api/canvases/$fixtureNotebook/assets Review.md',
    ]);
    await t.tap(find.byTooltip('返回').first);
    await t.pumpAndSettle();
    expect(api.doc['objects'].single['title'], 'Review.md');
    expect(api.removed, isEmpty);
  });

  testWidgets('listed canvases open by kind and can be pinned', (t) async {
    Map canvas(String id, String kind, String title) => {
      'id': id,
      'kind': kind,
      'title': title,
      'pack_ids': ['new'],
      'pinned': false,
      'card_count': 1,
      'pending_drafts': 0,
      'updated_at': 1,
      'last_opened_at': 0,
    };
    final (api, _) = await pump(
      t,
      const CanvasGrid(),
      canvases: [
        canvas(fixtureNotebook, 'notebook', 'Exam map'),
        canvas('lec:fixture', 'lecture', 'Lecture'),
      ],
    );
    await t.pumpAndSettle();
    expect(find.text('Exam map'), findsOneWidget);
    expect(find.text('Lecture'), findsOneWidget);
    for (final hold in [false, true]) {
      if (hold) {
        await t.longPress(find.text('Exam map'));
      } else {
        await t.tap(find.byTooltip(l10n.commonMore).first);
      }
      await t.pumpAndSettle();
      for (final action in [
        l10n.canvasPin,
        l10n.commonRename,
        l10n.commonDelete,
      ]) {
        expect(find.text(action), findsOneWidget);
      }
      await t.tapAt(const Offset(2, 2));
      await t.pumpAndSettle();
    }
    await t.tap(find.text('Exam map'));
    await t.pumpAndSettle();
    expect(find.byType(StudyCanvas), findsOneWidget);
    await t.tap(find.byTooltip('返回').first);
    await t.pumpAndSettle();
    expect(api.removed, isEmpty);
  });

  testWidgets('a dropped .coursive package opens as its own notebook', (
    t,
  ) async {
    final (api, _) = await pump(t, const CanvasGrid());
    await t.pumpAndSettle();
    t.widget<DropTarget>(find.byType(DropTarget)).onDragDone!(
      DropDoneDetails(
        files: [
          DropItemFile.fromData(
            Uint8List.fromList([80, 75]),
            name: 'Pack.coursive',
            path: 'Pack.coursive',
          ),
        ],
        globalPosition: Offset.zero,
        localPosition: Offset.zero,
      ),
    );
    await t.pumpAndSettle();
    expect(api.bundles, [80, 75]);
    expect(api.created, isEmpty);
    expect(
      t.widget<StudyCanvas>(find.byType(StudyCanvas)).notebookId,
      fixtureNotebook,
    );
  });

  testWidgets('a card found by search opens its canvas at the card', (t) async {
    await pump(
      t,
      Builder(
        builder: (c) =>
            UnifiedResults(api: c.read<AppState>().api, query: '快表'),
      ),
      searchHits: [
        {
          'kind': 'card',
          'tier': 4,
          'canvas_id': fixtureNotebook,
          'canvas_title': 'Exam map',
          'card_id': 'card',
          'title': '快表',
          'snippet': '快表就是 TLB',
        },
      ],
    );
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
    expect(find.textContaining('Exam map'), findsOneWidget);
    await t.tap(find.text('快表'));
    await t.pumpAndSettle();
    final canvas = t.widget<StudyCanvas>(find.byType(StudyCanvas));
    expect(canvas.notebookId, fixtureNotebook);
    expect(canvas.initialCardId, 'card');
  });

  testWidgets('desktop shell reaches every destination', (t) async {
    await pump(t, const AppShell());
    await t.pump();
    final rail = find.byKey(const ValueKey('shell-rail'));
    expect(t.widget<GlassNavRail>(rail).items, isNotEmpty);
    for (final entry in [
      (l10n.canvasMaterials, Tabs.materials),
      (l10n.commonSchedule, Tabs.schedule),
      (l10n.commonDownload, Tabs.downloads),
      (l10n.commonScheduledTasks, Tabs.tasks),
      (l10n.commonPlugins, Tabs.plugins),
      (l10n.commonSettings, Tabs.settings),
      (l10n.navCanvas, Tabs.home),
    ]) {
      final target = find.descendant(
        of: rail,
        matching: find.byTooltip(entry.$1),
      );
      if (target.evaluate().isNotEmpty) {
        await t.tap(target.first);
      } else {
        await t.tap(
          find.descendant(of: rail, matching: find.text(entry.$1)).first,
        );
      }
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(ShellNav.current, entry.$2);
    }
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('old terms open on demand while the current term is visible', (
    t,
  ) async {
    await pump(t, const MaterialsPage());
    expect(find.text('Current Pack'), findsOneWidget);
    expect(find.text('History Pack'), findsNothing);
    await t.tap(find.text('2025'));
    await t.pumpAndSettle();
    expect(find.text('History Pack'), findsOneWidget);
  });
}
