import 'dart:async';

import 'package:coursive/features/study_canvas/study_drawer.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/canvas_assistant_drawer.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_citations.dart' as citations;

void main() {
  for (final width in [350.0, 420.0, 1194.0]) {
    testWidgets('drawer keeps the full editor width and stable actions at $width dp', (t) async {
      final original = l10n;
      l10n = lookupAppLocalizations(const Locale('en'));
      addTearDown(() => l10n = original);
      final api = DrawerApi(board().json());
      await fixture.open(t, api);
      final drawer = t.state<CanvasDrawerState>(find.byType(CanvasDrawer));
      t.view.physicalSize = Size(width, 780);
      drawer.selectStudyMode('socratic');
      drawer.open();
      await t.pumpAndSettle();

      final input = byKey('drawer-input');
      final send = byKey('drawer-send');
      final controls = byKey('drawer-controls');
      final line = t.getSize(input);
      final button = t.getRect(send);
      expect(line.width, t.getSize(controls).width);
      expect(t.getBottomLeft(input).dy, lessThanOrEqualTo(t.getTopLeft(controls).dy));
      expect(t.getSize(controls).height, 36);
      expect(t.getSize(byKey('drawer-header')).height, 46);
      expect(button.size, const Size.square(28));
      expect(t.widget<IconButton>(send).onPressed, isNull);
      expect(t.widget<TextField>(input).maxLines, 5);
      if (width > 420) expect(t.getSize(byKey('drawer-resize-handle')).width, greaterThanOrEqualTo(12));

      await t.enterText(input, '  ');
      await t.pump();
      expect(t.widget<IconButton>(send).onPressed, isNull);
      await t.enterText(input, 'one\ntwo\nthree\nfour\nfive');
      await t.pumpAndSettle();
      expect(t.getSize(input).width, line.width);
      expect(t.getSize(input).height, greaterThan(line.height * 2));
      expect(t.getRect(send), button);
      expect(byKey('drawer-counter'), findsNothing);
      expect(t.widget<IconButton>(send).onPressed, isNotNull);
      await t.enterText(input, '字' * 3999);
      await t.pumpAndSettle();
      expect(t.widget<Text>(byKey('drawer-counter')).data, '1');
      expect(t.getRect(send), button);
      drawer.input.value = const TextEditingValue(
        text: 'zhuan',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      );
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(api.request, isNull);
      expect(t.takeException(), isNull);
      await fixture.close(t);
    });
  }

  testWidgets('the last actions clear the shortcut row and citations expand on demand', (t) async {
    final api = DrawerApi(board().json())
      ..answer = List.filled(50, '段落').join('\n\n')
      ..evidence = [
        for (var index = 1; index <= 5; index++)
          {...citations.evidence('e$index', 'notes'), 'label': 'source $index'},
      ];
    await fixture.open(t, api);
    await show(t);
    await query(t, 'question');
    await t.pumpAndSettle();
    final id = api.request!['turn_id'];
    await t.tap(byKey('drawer-scroll-bottom'));
    await t.pumpAndSettle();
    final footer = byKey('drawer-message-actions-$id');
    expect(t.getBottomLeft(footer).dy, lessThan(t.getTopLeft(byKey('drawer-shortcuts')).dy));
    expect(find.text('source 5'), findsNothing);
    await t.tap(byKey('drawer-sources-$id'));
    await t.pumpAndSettle();
    expect(find.text('source 5'), findsOneWidget);
    await t.ensureVisible(byKey('drawer-sources-$id'));
    await t.pumpAndSettle();
    await t.tap(byKey('drawer-sources-$id'));
    await t.pumpAndSettle();
    expect(find.text('source 5'), findsNothing);
    expect(t.takeException(), isNull);
    await fixture.close(t);
  });

  for (final (category, diagnostics, expected) in [
    ('auth', 'HTTP 401 /private/token', () => l10n.drawerModelAuth),
    ('unknown', 'Bad state: provider trace /private/token', () => l10n.drawerModelFailed),
  ]) {
    testWidgets('a failed request hides $category provider diagnostics', (t) async {
      final api = DrawerApi(board().json())..pending = Completer<Map>();
      await fixture.open(t, api);
      await show(t);
      await query(t, 'question');
      expect(t.getSize(byKey('drawer-stop')), const Size.square(28));
      api.pending!.complete({'id': 'job', 'state': 'error', 'error': diagnostics});
      await t.pumpAndSettle();
      expect(find.textContaining('/private/token', findRichText: true), findsNothing);
      expect(find.text(expected()), findsOneWidget);
      await fixture.close(t);
    });
  }
}
