import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/chat/chat_citations.dart';
import 'package:coursive/features/chat/chat_session_adapter.dart';
import 'package:coursive/features/study_canvas/study_citations.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/timestamp_links.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';

class _RouteCanvas implements Canvas {
  final paths = <Rect>[];
  @override
  void drawPath(Path path, Paint paint) {
    if (paint.style == PaintingStyle.stroke) paths.add(path.getBounds());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  testWidgets('narrow cyclic diagrams scale within the reading column', (
    t,
  ) async {
    final host = UiFabricContext(
      UiFabricSurface.canvas,
      scopeId: 'cycle',
      store: UiFabricSessionStore(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 220,
            child: CoursiveMarkdown(
              '~~~ui:flow\ndir: LR\nA[First] -> B[Upper]\nA -> C[Lower]\nB -> D[Last]\nC -> D\nD -> A: repeat\n~~~',
              fabric: host,
            ),
          ),
        ),
      ),
    );
    final first = find.text('First', findRichText: true);
    final last = find.text('Last', findRichText: true);
    expect(first, findsOneWidget);
    final graph = find
        .ancestor(
          of: first,
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.child is SizedBox && w.painter != null,
          ),
        )
        .first;
    final box = t.renderObject<RenderBox>(graph);
    final route = _RouteCanvas();
    t.widget<CustomPaint>(graph).painter!.paint(route, box.size);
    final bottom = box.globalToLocal(
      t.getBottomLeft(find.text('Lower', findRichText: true)),
    );
    expect(route.paths.last.bottom, greaterThan(bottom.dy));
    expect(route.paths.last.bottom, lessThan(box.size.height));
    expect(t.getTopRight(last).dx, lessThanOrEqualTo(220));
    expect(t.getCenter(first).dx, lessThan(t.getCenter(last).dx));
    expect(
      t.getCenter(find.text('Upper', findRichText: true)).dy,
      lessThan(t.getCenter(find.text('Lower', findRichText: true)).dy),
    );
  });

  testWidgets('comparison shares a wider explanation column across all rows', (
    t,
  ) async {
    final host = UiFabricContext(
      UiFabricSurface.sidebar,
      scopeId: 'comparison',
      store: UiFabricSessionStore(),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 620,
            child: CoursiveMarkdown(
              '~~~ui:compare\ncols: ID | Explanation\nA | A much longer explanation that needs room\nB | Fine\n~~~',
              fabric: host,
            ),
          ),
        ),
      ),
    );
    double left(String label) =>
        t.getTopLeft(find.text(label, findRichText: true)).dx;
    expect(left('Explanation'), lessThan(310));
    expect(left('Fine'), closeTo(left('Explanation'), 1));
    expect(left('A'), closeTo(left('ID'), 1));
  });

  for (final width in [340.0, 680.0]) {
    testWidgets('streaming and interactive fields at $width', (t) async {
      var ask = '', source = '', time = 0;
      final host = UiFabricContext(
        UiFabricSurface.sidebar,
        scopeId: 's',
        store: UiFabricSessionStore(),
        onAskFollowup: (s) => ask = s,
        onSeek: (s) => time = s,
        onFollowEvidence: (s) => source = s,
        prepareEvidence: (s) => studyEvidenceMarkdown(s, [
          {'id': 'e1'},
        ]),
      );
      Widget build(String s) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(
              width: width,
              child: CoursiveMarkdown(
                s,
                fabric: host,
                isStreaming: true,
                evidenceBuilder: (id, label) => Text('cite-$id'),
              ),
            ),
          ),
        ),
      );
      const start = '```ui:steps\n1. First | body [01:02] [[e:e1]]\n';
      await t.pumpWidget(build(start));
      expect(find.byType(LinearProgressIndicator), findsWidgets);
      await t.tap(find.text('First', findRichText: true));
      await t.pump(const Duration(milliseconds: 40));
      expect(find.byType(TimestampChip), findsOneWidget);
      await t.pumpWidget(
        build(
          '${start}2. More | text\n```\n```ui:check\nq: Sum?\na: *four\na: five\nwhy: math\n```\n```ui:compare\ncols: K | A | B\nx | a | b\nverdict: Summary\n```\n```ui:actions\n- ask: More?\n- open_source: e1\n- seek: 02:01\n```',
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('cite-e1'), findsOneWidget);
      await t.tap(find.byType(TimestampChip));
      expect(time, 62);
      await t.tap(find.text('此步不懂'));
      expect(ask, contains('First'));
      await t.tap(find.text('four', findRichText: true));
      await t.pumpAndSettle();
      expect(find.text('回答正确'), findsOneWidget);
      expect(find.text('Summary', findRichText: true), findsOneWidget);
      for (final label in ['More?', '查看来源', '02:01']) {
        await t.ensureVisible(find.text(label));
        await t.pumpAndSettle();
        await t.tap(find.text(label));
      }
      expect((ask, source, time), ('More?', 'e1', 121));
      expect(t.takeException(), isNull);
    });
  }
  testWidgets(
    'unstarred choices with a separate answer are safe before picking',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoursiveMarkdown(
              '```ui:check\nq: one?\na: A | B\nanswer: B\n```',
              fabric: UiFabricContext(
                UiFabricSurface.reader,
                scopeId: 'question',
                store: UiFabricSessionStore(),
              ),
            ),
          ),
        ),
      );
      // The option, not its letter badge.
      await t.tap(find.text('B', findRichText: true).last);
      await t.pumpAndSettle();
      expect(find.text('回答正确'), findsOneWidget);
    },
  );
  testWidgets('shared live citation entry works with no onAction', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatCitations(
            model: ChatMessageModel.canvas({'id': 't'}),
            text: '```ui:check\nq: choose\na: *yes\n',
            live: true,
            lecture: '',
          ),
        ),
      ),
    );
    expect(find.text('yes', findRichText: true), findsOneWidget);
  });
}
