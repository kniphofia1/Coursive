import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/features/settings/knowledge_settings.dart';
import 'package:coursive/features/settings/settings_common.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

/// Answers settings writes with what was sent; Notion is not connected.
class _Api extends Api {
  _Api() : super('http://127.0.0.1:9', 'test');
  final puts = <Map>[];

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      path == '/api/notion' ? {'connected': false} : {};

  @override
  Future<dynamic> put(String path, Object? body, [Duration? timeout]) async {
    puts.add(body as Map);
    return body;
  }
}

class _App extends AppState {
  _App(this.client) : super(DaemonService());
  final Api client;
  @override
  Api get api => client;
  @override
  Stream<Map<String, dynamic>> get events => const Stream.empty();
}

void main() {
  testWidgets('the sync scope picks courses and leaves out transcripts', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(900, 1400));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final api = _Api();
    final app = _App(api)
      ..courses = [
        Course({'id': 'c1', 'title': '海洋地质学'}),
        Course({'id': 'c2', 'title': '流体力学'}),
      ];
    final settings = ServerSettings(api);
    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: app),
          ChangeNotifierProvider(create: (_) => DaemonService()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: KnowledgeSettings(settings: settings),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    // Connections come first, then what they carry.
    expect(
      t.getTopLeft(find.text('Obsidian')).dy,
      lessThan(t.getTopLeft(find.text(l10n.knowledgeScopeTitle)).dy),
    );
    expect(find.text(l10n.knowledgeScopeAll), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('knowledge-scope-courses')));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.knowledgeScopeChosen));
    await t.pumpAndSettle();
    final save = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(FilledButton, l10n.commonSave),
    );
    // Nothing chosen yet: saving waits for a course.
    expect(find.text(l10n.knowledgeScopeNone), findsOneWidget);
    expect(t.widget<FilledButton>(save).onPressed, isNull);
    await t.tap(find.text('流体力学'));
    await t.pumpAndSettle();
    await t.tap(save);
    await t.pumpAndSettle();
    expect(api.puts.last, {
      'knowledge.scope': {
        'courses': ['c2'],
      },
    });
    expect(find.text(l10n.knowledgeScopeSome(1)), findsOneWidget);

    await t.tap(find.byKey(const ValueKey('knowledge-scope-transcripts')));
    await t.pumpAndSettle();
    expect(api.puts.last, {
      'knowledge.scope': {
        'courses': ['c2'],
        'skip_transcripts': true,
      },
    });
  });
}
