import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:coursive/features/settings/models_page.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/widgets/toast.dart';

import 'support/study_canvas.dart' as canvas;

import 'package:coursive/features/study_canvas/model/study_document.dart';

import 'support/assistant_models.dart' show FakeApi, FakeApp;

class _CatalogApi extends FakeApi {
  final catalog = Completer<Map<String, dynamic>>();
  Map<String, String>? catalogQuery;

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) {
    if (path == '/agent/catalog/providers') {
      catalogQuery = query;
      return catalog.future;
    }
    return super.get(path, query);
  }
}

void main() {
  testWidgets('manual catalog sync reports the outcome of reloading models', (t) async {
    final api = _CatalogApi(), owner = FakeApp(api);
    final assistant = AssistantController(owner, ScreenContext(), PlayerHub());
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: assistant,
        child: const MaterialApp(home: ModelsPage()),
      ),
    );
    api.read!.complete({'providers': <dynamic>[]});
    await t.pumpAndSettle();
    Future<void> sync() async {
      api.read = null;
      await t.tap(find.byIcon(Icons.more_vert_rounded));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.modelsUpdateCatalog));
      await t.pumpAndSettle();
    }

    await sync();
    expect(api.catalogQuery, {'refresh': '1'});
    expect(api.read, isNull);
    api.catalog.complete({'providers': <dynamic>[]});
    await t.pumpAndSettle();
    expect(find.text(l10n.modelsCatalogUpdated), findsNothing);
    api.read!.complete({
      'selected': {'provider': 'openai', 'model': 'gpt-6.4-test'},
    });
    await t.pumpAndSettle();
    expect(find.text('gpt-6.4-test'), findsOneWidget);
    expect(find.text(l10n.modelsCatalogUpdated), findsOneWidget);

    await sync();
    api.read!.completeError(StateError('模型列表加载失败'));
    await t.pumpAndSettle();
    expect(find.text(l10n.modelsCatalogUpdated), findsNothing);
    expect(find.text('模型列表加载失败'), findsOneWidget);
    expect(Toast.of(t.element(find.byType(ModelsPage))).current?.kind, ToastKind.error);
    await t.pumpWidget(const SizedBox());
    assistant.dispose();
    owner.dispose();
  });

  testWidgets('CLI provider discloses cloud processing on the model page and picker', (t) async {
    final api = FakeApi(), owner = FakeApp(api);
    final assistant = AssistantController(owner, ScreenContext(), PlayerHub());
    final data = {
      'providers': [
        {
          'id': 'antigravity-cli',
          'name': 'Antigravity CLI',
          'configured': true,
          'models': [
            {'id': 'demo', 'name': 'Demo', 'available': true},
          ],
        },
      ],
    };
    assistant.models = data;
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: assistant,
        child: const MaterialApp(home: ModelsPage()),
      ),
    );
    api.read!.complete(data);
    await t.pumpAndSettle();
    final label = find.textContaining('本地登录 · 云端推理');
    final destination = find.textContaining('发送至 Google');
    await t.ensureVisible(destination);
    await t.pumpAndSettle();
    expect(label, findsOneWidget);
    await t.tap(destination);
    await t.pumpAndSettle();
    expect(find.byType(SearchBar), findsOneWidget);
    expect(destination.hitTestable(), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    assistant.dispose();
    owner.dispose();
  });

  testWidgets('canvas sidebar offers the same usable model picker without overflow', (t) async {
    final api = FakeApi(), owner = FakeApp(FakeApi());
    final a = AssistantController(FakeApp(api), ScreenContext(), PlayerHub());
    a.models = {
      'providers': <dynamic>[],
      'selected': {'provider': 'demo', 'model': 'demo-model'},
    };
    await canvas.open(
      t,
      canvas.FixtureApi(StudyDocument().json()),
      wrap: (child) => ChangeNotifierProvider.value(value: a, child: child),
    );
    await t.tap(find.byKey(const ValueKey('study-ai-tab')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('assistant-model-picker')), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const ValueKey('assistant-model-picker')));
    await t.pump();
    api.read!.complete(a.models);
    await t.pumpAndSettle();
    expect(find.byType(SearchBar), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    a.dispose();
    owner.dispose();
  });

  testWidgets('finger scroll reaches every model and selection waits for persistence', (t) async {
    final api = FakeApi(), app = FakeApp(FakeApi());
    final owner = FakeApp(api);
    final a = AssistantController(owner, ScreenContext(), PlayerHub());
    a.models = {
      'providers': [
        {
          'id': 'demo',
          'name': 'Demo',
          'configured': true,
          'models': [
            for (var i = 0; i < 52; i++) {'id': 'model-$i', 'name': 'Model $i', 'available': true},
          ],
        },
      ],
      'selected': {'provider': 'demo', 'model': 'model-0'},
    };
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: a,
        child: MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(onPressed: () => showModelPicker(c), child: const Text('choose')),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('choose'));
    await t.pumpAndSettle();
    expect(t.testTextInput.isVisible, isFalse, reason: 'search does not obscure the initial list');
    final list = find.byKey(const ValueKey('model-picker-list'));
    await t.dragUntilVisible(find.text('Model 51'), list, const Offset(0, -450));
    await t.tap(find.text('Model 51'));
    await t.pump();
    expect(find.byType(SearchBar), findsOneWidget, reason: 'do not dismiss before the write succeeds');
    api.writes.single.complete({
      'selected': {'provider': 'demo', 'model': 'model-51'},
    });
    await t.pumpAndSettle();
    expect(find.byType(SearchBar), findsNothing);
    expect(a.selected?['model'], 'model-51');
    await t.pumpWidget(const SizedBox());
    a.dispose();
    owner.dispose();
    app.dispose();
  });
}
