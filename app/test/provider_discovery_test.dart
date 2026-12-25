import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/settings/provider_setup_page.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/assistant_models.dart' show FakeApi, FakeApp;

class _DiscoveryApi extends FakeApi {
  Map? saved;
  @override
  Future<dynamic> saveProvider(
    String id,
    Object body, {
    bool keyOnly = false,
  }) async {
    saved = body as Map;
    return {
      'selected': {'provider': id, 'model': 'manual'},
    };
  }

  final requests = <Completer<dynamic>>[];

  @override
  Future<dynamic> discoverProvider(Object body) {
    final reply = Completer<dynamic>();
    requests.add(reply);
    return reply.future;
  }
}

class ProbeApi extends FakeApi {
  ProbeApi(this.provider, {this.previous, this.status});
  final Map<String, dynamic> provider;
  final Map<String, dynamic>? previous;
  final int? status;
  final probes = <String>[];
  final defaults = <Object>[];
  var saves = 0;
  Map<String, dynamic> get description => {
    'providers': [provider],
    'prefs': previous ?? {},
    'selected': previous,
  };

  @override
  Future<dynamic> saveProvider(
    String id,
    Object body, {
    bool keyOnly = false,
  }) async {
    saves++;
    expect(id, provider['id']);
    expect((body as Map)['api_key'], 'fixture');
    return description;
  }

  @override
  Future<dynamic> put(String path, Object body) async {
    expect(path, '/agent/prefs');
    defaults.add(body);
    return description;
  }

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    expect(path, '/agent/providers/${provider["id"]}/test');
    final id = (body as Map)['model'] as String;
    probes.add(id);
    if (status != null) throw ApiError(status!, 'fixture upstream error');
    return {'model': id, 'latency_ms': 1};
  }
}

