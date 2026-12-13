import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/plugins/plugins_page.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:flutter_test/flutter_test.dart';

class _Catalog extends Api {
  _Catalog() : super('', '');
  final pending = <Completer<dynamic>>[];
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) {
    expect(path, '/api/plugins/resolved');
    pending.add(Completer<dynamic>());
    return pending.last.future;
  }
}

class _App extends AppState {
  _App() : super(DaemonService());
  @override
  final _Catalog api = _Catalog();
}

class _Upgrade extends PluginStore {
  _Upgrade() : super(_App());
  List<String>? approved;
  @override
  Future<Map<String, dynamic>> preview(String source) async => {
    'token': 'preview',
    'official': true,
    'manifest': {
      'title': '复习卡',
      'version': '0.2.0',
      'icon': 'extension',
      'permissions': [
        {'id': 'library.read', 'label': '读取课程资料'},
        {'id': 'library.write', 'label': '写入笔记、练习和日程'},
      ],
    },
    'update': {
      'from': '0.1.0',
      'added_permissions': ['library.write'],
    },
  };
  @override
  Future<Map<String, dynamic>> confirm(
    String token, {
    List<String> added = const [],
  }) async {
    approved = added;
    return {'state': 'enabled', 'title': '复习卡'};
  }
}

Widget _page(_Upgrade store) => ChangeNotifierProvider<PluginStore>.value(
  value: store,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => installPlugin(context, 'fixture'),
          child: const Text('upgrade'),
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'only the latest resolved catalog can mount plugins, loss clears grants',
    () async {
      final app = _App();
      final store = PluginStore(app);
      addTearDown(store.dispose);
      final stale = store.load();
      final live = store.load();
      app.api.pending.last.complete({
        'plugins': [
          {'id': 'words', 'state': 'disabled', 'granted': []},
        ],
        'services': [
          {'id': 'document.parse'},
        ],
      });
      await live;
      app.api.pending.first.complete({
        'plugins': [
          {'id': 'words', 'state': 'enabled'},
        ],
      });
      await stale;
      expect(store.active, isEmpty);
      expect(store.services.single['id'], 'document.parse');
      expect(store.byId('words')!['state'], 'disabled');
      final failed = store.load();
      app.api.pending.last.completeError(StateError('offline'));
      await failed;
      expect(store.error, isA<StateError>());
      expect(store.installed, isEmpty);
      expect(store.services, isEmpty);
    },
  );

  testWidgets('an expanded grant requires a separate decision before confirm', (
    t,
  ) async {
    final store = _Upgrade();
    addTearDown(store.dispose);
    await t.pumpWidget(_page(store));
    for (final allow in [false, true]) {
      await t.tap(find.text('upgrade'));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.memoryUpdated));
      await t.pumpAndSettle();
      expect(store.approved, isNull);
      expect(find.textContaining('写入笔记、练习和日程'), findsOneWidget);
      expect(find.textContaining('读取课程资料'), findsNothing);
      await t.tap(
        find.text(allow ? l10n.pluginsReviewGrant : l10n.commonCancel).last,
      );
      await t.pumpAndSettle();
    }
    expect(store.approved, ['library.write']);
  });
}
