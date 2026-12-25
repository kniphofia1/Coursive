import 'dart:async';

import 'package:coursive/features/settings/library_sync_page.dart';
import 'package:coursive/features/settings/settings_common.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('damaged rows are rejected as a document, never restored as an empty canvas', () {
    final original = StudyDocument();
    addTearDown(original.dispose);
    for (final (field, bad) in <(String, Object)>[
      ('layers', []),
      ('objects', [1]),
      ('connections', 'invalid'),
      ('revision', double.infinity),
      ('strokes', [null]),
      ('applied_runs', [null]),
    ]) {
      expect(
        () => StudyDocument.fromJson({...original.json(), field: bad}),
        throwsFormatException,
        reason: field,
      );
    }
  });

  testWidgets('sync counters change without rebuilding the account header', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final events = StreamController<Map<String, dynamic>>(sync: true);
    addTearDown(events.close);
    await tester.pumpWidget(
      MaterialApp(
        home: LibrarySyncPage(
          events: events.stream,
          api: (_, _, [_]) async => {
            'configured': true,
            'url': 'https://example.invalid/',
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    void progress(int done) => events.add({
      'type': 'sync_progress',
      'data': {'total': 25, 'done': done},
    });
    progress(1);
    await tester.pumpAndSettle();
    final header = tester.widget<IntegrationHeader>(
      find.byType(IntegrationHeader),
    );
    progress(10);
    await tester.pump();
    expect(find.textContaining('10 / 25'), findsOneWidget);
    expect(
      tester.widget<IntegrationHeader>(find.byType(IntegrationHeader)),
      same(header),
    );
    events.add({'type': 'sync_done'});
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(events.hasListener, isFalse);
  });
}
