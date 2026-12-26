import 'package:coursive/l10n/l10n.dart';

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/core/ui_slots.dart';
import 'package:coursive/features/plugins/plugin_actions.dart';
import 'package:coursive/features/plugins/plugin_contributions.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;
import 'support/study_plugins.dart';

/// The shared canvas-object cases the daemon validates too
/// (daemon/internal/pluginfabric/canvas_fixtures_test.go).
Map<String, dynamic> _fixtures() {
  for (final candidate in [
    '${Directory.current.path}/../daemon/internal/pluginfabric/testdata/canvas',
    '${Directory.current.path}/daemon/internal/pluginfabric/testdata/canvas',
  ]) {
    final file = File('$candidate/cases.json');
    if (file.existsSync()) {
      return (jsonDecode(file.readAsStringSync()) as Map)
          .cast<String, dynamic>();
    }
  }
  fail(
    '找不到 daemon/internal/pluginfabric/testdata/canvas：请从仓库根目录或 app/ 运行 flutter test',
  );
}

Map<String, dynamic> _apply(Map base, Map? set) {
  final out = jsonDecode(jsonEncode(base)) as Map<String, dynamic>;
  for (final e in (set ?? const {}).entries) {
    final parts = '${e.key}'.split('.');
    var at = out;
    for (final p in parts.take(parts.length - 1)) {
      at = at[p] as Map<String, dynamic>;
    }
    if (e.value == null) {
      at.remove(parts.last);
    } else {
      at[parts.last] = e.value;
    }
  }
  return out;
}

class _ChangingStore extends PluginStore {
  _ChangingStore(super.app);
  void change(String? state) {
    installed = [
      if (state != null) {'id': 'review-lab', 'title': 'Lab', 'state': state},
    ];
    notifyListeners();
  }
}

