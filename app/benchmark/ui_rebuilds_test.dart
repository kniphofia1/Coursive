import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/features/settings/library_sync_page.dart';
import 'package:coursive/features/settings/settings_common.dart';

import '../test/support/study_canvas.dart' as fixture;
import '../test/support/canvas_assistant_drawer.dart'
    show DrawerApi, board, show, query, byKey;

// Run with flutter test --no-pub --concurrency=1 benchmark/ui_rebuilds_test.dart.
// Trial zero warms the scene. Compare trials 1–10 on the same Flutter engine.
// RSS includes the Flutter test runtime. Rebuild counts include new elements.
void main() {
  testWidgets('20 sync progress events', (tester) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final events = StreamController<Map<String, dynamic>>(sync: true);
    await tester.pumpWidget(
      MaterialApp(
        home: LibrarySyncPage(
          events: events.stream,
          api: (_, _, [_]) async => {
            'configured': true,
            'running': true,
            'url': 'https://example.invalid/',
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    var widgets = 0;
    var headers = 0;
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    debugOnRebuildDirtyWidget = (element, built) {
      if (element.widget is IntegrationHeader) headers++;
      widgets++;
    };
    for (var j = 0; j < 11; j++) {
      widgets = headers = 0;
      final clock = Stopwatch()..start();
      for (var i = 0; i < 20; i++) {
        events.add({
          'type': 'sync_progress',
          'data': {'total': 220, 'done': 1 + i + j * 20},
        });
        await tester.pump(const Duration(milliseconds: 16));
      }
      clock.stop();
      debugPrint(
        'SYNC trial=$j us=${clock.elapsedMicroseconds} widgets=$widgets headers=$headers rss=${ProcessInfo.currentRss}',
      );
    }
    debugOnRebuildDirtyWidget = null;
    expect(find.textContaining('220 / 220'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    addTearDown(events.close);
  });
  testWidgets('10 partial answers while reading a long thread', (t) async {
    final api = DrawerApi(board().json())
      ..answer = 'Previous answer with text wrapping across the drawer. ' * 100;
    await fixture.open(t, api);
    await show(t);
    await query(t, 'Previous question');
    await t.pumpAndSettle();
    api.pending = Completer<Map>();
    await query(t, 'Anchored question');
    final question = byKey("drawer-turn-${api.request!['turn_id']}");
    final position = Scrollable.of(t.element(question)).position;
    Future<void> partial(int length) async {
      api.pending!.complete({
        'id': 'job',
        'state': 'running',
        'partial_answer': 'w' * length,
      });
      api.pending = Completer<Map>();
      await t.pump(const Duration(milliseconds: 180));
      await t.pump(const Duration(milliseconds: 180));
      await t.pump();
    }

    await partial(250);
    var widgets = 0;
    var texts = 0;
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    debugOnRebuildDirtyWidget = (element, built) {
      if (element.widget is TextField) texts++;
      widgets++;
    };
    for (var j = 0; j < 11; j++) {
      widgets = texts = 0;
      final clock = Stopwatch()..start();
      for (var i = 0; i < 10; i++) {
        await partial(251 + j * 10 + i);
      }
      clock.stop();
      debugPrint(
        'DRAWER trial=$j us=${clock.elapsedMicroseconds} widgets=$widgets fields=$texts rss=${ProcessInfo.currentRss}',
      );
    }
    debugOnRebuildDirtyWidget = null;
    await partial(399);
    final extent = position.maxScrollExtent;
    await partial(400);
    expect((position.maxScrollExtent - extent).abs(), lessThan(40));
    final y = t.getTopLeft(question).dy;
    await t.drag(byKey('drawer-resize-handle'), const Offset(-100, 0));
    await t.pump();
    expect(t.getTopLeft(question).dy, closeTo(y, 2));
    api.pending!.complete({'id': 'job', 'state': 'done', 'answer': 'Finished'});
    await t.pumpAndSettle();
    await fixture.close(t);
  });
}
