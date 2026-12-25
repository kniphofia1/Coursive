import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:coursive/core/api.dart';
import 'package:coursive/core/library_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('rollback cannot thaw a client replaced during a slow drain', () async {
    final api = Api('http://127.0.0.1:9', 'fixture');
    final save = Completer<void>();
    api.leases.register(flush: () => save.future);
    final drain = api.quiesce();
    final rollback = api.leases.resumeAfterRollback();
    api.close();
    save.complete();
    await Future.wait([drain, rollback]);
    expect(api.leases.frozen, isTrue);
    expect(api.leases.checkWrite, throwsStateError);
  });

  test(
    'rollback resumes only after late saves finish and allows retry',
    () async {
      final leases = LibraryLeaseRegistry();
      final save = Completer<void>();
      var releases = 0;
      leases.register(
        flush: () => save.future,
        release: () async {
          releases++;
        },
      );
      final first = leases.quiesce(() async {});
      final rollback = leases.resumeAfterRollback();
      expect(leases.checkWrite, throwsStateError);
      save.complete();
      await Future.wait([first, rollback]);
      leases.checkWrite();
      await leases.quiesce(() async {});
      expect(releases, 2);
      expect(leases.checkWrite, throwsStateError);
    },
  );

  test(
    'freeze excludes new edits but drains queued bookmarks and saves',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final input = Completer<void>(), resume = Completer<void>();
      final calls = <String>[];
      final session = LibrarySession.from({'libraryId': 'test', 'epoch': 1});
      expect(session.key, isNot(LibrarySession('test', 2).key));
      server.listen((r) async {
        await r.drain<void>();
        calls.add(r.uri.path);
        if (!input.isCompleted) {
          input.complete();
          await resume.future;
        }
        if (!r.uri.path.contains('upgrade')) {
          expect(r.headers.value('X-Coursive-Library'), session.key);
        }
        r.response.write(jsonEncode({}));
        await r.response.close();
      });
      final api = Api(
        'http://127.0.0.1:${server.port}',
        'token',
        session: session,
      );
      addTearDown(api.close);
      api.leases.register(
        flush: () async {
          await api.put('/flush', {});
        },
        release: () async {
          calls.add('closed');
        },
      );
      final a = api.saveStudyReadingPosition('a', 'b', {'pos': 1});
      final b = api.saveStudyReadingPosition('a', 'b', {'pos': 2});
      await input.future;
      final ack = api.quiesce().then((_) => api.acknowledgeSwitch('one'));
      await expectLater(api.post('/edit', {}), throwsStateError);
      expect(calls, hasLength(1));
      resume.complete();
      await Future.wait([a, b, ack]);
      // Disposing an old canvas after ACK must not schedule another write.
      await api.flushSync();
      expect(calls, [
        '/api/canvases/a/reading/b',
        '/api/canvases/a/reading/b',
        '/flush',
        'closed',
        '/api/upgrade/one/quiesced',
      ]);
    },
  );
  test('a failed flush vetoes release and reopens edits', () async {
    final leases = LibraryLeaseRegistry();
    var closed = false;
    leases.register(
      flush: () async {
        throw StateError('unsaved');
      },
      release: () async {
        closed = true;
      },
    );
    await expectLater(leases.quiesce(() async {}), throwsStateError);
    expect(closed, isFalse);
    expect(leases.frozen, isFalse);
  });
}
