import 'package:coursive/features/chat/chat_turn_actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/chat_core.dart';

void main() {
  test('new thread has a single root, even after reopening and stale selection', () {
    final turns = <ChatTurn>[
      {'id': 'a'},
      {'id': 'b'},
    ];
    final store = ConversationStore();
    store.fork(turns, 1);
    store.startThread(turns);
    turns.add({'id': 'c'});
    final fresh = ConversationStore()..restore(store.snapshot(turns));
    expect(fresh.versions(turns, turns.single), ['c']);
    fresh.select(turns, turns.single, 'a');
    expect(turns.single['id'], 'c');
    expect(fresh.inactive, isEmpty);
  });
  test('forking never creates more capacity and a new thread gets a fresh budget', () {
    final turns = List<ChatTurn>.generate(299, (i) => {'id': 't$i'});
    final store = ConversationStore();
    store.fork(turns, 2);
    expect(store.canAppend(turns), isTrue);
    expect(store.canAppend(turns, 2), isFalse);
    turns.add({'id': 'next'});
    expect(store.canAppend(turns), isFalse);
    store.startThread(turns);
    expect(store.canAppend(turns, 300), isTrue);
  });
  testWidgets('replacing the first answer restores its complete old path', (t) async {
    final turns = <ChatTurn>[
      {'id': 'a', 'question': 'first'},
      {'id': 'b', 'question': 'second'},
    ];
    final store = ConversationStore();
    store.fork(turns, 0);
    turns.add({'id': 'c', 'question': 'first'});
    final saved = store.snapshot(turns);
    final reopened = ConversationStore()..restore(saved);
    expect(turns.length, 1);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              final versions = reopened.versions(turns, turns.first);
              return ChatTurnActions(
                versions: versions,
                index: versions.indexOf(turns.first['id']),
                select: (id) => setState(() => reopened.select(turns, turns.first, id)),
              );
            },
          ),
        ),
      ),
    );
    expect(find.text('2/2'), findsOneWidget);
    await t.tap(find.byIcon(Icons.chevron_left));
    await t.pump();
    expect(turns.map((t) => t['id']), ['a', 'b']);
    expect(find.text('1/2'), findsOneWidget);
    await t.tap(find.byIcon(Icons.chevron_right));
    await t.pump();
    expect(turns.single['id'], 'c');
  });
  test('Enter during composition cannot send', () {
    final core = ChatCoreController();
    expect(
      core.canSend(const TextEditingValue(text: 'zhong', composing: TextRange(start: 0, end: 5))),
      false,
    );
    expect(core.canSend(const TextEditingValue(text: '中')), true);
  });
}
