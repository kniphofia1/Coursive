import 'support/compact_view.dart';

import 'package:coursive/features/plugins/plugin_gallery.dart';
import 'package:coursive/l10n/l10n.dart';

import 'dart:async';

import 'package:provider/provider.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/plugins/plugins_page.dart';
import 'package:coursive/widgets/states.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class CatalogStore extends PluginStore {
  CatalogStore(super.app);
  final requests = <Completer<Map<String, dynamic>>>[];
  @override
  bool get ready => true;
  @override
  Future<void> load() async {}
  @override
  Future<Map<String, dynamic>> catalog() {
    final request = Completer<Map<String, dynamic>>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  testWidgets('catalog failure stays readable with the keyboard open', (
    t,
  ) async {
    compactView(t);
    final app = AppState(DaemonService());
    final store = CatalogStore(app);
    pluginsView.value = 0;
    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider<PluginStore>.value(value: store),
        ],
        child: MaterialApp(theme: ThemeData.dark(), home: const PluginsPage()),
      ),
    );
    await t.pump();
    store.requests.single.completeError(StateError('offline ' * 20));
    await t.pumpAndSettle();
    await rotateWithKeyboard(t);
    final retry = find.descendant(
      of: find.byType(ErrorState),
      matching: find.text(l10n.commonRetry),
    );
    await t.ensureVisible(retry);
    await t.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
  });

  test(
    'added catalogs cannot promote an unsigned source to signed install',
    () {
      const row = {
        'id': 'socratic',
        'source': 'index:socratic@1.0.0',
        'catalog': 'Added',
        'version': '1.0.0',
      };
      expect(galleryHostListing(row, null), isNull);
      expect(galleryHostListing(row, {...row, 'source': 'path:other'}), isNull);
      expect(galleryHostListing(row, row), row);
      const local = {
        'id': 'socratic',
        'source': 'path:local',
        'catalog': 'Added',
      };
      expect(galleryHostListing(local, local)?['installedOnly'], true);
    },
  );
  testWidgets(
    'discovery has one search and category set, retry and separate examples',
    (t) async {
      final app = AppState(DaemonService());
      final store = CatalogStore(app);
      pluginsView.value = 0;
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: app),
            ChangeNotifierProvider<PluginStore>.value(value: store),
          ],
          child: const MaterialApp(home: PluginsPage()),
        ),
      );
      await t.pump();
      expect(find.byType(CenteredLoader), findsOneWidget);
      store.requests.single.completeError(StateError('offline'));
      await t.pumpAndSettle();
      expect(find.byType(ErrorState), findsOneWidget);
      expect(find.byType(PluginGallery), findsNothing);
      expect(find.byType(SearchBar), findsOneWidget);
      expect(find.widgetWithText(FilterChip, l10n.commonAll), findsOneWidget);
      expect(find.byType(ChoiceChip), findsNothing);
      final retry = find.descendant(
        of: find.byType(ErrorState),
        matching: find.text(l10n.commonRetry),
      );
      await t.ensureVisible(retry);
      await t.tap(retry);
      await t.pump();
      expect(store.requests, hasLength(2));
      store.requests.last.complete({
        'plugins': [],
        'index': {'error': ''},
      });
      await t.pumpAndSettle();
      expect(find.byType(ErrorState), findsNothing);
      await t.tap(find.text(l10n.pluginsSourcesTab));
      await t.pumpAndSettle();
      expect(find.text(l10n.pluginsCatalogs), findsOneWidget);
      await t.tap(find.text(l10n.galleryTitle));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.galleryBoth));
      await t.pumpAndSettle();
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      await t.tap(find.text(l10n.commonClose));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.pluginsSourcesTab));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.galleryTitle));
      await t.pumpAndSettle();
      expect(
        t.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
        reason: 'reopening the examples reset the comparison',
      );
      await t.tap(find.text(l10n.commonClose));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.pluginsSourcesTab));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.commonRefresh));
      await t.pump();
      expect(store.requests, hasLength(3));
      store.requests.last.complete({'plugins': []});
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      store.dispose();
      app.dispose();
    },
  );
  testWidgets(
    'Android waits for detection and unknown copy keys stay readable',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: SingleChildScrollView(
              child: PluginGallery(
                installed: const {},
                verified: const {},
                loadExamples: () async => [
                  {
                    'id': 'sample',
                    'kind': 'source',
                    'native': true,
                    'copyKey': 'unknown',
                    'files': [],
                    'config': {},
                  },
                ],
                install: (_, _) async => fail('installation'),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining(l10n.galleryUnsupported), findsNothing);
      await t.tap(find.byKey(const ValueKey('example/sample')));
      await t.pumpAndSettle();
      expect(find.text(l10n.galleryDesktop), findsOneWidget);
      expect(find.text(l10n.commonInstall), findsNothing);
    },
  );

  testWidgets(
    'offline examples cover all eight types without an install path',
    (t) async {
      final rows = await loadPluginExamples();
      expect(
        rows.map((r) => r['kind']).toSet(),
        galleryCategories.keys.toSet(),
      );
      expect(galleryCategories.length, 8);
      expect(
        rows.map((e) => e['id']),
        containsAll([
          'campus-lms-source',
          'campus-lecture-source',
          'web-video-captions',
          'coursive-flashcards',
          'coursive-dictionary',
          'guided-review',
        ]),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PluginGallery(
                installed: const {},
                verified: const {},
                install: (_, _) async => fail('preview installation'),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final row in rows) {
        final example = find.byKey(ValueKey('example/${row["id"]}'));
        await t.ensureVisible(example);
        await t.pumpAndSettle();
        await t.tap(example);
        await t.pumpAndSettle();
        expect(find.text(l10n.galleryEntry), findsOneWidget);
        expect(find.text(l10n.galleryBefore), findsOneWidget);
        expect(find.text(l10n.galleryAfter), findsOneWidget);
        expect(find.text(l10n.pluginsPermissions), findsOneWidget);
        expect(find.text(l10n.galleryTree), findsOneWidget);
        expect(find.text(l10n.galleryConfig), findsOneWidget);
        expect(find.text(l10n.commonInstall), findsNothing);
        Navigator.of(t.element(find.byType(AlertDialog))).pop();
        await t.pumpAndSettle();
      }
    },
  );
  testWidgets(
    'host and source identities remain separate on unsupported devices',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PluginGallery(
                installed: const {'host/campus-lms-source'},
                verified: const {
                  'source/campus-lms-source': {'available': false},
                },
                install: (_, _) async => fail('unsupported'),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining(l10n.galleryUnsupported), findsOneWidget);
      expect(find.textContaining(l10n.commonInstalled), findsNothing);
    },
  );
}