void main() {
  testWidgets('disabled and removed renderers preserve a readable export', (
    t,
  ) async {
    final store = _ChangingStore(AppState(DaemonService()))..change('enabled');
    final api = fixture.FixtureApi(withObjects([object('deck-1')]).json());
    final key = await fixture.open(
      t,
      api,
      wrap: (app) =>
          ChangeNotifierProvider<PluginStore>.value(value: store, child: app),
    );
    for (final state in ['disabled', null]) {
      store.change(state);
      await t.pumpAndSettle();
      expect(find.text(l10n.pluginCanvasFallbackMissing), findsOneWidget);
      final card = key.currentState!.document!.pluginObjects.single;
      expect(card.fallback.summary, '先展开定义，再代入。');
      final exported = jsonDecode(
        const JsonEncoder.withIndent('  ').convert(card.json()),
      );
      expect(exported, object('deck-1'));
    }
    await fixture.close(t);
    store.dispose();
    store.app.dispose();
  });

  test(
    'renaming a plugin card preserves its payload and participates in undo',
    () {
      final d = withObjects([object('deck-1')]);
      final before = d.pluginObjects.single;
      d.renamePluginObject(before, '期末复习');
      final again = StudyDocument.fromJson(d.json()).pluginObjects.single;
      expect(again.title, '期末复习');
      expect(again.revision, before.revision + 1);
      expect(again.text, before.text);
      d.undo();
      expect(d.pluginObjects.single.json(), before.json());
    },
  );

  test('the canvas validates every shared fixture as the daemon does', () {
    final f = _fixtures();
    expect(f['schema'], 'coursive/canvas-object@$canvasSchemaVersion');
    final cases = (f['cases'] as List).cast<Map>();
    expect(cases.where((c) => c['code'] == null), isNotEmpty);
    expect(cases.where((c) => c['code'] != null), isNotEmpty);
    for (final c in cases) {
      final problems = validateCanvasObject(
        _apply(f['base'] as Map, c['set'] as Map?),
      );
      if (c['code'] == null) {
        expect(problems, isEmpty, reason: '${c['name']}');
      } else {
        expect(problems, isNotEmpty, reason: '${c['name']}');
        expect(
          '${problems.first.code} at ${problems.first.path}',
          '${c['code']} at ${c['path']}',
          reason: '${c['name']}',
        );
      }
    }
  });

  test('plugin objects save in format 5 and load back unchanged', () {
    expect(sheet().json()['version'], lessThan(5));
    expect(sheet().json().containsKey('plugin_objects'), isFalse);
    final d = withObjects([object('deck-1')]);
    final saved = d.json();
    expect(saved['version'], 5);
    expect(saved['plugin_objects'], [object('deck-1')]);
    final again = StudyDocument.fromJson(jsonDecode(jsonEncode(saved)) as Map);
    expect(again.pluginObjects.single.json(), object('deck-1'));
    expect(
      () => StudyDocument.fromJson({
        ...saved,
        'plugin_objects': [
          {...object('bad'), 'revision': 0},
        ],
      }),
      throwsFormatException,
    );
  });

  test(
    'a batch commits whole as one undo entry, and undo moves the revision',
    () {
      final d = withObjects([]);
      final batch = d.checkPluginBatch('review-lab', {
        'revision': 0,
        'objects': [object('deck-1'), object('deck-2')],
        'label': '钉到画布',
      });
      expect(batch.needsApproval, isFalse);
      d.commitPluginBatch(batch);
      expect(d.pluginObjects.map((o) => o.id), ['deck-1', 'deck-2']);
      expect(d.pluginRevision, 1);
      expect(d.canUndo, isTrue);

      d.undo();
      expect(d.pluginObjects, isEmpty);
      expect(d.pluginRevision, 2);
      d.redo();
      expect(d.pluginObjects, hasLength(2));
      expect(d.pluginRevision, 3);
    },
  );

  test('a stale, invalid or foreign batch commits nothing', () {
    final d = withObjects([object('mine'), object('theirs', plugin: 'lab-two')])
      ..cards.add(
        StudyCard(id: 'card-1', type: 'note', layer: 'main', rect: Rect.zero),
      );
    final before = jsonEncode(d.json());
    void refused(Map batch, String why) {
      expect(
        () => d.commitPluginBatch(d.checkPluginBatch('review-lab', batch)),
        throwsFormatException,
        reason: why,
      );
      expect(jsonEncode(d.json()), before, reason: why);
      expect(d.canUndo, isFalse, reason: why);
    }

    refused({'revision': 0}, 'empty');
    refused({
      'revision': 7,
      'objects': [object('new')],
    }, 'stale canvas revision');
    refused({
      'revision': 0,
      'objects': [
        object('new'),
        {...object('broken'), 'type': 'card'},
      ],
    }, 'one invalid object');
    refused({
      'revision': 0,
      'objects': [object('mine', revision: 3)],
    }, 'object revision mismatch');
    refused({
      'revision': 0,
      'objects': [object('new', revision: 2)],
    }, 'a create past revision 1');
    refused({
      'revision': 0,
      'objects': [object('theirs', revision: 2)],
    }, 'another plugin object');
    refused({
      'revision': 0,
      'delete': ['theirs'],
    }, 'deleting another plugin object');
    refused({
      'revision': 0,
      'objects': [object('lab', plugin: 'lab-two')],
    }, 'writing as another plugin');
    refused({
      'revision': 0,
      'objects': [object('card-1')],
    }, 'an id the canvas already uses');
    refused({
      'revision': 0,
      'objects': [object('mine', revision: 2)],
      'delete': ['mine'],
    }, 'write and delete together');
    refused({
      'revision': 0,
      'delete': ['gone'],
    }, 'deleting what is gone');
  });

  test(
    'an overwrite or delete needs approval, and a change in between refuses it',
    () {
      final d = withObjects([object('mine')]);
      d.connections.add(StudyConnection('edge', 'mine', 'mine-2', ''));
      final overwrite = d.checkPluginBatch('review-lab', {
        'revision': 0,
        'objects': [object('mine', revision: 2, title: '新标题')],
      });
      expect(overwrite.needsApproval, isTrue);
      final delete = d.checkPluginBatch('review-lab', {
        'revision': 0,
        'delete': ['mine'],
      });
      expect(delete.needsApproval, isTrue);

      d.commitPluginBatch(overwrite);
      expect(d.pluginObjects.single.title, '新标题');
      expect(() => d.commitPluginBatch(delete), throwsFormatException);
      expect(d.pluginObjects, hasLength(1));

      d.commitPluginBatch(
        d.checkPluginBatch('review-lab', {
          'revision': d.pluginRevision,
          'delete': ['mine'],
        }),
      );
      expect(d.pluginObjects, isEmpty);
      expect(d.connections, isEmpty);
      d.undo();
      expect(d.pluginObjects.single.title, '新标题');
      expect(d.connections.single.id, 'edge');
    },
  );

  test('the fallback keeps the title, source and data, and export keeps the anchors', () {
    final o = withObjects([object('deck-1')]).pluginObjects.single;
    final model = o.fallback;
    expect(model.title, '复习卡');
    expect(model.pluginId, 'review-lab');
    expect(model.source, '课程视频 00:12–00:34');
    expect(model.summary, '先展开定义，再代入。');
    expect(model.data['cards'], [
      {'front': 'Q1', 'back': 'A1'},
    ]);
    expect(o.json()['sourceAnchors'], object('deck-1')['sourceAnchors']);
  });

  testWidgets('a stroke drawn across a plugin object stays a stroke', (
    t,
  ) async {
    final api = fixture.FixtureApi(withObjects([object('deck-1')]).json());
    final key = await fixture.open(t, api);
    final d = key.currentState!.document!;
    // No plugin store here: the object is drawn through the fallback.
    expect(find.text(l10n.pluginCanvasFallbackMissing), findsOneWidget);
    expect(find.text('复习卡'), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    final pen = await t.startGesture(
      origin + const Offset(300, 380),
      kind: ui.PointerDeviceKind.stylus,
    );
    for (var x = 310; x <= 520; x += 10) {
      await pen.moveTo(origin + Offset(x.toDouble(), 380));
      await t.pump(const Duration(milliseconds: 8));
    }
    await pen.up();
    await t.pumpAndSettle();
    expect(d.strokes, isNotEmpty);
    expect(d.pluginObjects.single.json(), object('deck-1'));
    await fixture.close(t);
  });

  testWidgets(
    'a canvas tool pins an object, and removing it asks nothing and undoes',
    (t) async {
      final slots = UiSlotRegistry()
        ..replaceAll([
          UiSlotContribution(
            target: 'canvas.toolbar.tools',
            id: 'pin',
            pluginId: 'review-lab',
            builder: (context, host) => FilledButton(
              onPressed: () => PluginViewPatchScope.maybeOf(context)!.onPatch(
                'review-lab',
                PluginViewPatch(
                  viewId: 'pin',
                  revision: 0,
                  patch: {
                    'canvas': {
                      'revision': host['canvas_revision'],
                      'objects': [
                        if ((host['canvas_objects'] as List).isEmpty)
                          object('deck-1')
                        else
                          object('deck-1', revision: 2, title: '换一组'),
                      ],
                    },
                  },
                ),
              ),
              child: Text('钉到画布 ${host['lecture_id']}'),
            ),
          ),
        ]);
      final store = PluginStore(AppState(DaemonService()))
        ..installed = [
          {'id': 'review-lab', 'title': '复习卡实验室', 'state': 'enabled'},
        ];
      final api = fixture.FixtureApi(sheet().json());
      final key = await fixture.open(
        t,
        api,
        wrap: (app) => MultiProvider(
          providers: [
            ChangeNotifierProvider<PluginStore>.value(value: store),
            ChangeNotifierProvider.value(value: slots),
          ],
          child: app,
        ),
      );
      final d = key.currentState!.document!;

      Future<void> tools() async {
      await t.tap(find.byKey(const ValueKey('study-menu')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-menu-plugins')));
      await t.pumpAndSettle();
      }
      Future<void> pin() async {
        await t.tap(find.byKey(const ValueKey('review-lab/pin')));
        await t.pumpAndSettle();
      }
      await tools();
      await pin();
      await t.tap(find.text('钉到画布 fixture'));
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.id, 'deck-1');
      await tools();
      expect(
        find.byKey(const ValueKey('canvas/locate-deck-1')),
        findsOneWidget,
      );

      await pin();
      // Overwriting asks first; declining changes nothing.
      await t.tap(find.text('钉到画布 fixture'));
      await t.pumpAndSettle();
      expect(find.text('允许「复习卡实验室」修改画布吗？'), findsOneWidget);
      expect(find.text('覆盖「换一组」'), findsOneWidget);
      await t.tap(find.text('放弃'));
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.title, '复习卡');
      await t.tap(find.text('钉到画布 fixture'));
      await t.pumpAndSettle();
      await t.tap(find.text('应用改动'));
      await t.pumpAndSettle();
      expect(d.pluginObjects.single.title, '换一组');

      await tools();
      await t.tap(find.byKey(const ValueKey('canvas/remove-deck-1')));
      await t.pumpAndSettle();
      expect(d.pluginObjects, isEmpty);
      d.undo();
      expect(d.pluginObjects.single.title, '换一组');

      await key.currentState!.flush();
      expect(api.doc['version'], 5);
      expect((api.doc['plugin_objects'] as List).single['id'], 'deck-1');
      await fixture.close(t);
    },
  );
}
