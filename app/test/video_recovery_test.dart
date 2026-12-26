import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/features/player/video_recovery.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecoveryApi extends Api {
  _RecoveryApi() : super('http://localhost', 'fixture');

  final started = Completer<Map<String, String>>();
  final requests = <String>[];
  Object? posted;
  Map<String, dynamic> status = {
    'state': 'running',
    'progress': {'done': 3, 'total': 6},
  };

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) {
    requests.add('POST $path');
    posted = body;
    return started.future;
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    requests.add('GET $path');
    return status;
  }

  @override
  Future<dynamic> delete(String path) async {
    requests.add('DELETE $path');
    return {'state': 'cancelled'};
  }
}

void main() {
  const lecture = '/api/lectures/clip/restore-video';
  const card = '/api/canvases/board/media-binding';
  const task = '/api/video-recovery/job';
  late _RecoveryApi api;
  late int plays;
  late List<String> notices;

  Future<void> start(WidgetTester tester, {bool compact = false}) async {
    api = _RecoveryApi();
    plays = 0;
    notices = [];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoRecovery(
            api: api,
            path: compact ? card : lecture,
            compact: compact,
            onNotice: notices.add,
            objectId: compact ? 'clip' : null,
            onReady: () async {
              plays++;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.download_rounded));
    await tester.pump();
  }

  testWidgets('recording shows progress and reloads once when complete', (
    tester,
  ) async {
    await start(tester);
    api.started.complete({'id': 'job'});
    await tester.pumpAndSettle();
    expect(api.posted, {'action': 'restore'});
    expect(find.textContaining('50%'), findsOneWidget);
    expect(plays, 0);
    api.status = {'state': 'done'};
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(api.requests, ['POST $lecture', 'GET $task', 'GET $task']);
    expect(plays, 1);
  });

  testWidgets(
    'cancelling a card before the job ID arrives cancels that job and never plays',
    (tester) async {
      await start(tester, compact: true);
      await tester.tap(find.byIcon(Icons.cancel_outlined));
      api.started.complete({'id': 'job'});
      await tester.pumpAndSettle();
      expect(api.posted, {'action': 'restore', 'object_id': 'clip'});
      expect(api.requests, ['POST $card', 'DELETE $task']);
      expect(plays, 0);
      expect(find.byTooltip(l10n.restoreVideo), findsOneWidget);
    },
  );

  for (final compact in [false, true]) {
    testWidgets(
      'a failed ${compact ? "card" : "recording"} keeps file selection and dismissal on the same route',
      (tester) async {
        await start(tester, compact: compact);
        final recovery = find.byType(VideoRecovery);
        final navigator = Navigator.of(tester.element(recovery));
        final barriers = find.byType(ModalBarrier).evaluate().length;
        api.status = {'state': 'failed', 'message': 'retry in 60s'};
        api.started.complete({'id': 'job'});
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(navigator.canPop(), isFalse);
        expect(find.byType(ModalBarrier), findsNWidgets(barriers));
        expect(find.byType(CircularProgressIndicator), findsNothing);
        if (compact) {
          expect(notices, ['retry in 60s']);
        } else {
          expect(find.text('retry in 60s'), findsOneWidget);
        }
        expect(
          find.descendant(of: recovery, matching: find.text(l10n.mediaFile)),
          findsOneWidget,
        );
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip(l10n.commonCancel));
          await tester.pumpAndSettle();
          expect(find.byIcon(Icons.download_rounded), findsOneWidget);
          expect(find.text(l10n.mediaFile), findsNothing);
          expect(api.requests, [
            'POST ${compact ? card : lecture}',
            'GET $task',
          ]);
          expect(plays, 0);
          api.status = {'state': 'done'};
          await tester.tap(find.byIcon(Icons.download_rounded));
          await tester.pumpAndSettle();
          expect(plays, 1);
        } finally {
          semantics.dispose();
        }
      },
      semanticsEnabled: false,
    );
  }
}
