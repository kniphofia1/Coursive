import 'dart:io';

import 'package:flutter/services.dart';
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
  testWidgets(
    'zero and 100 extensions share identical top bars and touch commands',
    (t) async {
      final slots = UiSlotRegistry();
      final store = PluginStore(AppState(DaemonService()));
      await fixture.open(
        t,
        _Api(),
        wrap: (child) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: slots),
            ChangeNotifierProvider.value(value: store),
          ],
          child: child,
        ),
      );
      List<Object> bars() => [
        for (final id in ['navigation', 'tools']) ...[
          t.getRect(find.byKey(ValueKey('study-top-$id'))),
          ...t
              .widgetList<Tooltip>(
                find.descendant(
                  of: find.byKey(ValueKey('study-top-$id')),
                  matching: find.byType(Tooltip),
                ),
              )
              .map((e) => e.message ?? ''),
          ...t
              .widgetList<Icon>(
                find.descendant(
                  of: find.byKey(ValueKey('study-top-$id')),
                  matching: find.byType(Icon),
                ),
              )
              .map((v) => v.icon!),
        ],
      ];
      final before = bars();
      expect(before.length, greaterThan(10));
      var hits = 0;
      store.installed = [
        for (int i = 0; i < 100; i++)
          {'id': 'ext-$i', 'state': 'enabled', 'title': 'Extension $i'},
      ];
      slots.replaceAll([
        for (int i = 0; i < 100; i++)
          UiSlotContribution(
            target: 'canvas.toolbar.tools',
            id: 'tool',
            pluginId: 'ext-$i',
            builder: (_, data) =>
                TextButton(onPressed: () => hits++, child: Text('command $i')),
          ),
      ]);
      await t.pumpAndSettle();
      expect(slots.failures, isEmpty);
      expect(slots.contributions('canvas.toolbar.tools'), hasLength(100));
      expect(bars(), before);
      for (final k in ['study-plugins', 'study-paste-link']) {
        expect(find.byKey(ValueKey(k)), findsNothing);
      }
      await t.tap(find.byKey(const ValueKey('study-menu')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-menu-plugins')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ext-0/tool')));
      await t.pumpAndSettle();
      await t.tap(find.text('command 0'));
      expect(hits, 1);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      final mod = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await t.sendKeyDownEvent(mod);
      await t.sendKeyEvent(LogicalKeyboardKey.keyK);
      await t.sendKeyUpEvent(mod);
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('canvas-command-search')),'Extension 0');
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('ext-0/tool')), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await fixture.close(t);
    },
  );
  testWidgets('only a jump scoped to the current document can expand a card', (
    t,
  ) async {
    late PluginViewPatchScope scope;
    late String current;
    final slots = UiSlotRegistry()
      ..register(
        UiSlotContribution(
          target: 'canvas.toolbar.tools',
          id: 'jump',
          pluginId: owner,
          builder: (context, data) {
            scope = PluginViewPatchScope.maybeOf(context)!;
            current = data['scope'];
            return const Text('Jump');
          },
        ),
      );
    final state = await fixture.open(
      t,
      _Api(),
      wrap: (app) => _wrap(app, slots),
    );
    final card = state.currentState!.document!.cardById('pdf')!
      ..collapsed = true;
    await t.tap(find.byKey(const ValueKey('study-menu')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('study-menu-plugins')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('review-lab/jump')));
    await t.pumpAndSettle();
    for (final value in [null, 'other', current]) {
      await scope.onPatch(
        owner,
        PluginViewPatch(
          viewId: 'jump',
          revision: 0,
          patch: {
            'jump': {'card_id': card.id, 'scope': ?value},
          },
        ),
      );
      await t.pumpAndSettle();
      expect(card.collapsed, value != current);
    }
    await fixture.close(t);
  });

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
      List<UiSlotContribution> catalog() => [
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
      ];
      slots.replaceAll(catalog());
      final key = await fixture.open(
        t,
        _Api(),
        wrap: (app) => _wrap(app, slots),
      );
      final d = key.currentState!.document!;
      expect(find.text('rendered'), findsOneWidget);
      expect(find.text('passive'), findsNothing);
      await t.tap(find.byKey(const ValueKey('study-menu')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-menu-plugins')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('$owner/status')));
      await t.pumpAndSettle();
      final close = find.byKey(const ValueKey('study-overlay-close'));
      for (final bar in ['navigation', 'tools']) {
        expect(
          t.getTopLeft(close).dy,
          greaterThan(
            t.getBottomLeft(find.byKey(ValueKey('study-top-$bar'))).dy,
          ),
        );
      }
      // A plugin refresh mints new contribution instances with the same keys.
      slots.replaceAll(catalog());
      await t.pumpAndSettle();
      expect(find.text('passive'), findsOneWidget);
      await t.tapAt(t.getCenter(find.text('passive')));
      await t.pumpAndSettle();
      await t.tap(close);
      await t.pumpAndSettle();
      expect(find.text('passive'), findsNothing);
      await t.pumpAndSettle();
      expect(hits, 0);
      await t.tap(find.byTooltip(l10n.studyCardMore).first);
      await t.pumpAndSettle();
      final item=find.text('Review · item');
      await t.ensureVisible(item);
      await t.pumpAndSettle();
      await t.tap(item);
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
  testWidgets('saved renderer remounts after close and reopen', (t) async {
    final api = _Api();
    UiSlotRegistry registry() => UiSlotRegistry()
      ..register(
        UiSlotContribution(
          target: 'canvas.card.renderer',
          mode: UiSlotMode.keyed,
          key: '$owner/word',
          id: 'word',
          pluginId: owner,
          builder: (_, data) =>
              Text('mounted ${data['object']['content']['title']}'),
        ),
      );
    final first = registry();
    final key = await fixture.open(t, api, wrap: (app) => _wrap(app, first));
    final d = key.currentState!.document!;
    d.renamePluginObject(d.pluginObjects.single, 'persisted');
    await t.pumpAndSettle();
    expect(find.text('mounted persisted'), findsOneWidget);
    await key.currentState!.flush();
    await fixture.close(t);
    first.removePlugin(owner);
    final second = UiSlotRegistry();
    await fixture.open(t, api, wrap: (app) => _wrap(app, second));
    expect(find.byType(CanvasFallback), findsOneWidget);
    second.replaceAll(
      registry().contributions('canvas.card.renderer').toList(),
    );
    await t.pumpAndSettle();
    expect(find.text('mounted persisted'), findsOneWidget);
    expect(find.byType(CanvasFallback), findsNothing);
    await fixture.close(t);
  });

  testWidgets('refused object drag restores position and reports the failure', (
    t,
  ) async {
    final key = await fixture.open(t, _Api());
    final d = key.currentState!.document!;
    final before = d.pluginObjects.single;
    final target = find.byKey(const ValueKey('study-plugin/word'));
    final origin = t.getTopLeft(target);
    final g = await t.startGesture(
      origin + const Offset(14, 16),
      kind: PointerDeviceKind.mouse,
    );
    await g.moveBy(const Offset(60, 0));
    await g.moveBy(const Offset(2e9, 0));
    await g.up();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(d.pluginObjects.single, same(before));
    expect(t.getTopLeft(target), origin);
    expect(find.textContaining(l10n.studyPluginBatchFailed('')), findsWidgets);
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
