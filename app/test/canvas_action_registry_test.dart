import 'dart:async';

import 'package:coursive/features/study_canvas/canvas_action_registry.dart';
import 'package:coursive/features/plugins/plugin_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart' show sheet;

void main() {
  test(
    'one hundred extensions share four groups without taking primary slots',
    () {
      final all = [
        for (var i = 0; i < 9; i++)
          CanvasAction(
            'canvas/a$i',
            'A',
            Icons.add,
            () {},
            primary: i + 1,
            group: CanvasGroup.values[i % 4],
          ),
        for (var i = 0; i < 100; i++)
          CanvasAction(
            'tool$i/action',
            'A',
            Icons.add,
            () {},
            extension: true,
            primary: 100,
          ),
      ];
      expect(CanvasActionRegistry.primary(all, 800).map((a) => a.id), [
        'canvas/a8',
        'canvas/a7',
        'canvas/a6',
        'canvas/a5',
        'canvas/a4',
      ]);
      expect(CanvasActionRegistry.primary(all, 150).length, 2);
      final menu = CanvasActionRegistry.menu(all);
      expect(menu.keys, CanvasGroup.values);
      expect(menu.values.expand((a) => a).where((a) => a.extension).length, 4);
    },
  );
  test(
    'nested changes undo and redo together, pure commands have no history',
    () async {
      final d = sheet();
      addTearDown(d.dispose);
      expect(await d.runAction(() {}), isFalse);
      expect(
        await d.runAction(() async {
          d.checkpoint();
          d.layers.first.name = 'first';
          d.changed();
          await Future<void>.value();
          d.checkpoint();
          d.layers.first.name = 'second';
          d.changed();
        }),
        isTrue,
      );
      expect(d.debugUndoDepth, 1);
      await d.undo();
      expect(d.layers.first.name, isNot('first'));
      d.redo();
      expect(d.layers.first.name, 'second');
      await expectLater(
        d.runAction(() {
          d.checkpoint();
          d.layers.first.name = 'partial';
          throw StateError('cancel');
        }),
        throwsStateError,
      );
      expect(d.layers.first.name, 'second');
    },
  );
  test(
    'unmounted plugin response cannot dispatch into a new document',
    () async {
      final reply = Completer<dynamic>();
      var current = true, calls = 0;
      final client = PluginActionClient(
        call: (method, path, [body]) => reply.future,
        current: () => current,
        onNotification: (_) => calls++,
      );
      final request = PluginActionRequest(pluginId: 'owner', actionId: 'a');
      final result = client.invoke(request);
      current = false;
      reply.complete({
        'requestId': request.requestId,
        'ok': true,
        'notification': {'text': 'late'},
      });
      await result;
      expect(calls, 0);
    },
  );
}
