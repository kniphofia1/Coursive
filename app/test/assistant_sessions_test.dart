import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';

import 'support/assistant_models.dart';

class _SessionApi extends FakeApi {
  final reads = <String, Completer<dynamic>>{};
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) =>
      (reads[path] = Completer<dynamic>()).future;

  void finish(String id, {String? pack}) =>
      reads['/agent/sessions/$id']!.complete({
        'kind': pack == null ? 'chat' : 'course',
        'course_id': ?pack,
        'stats': {'topic': id},
        'messages': [
          {'role': 'user', 'text': id},
        ],
      });
}

void main() {
  test("retry reuses the question instead of adding a second bubble", () async {
    final app = FakeApp(_RetryApi());
    final a = AssistantController(app, ScreenContext(), PlayerHub());
    addTearDown(app.dispose);
    addTearDown(a.dispose);
    await a.send("first");
    final original = a.messages.first;
    await a.retryLast();
    expect(a.messages.length, 2);
    expect(a.messages.first, same(original));
  });
  TestWidgetsFlutterBinding.ensureInitialized();
  late _SessionApi api;
  late AssistantController agent;
  setUp(() {
    api = _SessionApi();
    final app = FakeApp(api);
    agent = AssistantController(app, ScreenContext(), PlayerHub());
    addTearDown(app.dispose);
    addTearDown(agent.dispose);
  });

  test('opening a native conversation preserves its opaque identity', () async {
    const id = 'device:A/turn?#';
    final row = ChatSession({
      'id': id,
      'spaceId': 'space/one',
      'canvasId': 'board:one',
    });
    expect(row.spaceId, 'space/one');
    expect(row.canvasId, 'board:one');
    final opened = agent.openSession(row.id);
    const encoded = 'device%3AA%2Fturn%3F%23';
    expect(api.reads.keys, ['/agent/sessions/$encoded']);
    api.finish(encoded);
    await opened;
    expect(agent.sessionId, id);
  });

  for (final fails in [false, true]) {
    test(
      'late history cannot replace the selected messages or scope (error: $fails)',
      () async {
        final old = agent.openSession('a');
        final next = agent.openSession('b');
        api.finish('b', pack: 'math');
        await next;
        if (fails) {
          api.reads['/agent/sessions/a']!.completeError(StateError('offline'));
        } else {
          api.finish('a', pack: 'physics');
        }
        await old;
        expect(agent.sessionId, 'b');
        expect(agent.messages.single.text, 'b');
        expect(agent.course?.id, 'math');
        expect(agent.stats?['topic'], 'b');
      },
    );
  }
}

class _RetryApi extends FakeApi {
  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) async* {
    yield {'type': 'start', 'session_id': 'one'};
    yield {'type': 'message_end', 'error': 'offline'};
  }
}
