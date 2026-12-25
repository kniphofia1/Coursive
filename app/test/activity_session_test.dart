import 'dart:async';
import 'dart:io';

import 'package:coursive/core/activity_tracker.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/library_session.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

class _Library extends AppState {
  _Library() : super(DaemonService());
  _Client? _client;

  @override
  bool get connected => _client != null;
  @override
  _Client get api => _client!;
  _Client open(String id, int epoch) {
    session = LibrarySession(id, epoch);
    _client = _Client(session);
    notifyListeners();
    return api;
  }
}

class _Client extends Api {
  _Client(LibrarySession generation)
    : super('http://localhost', '', session: generation);
  bool online = true;
  final reports = <Map<String, Object>>[];
  final attempts = <Object>[];
  Completer<void>? delay;

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    expect(path, '/api/activity');
    final report = body! as Map<String, Object>;
    attempts.add(report['id']!);
    await delay?.future;
    if (!online) throw const SocketException('offline');
    reports.add(report);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('activity offline A to B to A isolates identical lecture IDs and awaits drain', () async {
    final messages = <String?>[];
    final previous = debugPrint;
    debugPrint = (s, {wrapWidth}) => messages.add(s);
    addTearDown(() => debugPrint = previous);
    final app = _Library();
    addTearDown(ActivityTracker.bind(app));
    final first = app.open('A', 1)..online = false;
    final old = ActivityTracker.instance!;
    final clock = old.clock('watch', lectureId: 'same')..start();
    old.count('ask', lectureId: 'same');
    await old.flush();
    expect(first.reports, isEmpty);
    first.online = true;
    first.delay = Completer<void>();
    final flushing = old.flush();
    old.count('ask', lectureId: 'after');
    bool done = false;
    final barrier = first.quiesce().then((_) {
      done = true;
    });
    await Future<void>.delayed(Duration.zero);
    expect(done, isFalse);
    old.count('ask', lectureId: 'late');
    first.delay!.complete();
    await Future.wait([flushing, barrier]);
    expect(first.attempts[0], first.attempts[1]);
    expect(first.reports.map((r) => r['lecture_id']), ['same', 'after']);
    expect(clock.running, isFalse);
    final second = app.open('B', 2);
    old.count('ask', lectureId: 'same');
    clock.start();
    expect(clock.running, isFalse);
    expect(ActivityTracker.forApi(first), isNull);
    final b = ActivityTracker.instance!;
    b.count('ask', lectureId: 'same');
    await second.quiesce();
    final third = app.open('A', 3);
    b.count('ask', lectureId: 'same');
    old.count('ask', lectureId: 'same');
    await old.flush();
    final latest = ActivityTracker.instance!;
    expect(latest.generation, 'A:3');
    await latest.flush();
    expect(third.attempts, isEmpty);
    latest.count('ask', lectureId: 'same');
    await third.quiesce();
    for (final client in [second, third]) {
      expect(client.reports.single['count'], 1);
      expect(client.reports.single['lecture_id'], 'same');
    }
    expect(first.reports.length, 2);
    expect(
      messages.where((m) => m?.contains('activity flush failed') == true),
      isEmpty,
    );
  });

  test(
    'activity switch retries the same unsent report after failed drain',
    () async {
      final app = _Library();
      addTearDown(ActivityTracker.bind(app));
      final client = app.open('A', 1)..online = false;
      final tracker = ActivityTracker.instance!;
      tracker.count('ask', lectureId: 'same');
      await expectLater(client.quiesce(), throwsA(isA<SocketException>()));
      expect(client.leases.frozen, isFalse);
      client.online = true;
      await client.quiesce();
      expect(client.attempts.toSet(), hasLength(1));
      expect(client.reports.single['count'], 1);
    },
  );
}
