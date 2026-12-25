import 'dart:async';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/assistant_models.dart';

class _App extends FakeApp {
  _App(super.client);
  @override
  bool get connected => true;
}

class _Feed extends FakeApi {
  final replies = StreamController<Map<String, dynamic>>(sync: true);
  final connecting = Completer<void>();
  final schedules = <Completer<Object?>>[];

  @override
  Future<Object?> get(String path, [Map<String, String>? query]) {
    if (path == '/api/schedule') {
      final current = Completer<Object?>();
      schedules.add(current);
      return current.future;
    }
    if (path == '/api/plugins/resolved') {
      return Future.value({
        'plugins': [
          {'id': 'broken', 'state': 'enabled', 'contributes': false},
          {
            'id': 'one',
            'state': 'enabled',
            'contributes': {
              'actions': [
                {'id': 'open'},
              ],
            },
          },
        ],
      });
    }
    return Future.value([]);
  }

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) {
    connecting.complete();
    return replies.stream;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Feed feed;
  late _App app;
  setUp(() {
    feed = _Feed();
    app = _App(feed);
  });
  tearDown(() {
    app.dispose();
    feed.close();
  });

  test(
    'unrecognized plugin contributions cannot disable other plugins',
    () async {
      final plugins = PluginStore(app);
      addTearDown(plugins.dispose);
      await plugins.load();
      expect(plugins.entries('actions').single.pluginId, 'one');
    },
  );

  test('a superseded schedule read cannot roll back a newer result', () async {
    final store = ScheduleStore(app);
    addTearDown(store.dispose);
    final next = store.load();
    feed.schedules.last.complete([
      {'id': 'fresh'},
    ]);
    await next;
    feed.schedules.first.complete([
      {'id': 'old'},
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(store.items.single.id, 'fresh');
  });

  test('invalid stream metadata does not break later replies', () async {
    final chat = AssistantController(app, ScreenContext(), PlayerHub());
    addTearDown(chat.dispose);
    final sending = chat.send('question');
    await feed.connecting.future;
    feed.replies
      ..add({'type': 'start', 'session_id': false})
      ..add({
        'type': 'text',
        'delta': {'data': true},
      })
      ..add({'type': 'text', 'delta': 'answer'})
      ..add({'type': 'tool_start', 'id': 'a', 'name': 'tool'})
      ..add({'type': 'tool_end', 'id': 'a', 'ms': 'unknown'})
      ..add({
        'type': 'message_end',
        'usage': {'input': true},
      })
      ..add({
        'type': 'message_end',
        'usage': {'input': 2},
      });
    await feed.replies.close();
    await sending;
    expect(chat.sessionId, isNull);
    expect(chat.messages.last.blocks.first.text, 'answer');
    expect(chat.messages.last.blocks.last.running, isFalse);
    expect(chat.messages.last.usage?['input'], 2);
  });
}
