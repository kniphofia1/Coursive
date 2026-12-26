import 'dart:ui' show PointerDeviceKind;

import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/study_canvas/drawer_shortcuts.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_widget_card.dart';
import 'package:coursive/features/study_canvas/canvas_config.dart' show cardHeaderHeight;
import 'package:coursive/features/study_canvas/study_drawer.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/canvas_assistant_drawer.dart';
import 'support/study_canvas.dart' as fixture;

StudyCard demo(String id, double x) => StudyCard(
  id: id,
  type: 'widget',
  format: 'html',
  layer: 'main',
  title: 'Velocity',
  text: '<button>Activate</button>',
  responses: {'widget_state': '{"private":42}'},
  rect: Rect.fromLTWH(x, 180, 330, 240),
);

void main() {
  test('inline viewport follows fractional camera and preserves header', () {
    final card = demo('live', 140);
    for (final zoom in [.8, 1.21, 1.5]) {
      Offset project(Offset v) => v * zoom + const Offset(-67.5, 32);
      final box = widgetScreenRect(card, project, zoom);
      expect(box.topLeft, project(card.rect.topLeft + const Offset(0, cardHeaderHeight)));
      expect((box.bottomRight - project(card.rect.bottomRight)).distance, lessThan(.001));
    }
  });

  testWidgets('text cover separates adjacent values and omits hidden content', (t) async {
    final data = demo('fallback', 140).json()
      ..['text'] =
          '<section><span>Phase 6</span><strong>20°</strong></section>'
          '<style>span { display: flex }</style><script>let x = 42;</script>'
          '<p hidden>Hidden</p><button>Step &amp; run</button>';
    final doc = board()
      ..cards.clear()
      ..cards.add(StudyCard.fromJson(data));
    await fixture.open(t, DrawerApi(doc.json()));
    expect(find.text('Phase 6 20° Step & run'), findsOneWidget);
    await fixture.close(t);
  });

  testWidgets('workbench resizes and closes without replacing canvas state', (t) async {
    final doc = board()..cards.clear()..cards.add(demo('live', 140));
    final surface = await fixture.open(t, DrawerApi(doc.json()));
    await t.tap(byKey('study-tool-select'));
    await t.pumpAndSettle();
    final current = surface.currentState!.document!;
    await t.tap(find.byTooltip(l10n.widgetFocus));
    await t.pumpAndSettle();
    final grip = find.byType(VerticalDivider);
    final x = t.getCenter(grip).dx;
    await t.drag(grip, const Offset(-90, 0));
    await t.pumpAndSettle();
    expect(t.getCenter(grip).dx, lessThan(x));
    await t.tap(find.byType(CloseButton).last);
    await t.pumpAndSettle();
    expect(grip, findsNothing);
    expect(surface.currentState!.document, same(current));
    expect(current.cards.single.responses['widget_state'], '{"private":42}');
    await fixture.close(t);
  });
  testWidgets(
    'a managed shortcut retries locally without exposing its template in chat',
    (t) async {
      final api = DrawerApi(board().json())..reject = true;
      await fixture.open(t, api);
      await show(t);
      final drawer = t.state<CanvasDrawerState>(find.byType(CanvasDrawer));
      final plus = find.byTooltip(l10n.drawerManageShortcuts);
      await t.ensureVisible(plus);
      await t.pumpAndSettle();
      await t.tap(plus);
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.drawerManageShortcuts));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.drawerNewShortcut));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextFormField).first, 'Recap');
      await t.enterText(
        find.byType(TextFormField).last,
        'Summarize the argument.',
      );
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.commonSave).last);
      await t.pumpAndSettle();
      expect(find.text('Recap'), findsOneWidget);
      await t.tap(find.text(l10n.commonSave).last);
      await t.pumpAndSettle();
      final shortcut = (await readShortcuts(drawer.canvas)).singleWhere((s)=>s['label']=='Recap');
      expect(shortcut['label'], 'Recap');
      await t.ensureVisible(find.text('Recap'));
      await t.pumpAndSettle();
      await t.tap(find.text('Recap'));
      await t.pumpAndSettle();
      final turn = drawer.turns.last;
      expect(turn['state'], 'error');
      api.reject = false;
      final retry = drawer.regenerate(turn);
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await t.pumpAndSettle();
      await retry;
      expect(api.request!['drawer']['shortcut'], shortcut);
      expect(api.request!['question'], 'Recap');
      expect(
        api.conversations.values.single.toString(),
        isNot(contains(shortcut['promptTemplate'])),
      );
      await fixture.close(t);
    },
  );

  testWidgets(
    'state is in the next exit snapshot even before the batched notification',
    (t) async {
      final doc = board()..cards.add(demo('demo', 640));
      final card = doc.cards.last;
      var notifications = 0;
      doc.addListener(() => notifications++);
      final before = doc.edit;
      doc.saveWidgetState(card, '{"n":1}');
      doc.saveWidgetState(card, '{"n":2}');
      expect(doc.edit, greaterThan(before));
      expect(notifications, 0);
      expect(
        doc.json()['objects'].last['responses']['widget_state'],
        '{"n":2}',
      );
      await t.pump(const Duration(milliseconds: 250));
      expect(notifications, 1);
      doc.dispose();
    },
  );
  test(
    'collection keeps verified citations and excludes recovery messages',
    () {
      final doc = board()
        ..cards.add(
          StudyCard(
            id: 'review',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(0, 0, 200, 200),
          ),
        );
      final target = doc.cards.last;
      final evidence = {
        'kind': 'exact_text',
        'status': 'verified',
        'id': 'e1',
        'anchor': StudyAnchor(
          id: 'q',
          objectId: 'notes',
          kind: 'text',
          start: 0,
          end: 3,
          quote: '虚拟页',
        ).json(),
      };
      final result = {
        'schema_version': 2,
        'evidence': [evidence, evidence],
      };
      final turn = {
        'answer': 'Summary [[e:e1]]\n~~~ui:actions\n- ask: Next\n~~~',
        'result': result,
      };
      expect(
        collectDrawerAnswer(
          doc,
          'A',
          target,
          {
            ...turn,
            'result': {...result, 'recovery_action': 'configure_vision'},
          },
          [],
          [],
        ),
        isFalse,
      );
      expect(collectDrawerAnswer(doc, 'A', target, turn, [], []), isTrue);
      expect(target.sources.single.objectId, 'notes');
      expect(target.text, contains('Summary'));
      expect(target.text, isNot(contains('[[e:')));
      expect(target.text, isNot(contains('ui:actions')));
    },
  );

  testWidgets(
    'text-only widget proposal has a source preview and review controls',
    (t) async {
      final doc = board()..cards.add(demo('demo', 640));
      final api = DrawerApi(doc.json());
      api.proposals.add({
        'id': 'pending-demo',
        'title': 'Update',
        'origin': 'built_in',
        'operations': [
          {'op': 'update', 'id': 'demo', 'text': '<button>Update</button>'},
        ],
        'decision': {'state': 'pending'},
      });
      await fixture.open(t, api);
      expect(find.text(l10n.deskAcceptAll), findsOneWidget);
      expect(find.text(l10n.deskDiscard), findsOneWidget);
      await t.tap(find.byTooltip(l10n.bridgeDraftPreview));
      await t.pumpAndSettle();
      expect(find.text('null'), findsNothing);
      expect(
        find
            .byType(SelectableText)
            .evaluate()
            .map((element) => (element.widget as SelectableText).data),
        contains('<button>Update</button>'),
      );
      await fixture.close(t);
    },
  );
  test('source admission uses UTF-8 limits on the native card', () {
    final data = demo('a', 100).json();
    data['text'] = '界' * 87381 + 'a';
    expect(StudyCard.fromJson(data).text, data['text']);
    data['text'] += 'a';
    expect(() => StudyCard.fromJson(data), throwsFormatException);
    data['text'] = 'valid';
    data['format'] = 'markdown';
    expect(() => StudyCard.fromJson(data), throwsFormatException);
  });
  test('private round trip preserves state, portable snapshots omit source and responses', () async {
    final card = demo('a', 100);
    final saved = StudyCard.fromJson(card.json());
    expect(saved.text, card.text);
    expect(saved.responses, card.responses);
    expect(saved.contentText, l10n.widgetHtmlSummary);
    final d = StudyDocument()..cards.add(saved);
    final snapshot = await ExportSnapshot.capture(
      d,
      canvasId: 'c',
      title: '',
      asset: (_) => throw StateError('asset'),
      conversation: (_) => throw StateError('thread'),
    );
    expect(snapshot.cards.single.markdown, l10n.widgetHtmlSummary);
    saved.responses['widget_state'] = '[]';
    expect(saved.json()['responses'], isEmpty);
  });
  testWidgets(
    'arrow pen opens a cover and keeps the active sandbox alive',
    (t) async {
      final doc = board()
        ..cards.clear()
        ..cards.addAll([demo('left', 140), demo('right', 540)]);
      final surface = await fixture.open(t, DrawerApi(doc.json()));
      await t.tap(byKey('study-tool-select'));
      await t.pumpAndSettle();
      expect(find.text(l10n.widgetRun), findsNWidgets(2));
      await t.tap(
        find.text(l10n.widgetRun).first,
        kind: PointerDeviceKind.stylus,
      );
      await t.pumpAndSettle();
      expect(surface.currentState!.document!.strokes, isEmpty);
      expect(find.byTooltip(l10n.widgetStop), findsOneWidget);
      expect(find.text(l10n.widgetRun), findsOneWidget);
      final first = t.getCenter(find.byTooltip(l10n.widgetStop));
      final liveDoc = surface.currentState!.document!;
      final oldPosition = liveDoc.cardById('left')!.rect,
          camera = liveDoc.camera;
      await t.dragFrom(first + const Offset(-110, 75), const Offset(60, 10), kind: PointerDeviceKind.stylus);
      await t.pumpAndSettle();
      expect(liveDoc.camera, camera);
      expect(liveDoc.cardById('left')!.rect, oldPosition);
      await t.tap(find.text(l10n.widgetRun));
      await t.pumpAndSettle();
      expect(
        t.getCenter(find.byTooltip(l10n.widgetStop)).dx,
        greaterThan(first.dx),
      );
      await t.tap(byKey('study-tool-pen'));
      await t.pumpAndSettle();
      expect(find.byTooltip(l10n.widgetStop), findsNothing);
      await fixture.close(t);
    },
  );
  test(
    'shortcuts are local per canvas and collection refuses stale targets',
    () async {
      SharedPreferences.setMockInitialValues({});
      final row = {
        'label': 'Explain',
        'scope': 'quote',
        'promptTemplate': '界' * 2000,
        'outputMode': 'reply',
      };
      expect(validShortcut(row), isTrue);
      expect(validShortcut({...row, 'promptTemplate': '界' * 2001}), isFalse);
      expect(await writeShortcuts('A', [row]), isTrue);
      expect(await readShortcuts('B'), defaultShortcuts());
      await writeShortcuts('B',[]);
      expect(await readShortcuts('B'), isEmpty);
      expect(await readShortcuts('A'), [row]);
      final doc = board(), target = board().cards.first;
      expect(
        collectDrawerAnswer(
          doc,
          'A',
          target,
          {'answer': 'answer'},
          [
            {'object_id': 'notes'},
          ],
          [],
        ),
        isFalse,
      );
    },
  );
  testWidgets(
    'quote shortcut sends the short question, appends provenance once and undoes it',
    (t) async {
      final doc = board()
        ..cards.add(
          StudyCard(
            id: 'collection',
            title: 'Review',
            type: 'text',
            layer: 'main',
            text: 'Keep',
            rect: const Rect.fromLTWH(650, 350, 300, 200),
          ),
        );
      final api = DrawerApi(doc.json());
      final state = (await fixture.open(t, api)).currentState!;
      await show(t);
      final drawer = t.state<CanvasDrawerState>(find.byType(CanvasDrawer));
      final row = <String, dynamic>{
        'label': 'Collect',
        'scope': 'quote',
        'promptTemplate': 'Explain briefly',
        'outputMode': 'collect',
        'target': 'collection',
      };
      await writeShortcuts(drawer.canvas, [row]);
      await drawer.loadShortcuts();
      drawer.attach([
        {
          'id': 'focus',
          'kind': 'passage',
          'object_id': 'notes',
          'label': 'Quote',
          'anchor': StudyAnchor(
            id: 'q',
            objectId: 'notes',
            kind: 'text',
            start: 0,
            end: 3,
            quote: '虚拟页',
          ).json(),
        },
      ], null);
      await t.pumpAndSettle();
      expect(find.text(l10n.drawerDemo), findsNothing);
      await t.ensureVisible(find.text('Collect'));
      await t.pumpAndSettle();
      await t.tap(find.text('Collect'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      expect(api.request!['question'], 'Collect');
      expect(api.request!['drawer']['shortcut'], row);
      expect(api.request!['drawer']['auto_apply'], isFalse);
      expect(find.text('Explain briefly'), findsNothing);
      final d = state.document!;
      final collected = d.cardById('collection')!;
      expect(collected.text, startsWith('Keep'));
      expect(collected.text, contains('coursive://canvas/'));
      expect(collected.text, contains(api.answer));
      expect(collected.sources.single.quote, '虚拟页');
      await d.undo();
      expect(d.cardById('collection')!.text, 'Keep');
      expect(d.cardById('collection')!.sources, isEmpty);
      await fixture.close(t);
    },
  );
}
