import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/core/ui_slots.dart';
import 'package:coursive/features/plugins/canvas_fallback.dart';
import 'package:coursive/features/plugins/plugin_actions.dart';
import 'package:coursive/features/plugins/plugin_contributions.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/study_plugins.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/study_pdf.dart' as pdf;

const owner = 'review-lab';
Map<String, dynamic> editable() {
  final raw = object('word', rect: const Rect.fromLTWH(760, 260, 300, 200));
  raw['interactionPolicy']['mode'] = 'edit';
  raw['content'] = {
    ...raw['content'] as Map,
    'data': {'renderer': 'word'},
  };
  return raw;
}

class _Api extends pdf.PDFApi {
  _Api() : super((withObjects([editable()])..cards.add(pdf.pdf())).json());
  @override
  Future<dynamic> studyPDFPage(String id, String source, int number) async => {
    ...pdf.page(number),
    'boxes': [
      {'start': 0, 'end': 4, 'x': .2, 'y': .3, 'w': .2, 'h': .1},
    ],
  };
}

Widget _wrap(Widget app, UiSlotRegistry slots) {
  final store = PluginStore(AppState(DaemonService()))
    ..installed = [
      {'id': owner, 'title': 'Review', 'state': 'enabled'},
    ];
  return MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: slots),
      ChangeNotifierProvider.value(value: store),
    ],
    child: app,
  );
}

