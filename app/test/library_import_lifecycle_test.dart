import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Client extends Api {
  _Client() : super('http://127.0.0.1:9', 'fixture');
  final events = StreamController<Map<String, dynamic>>.broadcast();
  final acknowledgments = <String>[];
  final statuses = <Object>[];
  Exception? rejected;

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      switch (path) {
        '/api/health' => {'libraryId': 'test', 'epoch': 1},
        '/api/jobs' || '/api/courses' => [],
        _ => <String, dynamic>{},
      };

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) => events.stream;

  @override
  Future<void> acknowledgeSwitch(String id, {bool ready = true}) async {
    acknowledgments.add(id);
  }

  @override
  Future<Map> importLibrary(String source) async {
    if (rejected case final error?) throw error;
    return {'state': 'upgrading'};
  }

  @override
  Future<Map> upgradeStatus() async {
    final next = statuses.removeAt(0);
    if (next is Exception) throw next;
    return {'state': next};
  }
}

class _App extends AppState {
  _App(this.api)
    : super(
        DaemonService()
          ..state = DaemonState.ready
          ..token = 'fixture',
      );
  @override
  final _Client api;
  @override
  bool get connected => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('coursive/android');
  late _Client api;
  late _App app;
  final releases = <String>[];

  setUp(() {
    releases.clear();
    api = _Client();
    app = _App(api);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'releaseLegacyLibrary') {
            releases.add(call.arguments['path'] as String);
          }
          return true;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    app.dispose();
    await api.events.close();
    app.daemon.dispose();
  });

  testWidgets('a rejected import releases its own staging lease immediately', (
    t,
  ) async {
    api.rejected = ApiError(409, 'another job is running');
    await expectLater(
      app.importStagedLibrary('staged'),
      throwsA(isA<ApiError>()),
    );
    expect(releases, ['staged']);
  });

  for (final start in [true, false]) {
    testWidgets(
      'lost ${start ? "start" : "status"} reply waits for an idle daemon before releasing staging',
      (t) async {
        final error = TimeoutException('lost reply');
        if (start) api.rejected = error;
        api.statuses.addAll([if (!start) error, 'upgrading', error, 'failed']);
        final failure = expectLater(
          app.importStagedLibrary('staged'),
          throwsA(same(error)),
        );
        await t.pump();
        if (!start) await t.pump(const Duration(seconds: 1));
        await failure;
        await t.pump();
        expect(releases, isEmpty);
        await t.pump(const Duration(seconds: 2));
        expect(releases, isEmpty);
        await t.pump(const Duration(seconds: 2));
        expect(releases, ['staged']);
        expect(api.statuses, isEmpty);
      },
    );
  }

  testWidgets(
    'rollback events match the draining operation and suppress a late ACK',
    (t) async {
      await app.init();
      final save = Completer<void>();
      api.leases.register(flush: () => save.future);
      Future<void> emit(String state, String id) async {
        api.events.add({
          'type': 'upgrade',
          'data': {
            'libraryId': 'test',
            'epoch': 1,
            'operationId': id,
            'state': state,
            if (state == 'active') 'stage': 'rolled_back',
          },
        });
        await t.pump();
      }

      await emit('quiescing', 'slow');
      expect(app.frozen, isTrue);
      await emit('active', 'stale');
      expect(api.leases.frozen, isTrue);
      await emit('active', 'slow');
      expect(api.leases.checkWrite, throwsStateError);
      save.complete();
      await t.pump();
      expect(app.frozen, isFalse);
      expect(api.acknowledgments, isEmpty);
      await emit('quiescing', 'next');
      expect(api.acknowledgments, ['next']);
      await emit('active', 'next');
      expect(app.frozen, isFalse);
    },
  );
}
