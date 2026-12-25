import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/chat/chat_message_view.dart';
import 'package:coursive/features/chat/chat_session_adapter.dart';
import 'package:coursive/features/chat/chat_message.dart';
import 'package:coursive/features/chat/chat_cards.dart';
import 'package:coursive/features/plugins/declarative_renderer.dart';
import 'package:coursive/features/practice/quiz.dart';
import 'package:coursive/features/plugins/plugin_views.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/app_state.dart';
import 'package:provider/provider.dart';
import 'package:coursive/widgets/timestamp_links.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';
import 'package:coursive/widgets/ui_fabric/components/formula.dart';
import 'package:coursive/widgets/ui_fabric/components/plot.dart';

void main() {
  testWidgets('a resolved reference can be pinned; a missing one cannot', (t) async {
    final pinned = <String>[];
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoursiveMarkdown(
            '```ui:ref\nkind: quiz id: q\n```\n```ui:ref\nkind: quiz id: gone\n```',
            fabric: UiFabricContext(
              UiFabricSurface.sidebar,
              scopeId: 'a',
              store: UiFabricSessionStore(),
              resolveRef: (kind, id) => id == 'q' ? const Text('Quiz q') : null,
              onPinBlock: (block, _) => pinned.add(block.kind),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Quiz q'), findsOneWidget);
    expect(find.text('无法在此处查看该内容'), findsOneWidget);
    await t.tap(find.byTooltip('钉到画布'));
    expect(pinned, ['ref']);
  });
  for (final reduced in [true, false]) {
    testWidgets('flip and arrow navigation, reduced=$reduced', (t) async {
      final host = UiFabricContext(
        UiFabricSurface.reader,
        scopeId: 'a',
        store: UiFabricSessionStore(),
      );
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: CoursiveMarkdown(
                '```ui:cards\nfront | back\nnext | definition\n```',
                fabric: host,
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('front', findRichText: true));
      await t.pumpAndSettle();
      expect(find.text('back', findRichText: true), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      expect(find.text('next', findRichText: true), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await t.pumpAndSettle();
      expect(find.text('front', findRichText: true), findsOneWidget);
    });
  }
  testWidgets('flow paths, timestamps, and cyclic input', (t) async {
    var seek = 0;
    final host = UiFabricContext(
      UiFabricSurface.sidebar,
      scopeId: 'a',
      store: UiFabricSessionStore(),
      onSeek: (s) => seek = s,
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CoursiveMarkdown(
            '```ui:flow\ndir: LR\nA[Start] -> B[Next [01:20]]: ok\nB -> C[End]\nC -> A\n```',
            fabric: host,
          ),
        ),
      ),
    );
    await t.tap(find.text('Start', findRichText: true));
    await t.pump();
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Material &&
            w.color ==
                Theme.of(t.element(find.byType(Scaffold)))
                    .colorScheme
                    .primaryContainer,
      ),
      findsNWidgets(3),
    );
    await t.tap(find.byType(TimestampChip));
    expect(seek, 80);
  });
  testWidgets(
    'turn-bound references resolve only authorized data and revoke a disabled plugin',
    (t) async {
      final store = PluginStore(AppState(DaemonService()))
        ..installed = [
          {
            'id': 'demo',
            'state': 'enabled',
            'views': ['checklist'],
          },
        ];
      final message = ChatMessageModel(
        onAction: (_) {},
        blocks: [
          ChatBlock.tool(id: 'a', name: 'create_quiz')
            ..details = {
              'quiz': {'id': 'q', 'title': 'Practice', 'count': 1},
            },
          ChatBlock.tool(id: 'b', name: 'generate_timeline')
            ..details = {
              'lecture_id': 'lec',
              'timeline': [
                {'start_ms': 0, 'title': 'Intro'},
              ],
            },
          ChatBlock.tool(id: 'c', name: 'demo__list')
            ..details = {
              'view': {
                'plugin': 'demo',
                'kind': 'checklist',
                'data': {'items': []},
              },
            },
        ],
      );
      final md = [
        for (final ref in ['quiz:q', 'timeline:lec', 'plugin:c', 'quiz:other'])
          '```ui:ref\nkind: ${ref.split(':').first} id: ${ref.split(':').last}\n```',
      ].join('\n');
      message.blocks.add(ChatBlock.text(md));
      Widget build() => ChangeNotifierProvider.value(
        value: store,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ChatMessageView(model: message, busy: false),
            ),
          ),
        ),
      );
      await t.pumpWidget(build());
      expect(find.byType(QuizCard), findsOneWidget);
      expect(find.byType(AssistantOutlineCard), findsOneWidget);
      expect(find.byType(PluginView), findsOneWidget);
      expect(find.text('无法在此处查看该内容'), findsOneWidget);
      store.installed.clear();
      await t.pumpWidget(build());
      expect(find.byType(PluginView), findsNothing);
    },
  );
  testWidgets(
    'declarative math, sample charts and refs retain action and size boundaries',
    (t) async {
      var action = '';
      Widget build(int limit) => MaterialApp(
        home: Scaffold(
          body: DeclarativeRenderer(
            maxText: limit,
            onAction: (a, _) => action = a,
            document: {
              'body': {
                'type': 'column',
                'children': [
                  {'type': 'math', 'tex': 'x^2'},
                  {
                    'type': 'chart',
                    'values': [2, 4, 1],
                  },
                  {'type': 'mediaRef', 'time': '00:20', 'action': 'seek'},
                  {
                    'type': 'sourceRef',
                    'label': 'source',
                    'onPress': {'action': 'read'},
                  },
                  {
                    'type': 'sourceRef',
                    'label': 'odd',
                    'action': 'open',
                    'onPress': 'bad',
                  },
                ],
              },
            },
          ),
        ),
      );
      await t.pumpWidget(build(20));
      expect(find.byType(FabricMath), findsOneWidget);
      expect(find.byType(FabricSeries), findsOneWidget);
      await t.tap(find.byType(TimestampChip));
      expect(action, 'seek');
      await t.tap(find.byType(RefChip).first);
      expect(action, 'read');
      await t.tap(find.text('odd'));
      expect(action, 'open');
      expect(t.takeException(), isNull);
      await t.pumpWidget(build(1));
      expect(find.byType(DeclarativeErrorView), findsOneWidget);
    },
  );
}
