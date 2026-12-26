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

  Future<void> start(WidgetTester tester, {bool compact = false}) async {
    api = _RecoveryApi();
    plays = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoRecovery(
            api: api,
            path: compact ? card : lecture,
            compact: compact,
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

  testWidgets(
    'source cooldown offers a local file without triggering playback',
    (tester) async {
      await start(tester, compact: true);
      api.status = {'state': 'failed', 'message': 'retry in 60s'};
      api.started.complete({'id': 'job'});
      // The pending download spinner keeps animating behind the dialog.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('retry in 60s'), findsOneWidget);
      expect(find.text(l10n.mediaFile), findsOneWidget);
      await tester.tap(find.text(l10n.commonCancel));
      await tester.pumpAndSettle();
      expect(api.requests, ['POST $card', 'GET $task']);
      expect(plays, 0);
    },
  );
}