void main() {
  test(
    'edge batch validates the final graph and rechecks edits before one undo',
    () {
      final d = withObjects([])..cards.add(pdf.pdf());
      final edge = {
        'id': 'src',
        'from': 'pdf',
        'to': 'word',
        'label': 'source',
      };
      final batch = d.checkPluginBatch(owner, {
        'revision': 0,
        'objects': [editable()],
        'edges': [edge],
      });
      expect(batch.needsApproval, isTrue);
      d.commitPluginBatch(batch);
      expect(d.connections.single.to, 'word');
      for (final bad in [
        edge,
        {...edge, 'id': 'another'},
        {...edge, 'id': 'lost', 'to': 'missing'},
        {...edge, 'id': 'self', 'from': 'word'},
      ]) {
        expect(
          () => d.checkPluginBatch(owner, {
            'revision': 1,
            'edges': [bad],
          }),
          throwsFormatException,
        );
      }
      expect(
        () => d.checkPluginBatch('other', {
          'revision': 1,
          'remove_edges': ['src'],
        }),
        throwsFormatException,
      );
      final stale = d.checkPluginBatch(owner, {
        'revision': 1,
        'remove_edges': ['src'],
      });
      d.changed();
      expect(() => d.commitPluginBatch(stale), throwsFormatException);
      d.commitPluginBatch(
        d.checkPluginBatch(owner, {
          'revision': 1,
          'remove_edges': ['src'],
        }),
      );
      expect(d.connections, isEmpty);
      d.undo();
      expect(d.connections.single.id, 'src');
      d.undo();
      expect(d.connections, isEmpty);
      expect(d.pluginObjects, isEmpty);
    },
  );
  test('renderer rejects foreign keys and missing grants', () {
    final plugin = <String, dynamic>{
      'id': owner,
      'permissions': [
        {'id': 'library.read'},
      ],
    };
    final raw = {
      'target': 'canvas.card.renderer',
      'mode': 'keyed',
      'id': 'word',
      'key': 'other/word',
      'document': {},
    };
    expect(grantedSlotContribution(PluginEntry(plugin, 'slots', raw)), isNull);
    raw['key'] = 'review-lab/word';
    expect(
      grantedSlotContribution(PluginEntry(plugin, 'slots', raw)),
      isNotNull,
    );
    plugin.remove('permissions');
    expect(grantedSlotContribution(PluginEntry(plugin, 'slots', raw)), isNull);
    plugin['permissions'] = [
      {'id': 'library.read'},
    ];
    plugin['needs_permissions'] = [
      {'id': 'library.read'},
    ];
    expect(grantedSlotContribution(PluginEntry(plugin, 'slots', raw)), isNull);
  });
  testWidgets(
    'card action, passive overlay, owner renderer, approved edit and hot unload',
    (t) async {
      final slots = UiSlotRegistry();
      int hits = 0;
      slots.replaceAll([
        UiSlotContribution(
          target: 'canvas.card.actions',
          id: 'item',
          pluginId: owner,
          builder: (c, data) => Text("card ${data['card_id']}"),
        ),
        UiSlotContribution(
          target: 'canvas.overlay',
          id: 'status',
          pluginId: owner,
          builder: (c, data) =>
              TextButton(onPressed: () => hits++, child: const Text('passive')),
        ),
        UiSlotContribution(
          target: 'canvas.card.renderer',
          mode: UiSlotMode.keyed,
          key: '$owner/word',
          id: 'word',
          pluginId: owner,
          builder: (c, data) => TextButton(
            onPressed: () {
              final raw = data['object'] as Map;
              raw['content']['title'] = 'edited';
              raw['revision']++;
              PluginViewPatchScope.maybeOf(c)!.onPatch(
                owner,
                PluginViewPatch(
                  viewId: 'word',
                  revision: 0,
                  patch: {
                    'canvas': {
                      'revision': data['canvas_revision'],
                      'objects': [raw],
                    },
                  },
                ),
              );
            },
            child: const Text('rendered'),
          ),
        ),
      ]);
      final key = await fixture.open(
        t,
        _Api(),
        wrap: (app) => _wrap(app, slots),
      );
      final d = key.currentState!.document!;
      expect(find.text('rendered'), findsOneWidget);
      await t.tapAt(t.getCenter(find.text('passive')));
      await t.pumpAndSettle();
      expect(hits, 0);
      await t.tap(find.byTooltip(l10n.studyCardMore).first);
      await t.pumpAndSettle();
      expect(find.text('card pdf'), findsOneWidget);
      await t.tapAt(const Offset(1120, 200));
      await t.pumpAndSettle();
      await t.tap(find.text('rendered'));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyPluginBatchApply));
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.title, 'edited');
      d.undo();
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.title, '复习卡');
      slots.removePlugin(owner);
      await t.pumpAndSettle();
      expect(find.text('rendered'), findsNothing);
      expect(find.text('passive'), findsNothing);
      expect(find.byType(CanvasFallback), findsOneWidget);
      await fixture.close(t);
    },
  );
  testWidgets(
    'merge action rechecks the page and commits a sentence and link',
    (t) async {
      final slots = UiSlotRegistry();
      Map? sent;
      slots.register(
        UiSlotContribution(
          target: 'selection.actions',
          id: 'word',
          pluginId: owner,
          builder: (c, data) {
            sent = data;
            return TextButton(
              onPressed: () => PluginViewPatchScope.maybeOf(c)!.onPatch(
                owner,
                PluginViewPatch(
                  viewId: 'word',
                  revision: 0,
                  patch: {
                    'merge': {
                      'key': 'Page',
                      'selection': data['selection'],
                      'content': {'title': 'Page', 'text': '页'},
                    },
                  },
                ),
              ),
              child: const Text('lookup'),
            );
          },
        ),
      );
      final key = await fixture.open(
        t,
        _Api(),
        wrap: (app) => _wrap(app, slots),
      );
      final box = t.renderObject<RenderBox>(
        find.byKey(const ValueKey('pdf-selection/pdf/2')),
      );
      Offset at(double x) =>
          box.localToGlobal(Offset(x * box.size.width, .35 * box.size.height));
      final g = await t.startGesture(at(.21), kind: PointerDeviceKind.mouse);
      await g.moveTo(at(.3));
      await t.pump();
      await g.moveTo(at(.38));
      await g.up();
      await t.pumpAndSettle();
      expect(sent!['selection']['quote'], 'Page');
      await t.tap(find.text('lookup'));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      expect(d.pluginObjects.last.title, 'Page');
      expect(d.pluginObjects.last.anchors.single['text'], 'Page 2');
      d.undo();
      expect(d.pluginObjects.length, 1);
      await fixture.close(t);
    },
  );
  testWidgets(
    'selection receives only the current PDF range and disappears on unload',
    (t) async {
      final slots = UiSlotRegistry();
      Map? sent;
      slots.register(
        UiSlotContribution(
          target: 'selection.actions',
          id: 'word',
          pluginId: owner,
          builder: (c, data) {
            sent = data;
            return const Text('lookup');
          },
        ),
      );
      await fixture.open(t, _Api(), wrap: (app) => _wrap(app, slots));
      final box = t.renderObject<RenderBox>(
        find.byKey(const ValueKey('pdf-selection/pdf/2')),
      );
      Offset at(double x) =>
          box.localToGlobal(Offset(x * box.size.width, .35 * box.size.height));
      final g = await t.startGesture(at(.21), kind: PointerDeviceKind.mouse);
      await g.moveTo(at(.3));
      await t.pump();
      await g.moveTo(at(.38));
      await g.up();
      await t.pumpAndSettle();
      expect(find.text('lookup'), findsOneWidget);
      expect(sent!.keys, ['selection']);
      expect(sent!['selection']['quote'], 'Page');
      expect(sent!['selection']['page'], 2);
      slots.removePlugin(owner);
      await t.pumpAndSettle();
      expect(find.text('lookup'), findsNothing);
      expect(find.text(l10n.studyPdfAsk), findsOneWidget);
      await fixture.close(t);
    },
  );
  testWidgets('renderer failure preserves the stored fallback and object', (
    t,
  ) async {
    final slots = UiSlotRegistry()
      ..register(
        UiSlotContribution(
          target: 'canvas.card.renderer',
          mode: UiSlotMode.keyed,
          key: '$owner/word',
          id: 'word',
          pluginId: owner,
          builder: (_, _) => throw StateError('unavailable'),
        ),
      );
    final key = await fixture.open(t, _Api(), wrap: (app) => _wrap(app, slots));
    expect(find.byType(CanvasFallback), findsOneWidget);
    expect(key.currentState!.document!.pluginObjects.single.title, '复习卡');
    await fixture.close(t);
  });
  testWidgets(
    'pointer drag commits once while pen input writes on the canvas',
    (t) async {
      final key = await fixture.open(t, _Api());
      final d = key.currentState!.document!;
      final before = d.pluginObjects.single.rect;
      final target = find.byKey(const ValueKey('study-plugin/word'));
      await t.dragFrom(
        t.getTopLeft(target) + const Offset(14, 16),
        const Offset(95, 20),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.rect.left, greaterThan(before.left));
      d.undo();
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.rect, before);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      await t.dragFrom(
        t.getCenter(target),
        const Offset(115, 12),
        kind: PointerDeviceKind.stylus,
      );
      await t.pumpAndSettle();
      expect(d.strokes, isNotEmpty);
      expect(d.pluginObjects.single.rect, before);
      await fixture.close(t);
    },
  );
}