Future<void> openSetup(WidgetTester t, ProbeApi api) async {
  final app = FakeApp(api);
  final controller = AssistantController(app, ScreenContext(), PlayerHub())
    ..models = api.description;
  t.view.physicalSize = const Size(1000, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  addTearDown(controller.dispose);
  addTearDown(app.dispose);
  await t.pumpWidget(
    ChangeNotifierProvider.value(
      value: controller,
      child: MaterialApp(
        home: ProviderSetupPage.existing(provider: api.provider),
      ),
    ),
  );
}

Future<void> saveAndTest(WidgetTester t, ProbeApi api) async {
  await openSetup(t, api);
  await t.enterText(find.widgetWithText(TextField, 'API Key'), 'fixture');
  await t.tap(find.text(l10n.commonSave));
  await t.pumpAndSettle();
}

void main() {
  for (final id in ['openai', 'google']) {
    testWidgets(
      'only supported subscription sign-in appears inside $id setup',
      (t) async {
        final api = ProbeApi({
          'id': id,
          'name': id,
          'models': [],
          'access_method': 'oauth',
          'configured': true,
          'key_hint': '…test',
        });
        final app = FakeApp(api);
        final controller = AssistantController(
          app,
          ScreenContext(),
          PlayerHub(),
        )..models = api.description;
        addTearDown(controller.dispose);
        addTearDown(app.dispose);
        await t.pumpWidget(
          ChangeNotifierProvider.value(
            value: controller,
            child: MaterialApp(
              home: ProviderSetupPage.existing(provider: api.provider),
            ),
          ),
        );
        expect(
          find.text(l10n.accessAccount),
          id == 'openai' ? findsOneWidget : findsNothing,
        );
        expect(find.text(l10n.accessKey), findsOneWidget);
        // A signed-in account opens on its own method and offers the saved key.
        expect(
          find.text(l10n.accessSwitchBilling),
          id == 'openai' ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(l10n.accessSaved),
          id == 'openai' ? findsOneWidget : findsNothing,
        );
        if (id == 'openai') {
          expect(find.widgetWithText(TextField, 'API Key'), findsNothing);
          await t.tap(find.text(l10n.accessKey));
          await t.pumpAndSettle();
        }
        expect(find.widgetWithText(TextField, 'API Key'), findsOneWidget);
        expect(find.text(l10n.accessBilling), findsOneWidget);
      },
    );
  }
  for (final (status, reason) in [
    (401, l10n.providerTestAuthentication),
    (403, l10n.providerTestPermission),
    (404, l10n.providerTestMissing),
    (429, l10n.providerTestQuota),
  ]) {
    testWidgets(
      'saved credentials and one failed probe ($status) keep the explicit default',
      (t) async {
        final api = ProbeApi(
          {
            'id': 'fixture',
            'name': 'Fixture',
            'custom': true,
            'base_url': 'https://fixture.invalid',
            'models': [
              {'id': 'deep-research'},
              {'id': 'chat-lite'},
            ],
            'test_model': 'chat-lite',
          },
          previous: {'provider': 'other', 'model': 'my-choice'},
          status: status,
        );
        await saveAndTest(t, api);
        expect(api.probes, ['chat-lite']);
        expect(api.defaults, isEmpty);
        expect(
          find.text(
            "${l10n.providerCredentialSaved}\n${l10n.providerTestFailed('chat-lite', reason)}",
          ),
          findsOneWidget,
        );
      },
    );
  }

  for (final (provider, models, selected) in [
    (
      'google',
      ['deep-research-max-preview', 'gemini-6-flash-lite'],
      'gemini-6-flash-lite',
    ),
    (
      'google',
      ['gemini-17-flash', 'deep-research-max-preview'],
      'gemini-17-flash',
    ),
    ('compatible', ['unknown-mini', 'known-lite'], 'known-lite'),
    ('custom', ['only-chat'], 'only-chat'),
    ('special', ['video-generation', 'deep-research'], null),
  ]) {
    testWidgets('save uses the registry probe for $provider $models', (
      t,
    ) async {
      final api = ProbeApi({
        'id': provider,
        'name': provider,
        'custom': true,
        'base_url': 'https://fixture.invalid',
        'models': [
          for (final id in models)
            {'id': id, 'cost_in': id == 'known-lite' ? 0.1 : null},
        ],
        'test_model': selected,
      });
      await saveAndTest(t, api);
      if (selected == null) {
        expect(api.probes, isEmpty);
        expect(api.defaults, isEmpty);
        expect(find.textContaining(l10n.providerNoTestModel), findsOneWidget);
        expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);
        expect(find.byIcon(Icons.check_circle_rounded), findsNothing);
      } else {
        expect(api.probes, [selected]);
        expect(api.defaults, [
          {'provider': provider, 'model': selected},
        ]);
        expect(
          find.textContaining(l10n.providerTestOk(selected, 1)),
          findsOneWidget,
        );
      }
    });
  }

  testWidgets(
    'retesting a saved provider probes its test model without saving',
    (t) async {
      final api = ProbeApi({
        'id': 'fixture',
        'name': 'Fixture',
        'custom': true,
        'configured': true,
        'key_hint': '…test',
        'base_url': 'https://fixture.invalid',
        'models': [
          {'id': 'chat-lite'},
        ],
        'test_model': 'chat-lite',
      });
      await openSetup(t, api);
      expect(find.text(l10n.providerTestIdleSaved), findsOneWidget);
      await t.tap(find.text(l10n.providerRetest));
      await t.pumpAndSettle();
      expect(api.probes, ['chat-lite']);
      expect(api.saves, 0);
      expect(api.defaults, isEmpty);
      expect(find.text(l10n.providerTestOk('chat-lite', 1)), findsOneWidget);
    },
  );

  testWidgets(
    'provider save preserves automatic image capability and manual overrides',
    (t) async {
      final api = _DiscoveryApi(), app = FakeApp(api);
      final controller = AssistantController(app, ScreenContext(), PlayerHub());
      t.view.physicalSize = const Size(1000, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            home: ProviderSetupPage.existing(
              provider: const {
                'id': 'fixture',
                'name': 'Fixture',
                'custom': true,
                'base_url': 'https://local.invalid',
                'models': [
                  {'id': 'manual'},
                  {'id': 'text', 'vision': false},
                ],
              },
            ),
          ),
        ),
      );
      await t.tap(find.text(l10n.commonSave));
      await t.pump();
      final rows = api.saved!['models'] as List;
      expect((rows.first as Map).containsKey('vision'), isFalse);
      expect(rows.last['vision'], isFalse);
      await t.tap(find.widgetWithText(InputChip, 'manual'));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.workspaceEnabled));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.commonSave));
      await t.pump();
      expect(api.saved!['models'][0]['vision'], isTrue);
      await t.pumpWidget(const SizedBox());
      controller.dispose();
      app.dispose();
    },
  );
  // Adapted from 59774b5 in #82.
  testWidgets(
    'changing the endpoint discards late model lists and leaving discards errors',
    (t) async {
      final api = _DiscoveryApi();
      final app = FakeApp(api);
      final controller = AssistantController(app, ScreenContext(), PlayerHub());
      t.view.physicalSize = const Size(1000, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ChangeNotifierProvider.value(
          value: controller,
          child: MaterialApp(
            home: ProviderSetupPage.existing(
              provider: const {
                'id': 'fixture',
                'name': 'Fixture',
                'custom': true,
                'base_url': 'https://one.invalid',
              },
            ),
          ),
        ),
      );
      expect(find.text(l10n.providerFromCatalog), findsNothing);
      final fetch = find.text(l10n.providerFetchModels);
      await t.tap(fetch);
      await t.pump();
      await t.enterText(
        find.widgetWithText(TextField, 'Base URL'),
        'https://two.invalid',
      );
      await t.pump();
      await t.tap(fetch);
      await t.pump();
      expect(api.requests, hasLength(2));
      api.requests[1].complete({
        'models': [
          {'id': 'second-model'},
        ],
      });
      await t.pumpAndSettle();
      api.requests.first.complete({
        'models': [
          {'id': 'stale-model'},
        ],
      });
      await t.pumpAndSettle();
      expect(find.text('second-model'), findsOneWidget);
      expect(find.text('stale-model'), findsNothing);
      await t.tap(fetch);
      await t.pump();
      await t.pumpWidget(const SizedBox());
      api.requests.last.completeError(StateError('late response'));
      await t.pump();
      expect(t.takeException(), isNull);
      controller.dispose();
      app.dispose();
    },
  );
}
