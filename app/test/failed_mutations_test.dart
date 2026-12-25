import 'dart:async';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/models.dart' show Bookmark;
import 'package:coursive/features/settings/mineru_settings.dart';
import 'package:provider/provider.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/notifications/notification_center.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/assistant_models.dart';

class _Api extends FakeApi {
  int probes = 0;

  @override
  Future<Object?> put(String path, Object body) async =>
      throw StateError('offline');

  @override
  Future<Object?> post(String path, [Object? body, Duration? timeout]) async {
    probes++;
    return {'ok': true};
  }

  final deletion = Completer<void>();
  final replies = StreamController<Map<String, dynamic>>(sync: true);
  final connected = Completer<void>();

  @override
  Future<void> delete(String path) => deletion.future;

  @override
  Future<Object?> get(String path, [Map<String, String>? query]) async =>
      path == '/api/mineru' ? {'configured': false} : [];

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) {
    connected.complete();
    return replies.stream;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('failed token save never probes a stale credential', (
    tester,
  ) async {
    final api = _Api();
    final app = FakeApp(api);
    addTearDown(app.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChangeNotifierProvider<AppState>.value(
            value: app,
            child: const SingleChildScrollView(child: MinerUSettings()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'fixture');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(api.probes, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  test(
    'bookmark deletion requires acknowledgement and keeps unrelated edits',
    () async {
      SharedPreferences.setMockInitialValues({});
      final api = _Api();
      final first = Bookmark({'id': 1});
      final second = Bookmark({'id': 2});
      final player = LecturePlayer(
        api: api,
        lectureId: 'one',
        prefs: await UiPrefs.load(),
      )..bookmarks = [first];
      addTearDown(api.close);
      addTearDown(player.close);
      final pending = player.deleteBookmark(first);
      player.bookmarks = [...player.bookmarks, second];
      api.deletion.completeError(StateError('offline'));
      await expectLater(pending, throwsStateError);
      expect(player.bookmarks, [first, second]);
    },
  );

  for (final dispose in [false, true]) {
    test('disconnect settles the sending future (dispose: $dispose)', () async {
      final api = _Api();
      final app = FakeApp(api);
      final assistant = AssistantController(app, ScreenContext(), PlayerHub());
      addTearDown(app.dispose);
      addTearDown(api.replies.close);
      if (!dispose) addTearDown(assistant.dispose);
      var sent = false;
      final done = assistant.send('test').then((_) => sent = true);
      await api.connected.future;
      if (dispose) {
        assistant.dispose();
      } else {
        await assistant.stop();
      }
      await Future<void>.delayed(Duration.zero);
      expect(api.replies.hasListener, isFalse);
      expect(sent, isTrue);
      await done;
    });
  }

  testWidgets(
    'failed mark-all leaves notifications unread and available for retry',
    (tester) async {
      final item = {'id': 'one', 'title': 'notice', 'at': 0, 'read': false};
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotificationList(
              onOpen: (_) {},
              events: const Stream.empty(),
              api: (method, path, [body]) async {
                if (method == 'POST') throw StateError('offline');
                return {
                  'items': [item],
                };
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.notificationsMarkAllRead));
      await tester.pump();
      expect(find.text(l10n.notificationsMarkAllRead), findsOneWidget);
      expect(item['read'], isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
