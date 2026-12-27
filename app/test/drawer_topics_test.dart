import 'package:coursive/features/study_canvas/study_drawer.dart';
import 'package:coursive/features/study_canvas/drawer_topics.dart';
import 'package:coursive/features/study_canvas/drawer_shortcuts.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canvas_assistant_drawer.dart';
import 'support/study_canvas.dart' as fixture;

void main() {
  test('new temporary IDs do not split a topic but new source ranges do', () {
    Map<String, dynamic> chip(String id, int offset) => {
      'kind': 'passage',
      'id': id,
      'object_id': 'card',
      'anchor': {'id': id, 'start': offset, 'end': offset + 3, 'quote': 'abc'},
    };
    final turns = [
      <String, dynamic>{
        'id': 'first',
        'topicId': 'first',
        'chips': [chip('a', 0)],
      },
    ];
    expect(topicFor(turns, [chip('b', 0)], null, 'continue', 'second'), 'first');
    expect(topicFor(turns, [chip('c', 6)], null, 'continue', 'second'), 'second');
  });
  for (final offline in [true, false]) {
    testWidgets('archive selected turns with stable provenance after new chat, offline=$offline', (t) async {
      SharedPreferences.setMockInitialValues({});
      final api = DrawerApi(board().json());
      final state = (await fixture.open(t, api)).currentState!;
      await show(t);
      final drawer = t.state<CanvasDrawerState>(find.byType(CanvasDrawer));
      for (final q in ['A', 'B']) {
        api.answer = 'answer $q';
        await query(t, 'question $q');
        await t.pumpAndSettle();
      }
      final previous = api.request;
      api.answer = 'synthesis';
      await t.enterText(byKey('drawer-input'), 'pending draft');
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.drawerExtract(2)));
      await t.pumpAndSettle();
      if (offline) {
        await t.tap(find.text(l10n.drawerPanelArchive));
        await t.pumpAndSettle();
        await t.tap(find.byType(Checkbox).first);
        await t.pumpAndSettle();
        expect(find.text('${l10n.drawerPanelPreview} · 1'), findsOneWidget);
        await t.tap(find.widgetWithText(FilledButton, l10n.commonSave));
        await t.pumpAndSettle();
        expect(api.request, same(previous));
      } else {
        await t.tap(find.text(l10n.drawerDigestCard));
        await t.pumpAndSettle();
        final req = api.request!['drawer'];
        expect(req['intent'], 'digest');
        expect(req['allow_visuals'], false);
        expect(req['auto_apply'], false);
        expect(req['proposal_grant'], isNull);
        expect(req['chips'], isEmpty);
      }
      expect(drawer.input.text, 'pending draft');
      final card = state.document!.cards.last;
      expect(card.text, contains(offline ? 'answer B' : 'synthesis'));
      if (offline) expect(card.text, isNot(contains('answer A')));
      final address = Uri.parse(RegExp(r'coursive://discussion/[^)]+').firstMatch(card.text)![0]!);
      expect(address.pathSegments[1], isNot(drawer.session));
      final reset = drawer.clearConversation();
      await t.pumpAndSettle();
      await reset;
      final snapshot = api.conversations[address.pathSegments[1]]!;
      final turns = snapshot['turns'] as List;
      expect(turns.map((t) => t['id']), address.queryParametersAll['turn']);
      expect(turns.map((t) => t['answer']), [if (!offline) 'answer A', 'answer B']);
      expect(snapshot['draft'], isNull);
      await fixture.close(t);
    });
  }
  testWidgets('a hidden or deleted shortcut strip takes no height and can be restored', (t) async {
    SharedPreferences.setMockInitialValues({});
    final api = DrawerApi(board().json());
    await fixture.open(t, api);
    await show(t);
    final drawer = t.state<CanvasDrawerState>(find.byType(CanvasDrawer));
    expect(t.getSize(byKey('drawer-shortcuts')).height, 40);
    await drawer.shortcutAction('hide');
    await t.pumpAndSettle();
    expect(byKey('drawer-shortcuts'), findsNothing);
    await writeShortcuts(drawer.canvas, []);
    await drawer.shortcutAction('show');
    await t.pumpAndSettle();
    expect(byKey('drawer-shortcuts'), findsNothing);
    await drawer.shortcutAction('reset');
    await t.pumpAndSettle();
    expect(t.getSize(byKey('drawer-shortcuts')).height, 40);
    expect((await readShortcuts(drawer.canvas)).any((s) => s['intent'] == 'parse'), true);
    await fixture.close(t);
  });
}
