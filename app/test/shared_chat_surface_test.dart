import 'dart:io' show Platform;

import 'package:coursive/features/assistant/assistant_panel.dart';
import 'package:coursive/features/assistant/assistant_presentation.dart';
import 'package:coursive/features/assistant/assistant_controller.dart';
import 'package:coursive/features/chat/chat_message_view.dart';
import 'package:coursive/features/chat/chat_citations.dart';
import 'package:coursive/widgets/coursive_markdown.dart';

import 'support/shell_fixture.dart' as shell;

import 'package:coursive/core/api.dart';
import 'package:coursive/core/chat_core.dart';
import 'package:coursive/features/chat/chat_session_adapter.dart';
import 'package:coursive/features/chat/shared_chat_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _OfflineApi implements Api {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('three chat hosts share a live question, Markdown and citation tree', (t) async {
    const answer = r'**Answer** 42 $x^2$';
    void checkTree() {
      final view = find.byType(ChatMessageView);
      expect(find.descendant(of: view, matching: find.text('Question')), findsOneWidget);
      final citations = find.descendant(of: view, matching: find.byType(ChatCitations));
      expect(citations, findsOneWidget);
      final inner = find.descendant(of: citations, matching: find.byType(CoursiveMarkdown));
      final markdown = t.widget<CoursiveMarkdown>(inner);
      expect(markdown.data, answer);
      expect(markdown.isStreaming, isTrue);
      expect(t.takeException(), isNull);
    }

    for (final placement in [AssistantPlacement.docked, AssistantPlacement.embedded]) {
      final (_, assistant) = await shell.pump(t, AssistantPanel(placement, key: ValueKey(placement)));
      assistant.messages = [
        ChatMessage.user('Question'),
        ChatMessage.assistant()
          ..blocks.add(ChatBlock.text(answer))
          ..streaming = true,
      ];
      assistant.notifyListeners();
      await t.pump();
      checkTree();
      await t.pumpWidget(const SizedBox.shrink());
    }
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final session = CanvasConversationAdapter(
      api: _OfflineApi(),
      thread: 'thread',
      canvas: 'board',
      core: ChatCoreController(),
      turns: const [
        {'id': 'turn', 'question': 'Question', 'answer': answer, 'state': 'running'},
      ],
      busy: true,
      send: (_, _) async => fail('send'),
      cancel: () async => fail('stop'),
      remove: (_, _) async => fail('detach'),
    );
    for (final anchored in [true, false]) {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SharedChatSurface<Map>(
              session: session,
              controller: scroll,
              anchored: anchored,
              shrinkWrap: !anchored,
            ),
          ),
        ),
      );
      checkTree();
    }
    await t.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('switching layout retains message order and never restarts a live run', (tester) async {
    var stops = 0;
    final sends = <Map?>[];
    final turns = [
      {'id': 'question', 'question': 'Ask', 'state': 'done'},
      {'id': 'response', 'answer': 'Reply', 'state': 'running'},
    ];
    final session = CanvasConversationAdapter(
      api: _OfflineApi(),
      thread: 'private',
      canvas: 'opaque',
      core: ChatCoreController(),
      turns: turns,
      busy: true,
      send: (_, retry) async {
        sends.add(retry);
      },
      cancel: () async {
        stops++;
      },
      remove: (_, _) async => true,
    );
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    const key = ValueKey('conversation');
    Widget surface(bool anchored) => MaterialApp(
      home: Material(
        child: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 240,
              height: 240,
              child: ColoredBox(
                color: Colors.white,
                child: SharedChatSurface<Map>(
                  session: session,
                  controller: scroll,
                  anchored: anchored,
                  padding: const EdgeInsets.all(8),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    late (Size, Size) anchoredSizes;
    for (final anchored in [true, false]) {
      await tester.pumpWidget(surface(anchored));
      await tester.pumpAndSettle();
      expect(find.text('Ask'), findsOneWidget);
      expect(tester.widget<CoursiveMarkdown>(find.byType(CoursiveMarkdown)).data, 'Reply');
      final content = tester.getRect(find.byKey(key)).deflate(8);
      final question = tester.getRect(find.byKey(const ValueKey('question')));
      final response = tester.getRect(find.byKey(const ValueKey('response')));
      for (final row in [question, response]) {
        expect(row.height, greaterThan(0));
        expect(row.width, content.width);
        expect(row.intersect(content), row);
      }
      expect(question.top, lessThan(response.top));
      expect(question.bottom, response.top);
      if (anchored) {
        expect(question.top, content.top);
        anchoredSizes = (question.size, response.size);
      } else {
        expect(response.bottom, content.bottom);
        expect((question.size, response.size), anchoredSizes);
      }

      // The reference image uses macOS font rasterization. Check the same
      // layout on every host without comparing antialiasing across platforms.
      if (anchored && Platform.isMacOS) {
        await expectLater(find.byKey(key), matchesGoldenFile('goldens/chat_layout.png'));
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(stops, 0);
    expect(sends, isEmpty);
    await session.stop();
    await session.submit('again', retry: turns.first);
    expect(stops, 1);
    expect(sends.single, same(turns.first));
  });
}
