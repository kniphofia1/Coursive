import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/background_work.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/settings/library_sync_page.dart';

void main() {
  // The form polls and its text fields blink a cursor, so the tests step frames
  // by hand instead of waiting for the tree to settle.
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  testWidgets('resuming sends only the app-level automatic request', (tester) async {
    final api = _ResumeSyncApi();
    final app = _ConnectedApp(api);
    final binding = tester.binding;
    binding.addObserver(app);
    addTearDown(() {
      binding.removeObserver(app);
      app.dispose();
    });
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: LibrarySyncPage(api: api.call, events: api.events.stream),
      ),
    );
    await settle(tester);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);
    expect(api.requests, ['POST /api/sync/flush', 'POST /api/sync/resume']);

    await tester.ensureVisible(find.text('开始同步'));
    await tester.tap(find.text('开始同步'));
    await settle(tester);
    expect(api.requests, ['POST /api/sync/flush', 'POST /api/sync/resume', 'POST /api/sync/run']);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tablet keeps background sync alive until the final event', (tester) async {
    final api = _ResumeSyncApi();
    final app = _ConnectedApp(api);
    final transitions = <bool>[];
    BackgroundWork(
      app,
      apply: (on, _) async {
        transitions.add(on);
      },
    );
    api.events.add({'type': 'sync_progress'});
    api.events.add({'type': 'sync_progress'});
    await tester.pump();
    expect(transitions, [true]);
    api.events.add({'type': 'sync_done'});
    await tester.pump();
    expect(transitions, [true, false]);
    await api.events.close();
    app.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
    testWidgets('window focus and blur synchronize on ${platform.name}', (tester) async {
      final api = _ResumeSyncApi();
      final app = _ConnectedApp(api);
      addTearDown(app.dispose);
      app.onWindowFocus();
      app.onWindowBlur();
      await tester.pump();
      expect(api.requests, ['POST /api/sync/resume', 'POST /api/sync/flush']);
    }, variant: TargetPlatformVariant.only(platform));
  }

  testWidgets('Android startup waits for the folder bridge before syncing', (tester) async {
    const channel = MethodChannel('coursive/android');
    const folder = 'content://provider/tree/current';
    final bridge = Completer<Map<String, dynamic>>();
    final bridgeCalls = <MethodCall>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) {
      bridgeCalls.add(call);
      return bridge.future;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final api = _ResumeSyncApi(folder: folder);
    final app = _ConnectedApp(api);
    app.daemon
      ..state = DaemonState.ready
      ..token = 'fixture';
    addTearDown(() async {
      app.dispose();
      await api.events.close();
    });

    final initializing = app.init();
    await tester.pump();
    expect(bridgeCalls.map((call) => call.method), ['syncFolderBridge']);
    expect(bridgeCalls.single.arguments, {'tree': folder});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(api.requests, isEmpty);

    bridge.complete({'local_folder': folder});
    await tester.pump();
    await initializing;
    await tester.pump();
    expect(api.requests, ['PUT /api/sync', 'POST /api/sync/resume']);
    expect(api.bridgeUpdate, containsPair('restore_bridge', true));
    app.onWindowFocus();
    await tester.pump();
    expect(bridgeCalls.last.arguments, {'tree': folder, 'renew': true});
    expect(api.requests.last, 'POST /api/sync/resume');
    api.events.add({'type': 'sync_done', 'data': {'rebind': true}});
    await tester.pump();
    expect(api.requests.last, 'POST /api/sync/run');
    expect(bridgeCalls, hasLength(3));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets(
      'directory picker cancellation, tablet reflow and whole-library save on ${platform.name}',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        final android = platform == TargetPlatform.android;
        final channel = MethodChannel(
          android ? 'coursive/android' : 'plugins.flutter.io/file_selector',
        );
        final messenger = tester.binding.defaultBinaryMessenger;
        final path = android ? 'content://provider/tree/selected' : '/sync/Coursive';
        Object? choice;
        var picks = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, android ? 'pickSyncFolder' : 'getDirectoryPath');
          picks++;
          return choice;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        tester.view.physicalSize = const Size(1000, 2200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Map? saved;
        Future<dynamic> call(String method, String route, [Object? body]) async {
          if (method == 'PUT') saved = body as Map;
          return {'configured': saved != null, ...?saved};
        }

        try {
          await tester.pumpWidget(
            MaterialApp(
              home: LibrarySyncPage(api: call, events: const Stream.empty()),
            ),
          );
          await settle(tester);
          await tester.tap(find.text('同步文件夹'));
          await settle(tester);
          await tester.tap(find.text('选择同步文件夹'));
          await settle(tester);
          expect(saved, isNull);
          expect(picks, 1);
          choice = android
              ? {
                  'local_folder': path,
                  'bridge_token': 'fixture',
                  'bridge_url': 'http://127.0.0.1:1',
                }
              : path;
          await tester.tap(find.text('选择同步文件夹'));
          await settle(tester);
          expect(find.text(path), findsOneWidget);
          for (final size in [const Size(800, 1200), const Size(1200, 800), const Size(440, 900)]) {
            tester.view.physicalSize = size;
            await settle(tester);
            expect(tester.takeException(), isNull);
          }
          final save = find.widgetWithText(FilledButton, '连接并同步');
          await tester.ensureVisible(save);
          await tester.tap(save);
          await settle(tester);
          expect(saved?['local_folder'], path);
          expect(saved?['video'], false);
          expect(saved!.containsKey('course_ids'), false);
          expect(saved!.containsKey('url'), false);
          if (android) expect(saved?['bridge_token'], 'fixture');
        } finally {
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }
}

class _ConnectedApp extends AppState {
  _ConnectedApp(this.api) : super(DaemonService());

  @override
  final _ResumeSyncApi api;

  @override
  Stream<Map<String, dynamic>> get events => api.events.stream;

  @override
  bool get connected => true;
}

class _ResumeSyncApi extends Api {
  _ResumeSyncApi({this.folder}) : super('http://localhost', '');

  final String? folder;
  Object? bridgeUpdate;
  final requests = <String>[];
  final events = StreamController<Map<String, dynamic>>.broadcast();

  Map<String, dynamic> get status => {
    'kind': 'folder',
    'configured': true,
    'auto': false,
    if (folder != null) 'local_folder': folder,
  };

  @override
  Future<dynamic> call(String method, String path, [Object? body]) async {
    if (method == 'POST') requests.add('$method $path');
    return status;
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async => switch (path) {
    '/api/sync' => status,
    '/api/courses' || '/api/jobs' => [],
    _ => <String, dynamic>{},
  };

  @override
  Future<dynamic> put(String path, Object body) async {
    requests.add('PUT $path');
    bridgeUpdate = body;
    return status;
  }

  @override
  Stream<Map<String, dynamic>> sse(String path, {String method = 'GET', Object? body}) =>
      events.stream;
}
