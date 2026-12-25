import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/widgets/coursive_markdown.dart';
import 'package:coursive/widgets/ui_fabric/fabric_context.dart';
import 'package:coursive/widgets/timestamp_links.dart';
import 'package:coursive/widgets/ui_fabric/fabric_state.dart';

void main() {
  for (final mode in Brightness.values) {
    testWidgets('native disclosures, sort and local task state $mode', (
      t,
    ) async {
      final host = UiFabricContext(
        UiFabricSurface.reader,
        scopeId: 'doc',
        store: UiFabricSessionStore(),
      );
      const text =
          '> [!proof]- Proof\n> consequence\n<details><summary>hint</summary>secret</details>\n- [ ] read\n| rank | tag |\n| --- | --- |\n| 10 | first |\n| 2 | second |';
      Widget build() => MaterialApp(
        theme: ThemeData(brightness: mode),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: SelectionArea(
              child: SingleChildScrollView(
                child: CoursiveMarkdown(text, fabric: host),
              ),
            ),
          ),
        ),
      );
      await t.pumpWidget(build());
      for (final pair in [('Proof', 'consequence'), ('hint', 'secret')]) {
        expect(find.text(pair.$2, findRichText: true), findsNothing);
        await t.tap(find.text(pair.$1, findRichText: true));
        await t.pumpAndSettle();
        expect(find.text(pair.$2, findRichText: true), findsOneWidget);
      }
      await t.tap(find.byType(Checkbox));
      await t.pumpAndSettle();
      await t.pumpWidget(build());
      expect(t.widget<Checkbox>(find.byType(Checkbox)).value, true);
      await t.tap(find.text('rank'));
      await t.pumpAndSettle();
      expect(
        t.getTopLeft(find.text('second', findRichText: true)).dy,
        lessThan(t.getTopLeft(find.text('first', findRichText: true)).dy),
      );
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('callout fields keep source offsets and leave code as code', (
    t,
  ) async {
    final offsets = <int>[];
    const text =
        'intro\n> [!example] E\n> first line\n> see [01:02] here\n> ```\n> [02:03] in code\n> ```';
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MarkdownTimeScope(
            clock: ValueNotifier(null),
            bind: (stamp) {
              offsets.add(stamp.offset);
              return (id: '', until: 0, open: () {});
            },
            child: CoursiveMarkdown(
              text,
              fabric: UiFabricContext(
                UiFabricSurface.reader,
                scopeId: 'doc',
                store: UiFabricSessionStore(),
              ),
            ),
          ),
        ),
      ),
    );
    expect(offsets, [text.indexOf('[01:02]')]);
    expect(find.byType(TimestampChip), findsOneWidget);
  });
}
