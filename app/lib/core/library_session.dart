import 'dart:async';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';

class LibrarySession {
  const LibrarySession(this.libraryId, this.epoch);
  factory LibrarySession.from(Map data) => LibrarySession(
    data['libraryId'] as String? ?? '',
    data['epoch'] as int? ?? 0,
  );
  final String libraryId;
  final int epoch;
  String get key => '$libraryId:$epoch';
}

typedef LibraryDrain = Future<void> Function();

/// A registry is scoped to a single API instance. Existing save queues and
/// explicit flush callbacks may finish while the UI is frozen.
class LibraryLeaseRegistry {
  final _flush = <LibraryDrain>{};
  final _release = <LibraryDrain>{};
  final _pending = <Future<void>>{};
  bool frozen = false;
  bool _retired = false;

  void retire() {
    _retired = true;
    frozen = true;
  }
  Future<void>? _drain;

  void Function() register({LibraryDrain? flush, LibraryDrain? release}) {
    if (frozen) throw StateError(l10n.upgradeOpening);
    if (flush != null) _flush.add(flush);
    if (release != null) _release.add(release);
    return () {
      _flush.remove(flush);
      _release.remove(release);
    };
  }

  void checkWrite() {
    if (_retired || (frozen && Zone.current[this] != true)) {
      throw StateError(l10n.upgradeOpening);
    }
  }

  Future<T> write<T>(Future<T> Function() action) async {
    checkWrite();
    final done = Completer<void>();
    _pending.add(done.future);
    try {
      return await runZoned(action, zoneValues: {this: true});
    } finally {
      done.complete();
      _pending.remove(done.future);
    }
  }

  Future<void> quiesce(LibraryDrain drainReading) =>
      _drain ??= _finish(drainReading);

  /// Same epoch after a veto or an acknowledgement timeout. Never thaw a
  /// retired client, or allow another writer while its drain is still running.
  Future<void> resumeAfterRollback() async {
    final drain = _drain;
    if (drain == null) return;
    try {
      await drain;
    } finally {
      if (!_retired && identical(drain, _drain)) {
        _drain = null;
        frozen = false;
      }
    }
  }

  Future<void> _finish(LibraryDrain drainReading) async {
    frozen = true;
    try {
      await runZoned(() async {
        await Future.wait(_pending.toList());
        for (final flush in _flush.toList()) {
          await flush();
        }
        await drainReading();
        for (final close in _release.toList()) {
          await close();
        }
        await drainReading();
        await Future.wait(_pending.toList());
      }, zoneValues: {this: true});
    } catch (_) {
      frozen = _retired;
      _drain = null;
      rethrow;
    }
  }
}

class LibraryClient extends http.BaseClient {
  LibraryClient(this.session, this.leases);
  final LibrarySession session;
  final LibraryLeaseRegistry leases;
  final _inner = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (!request.url.path.startsWith('/api/upgrade/')) {
      if (session.epoch != 0) {
        request.headers['X-Coursive-Library'] = session.key;
      }
      if (request.method != 'GET') {
        return leases.write(() => _inner.send(request));
      }
    }
    return _inner.send(request);
  }

  @override
  void close() {
    leases.retire();
    _inner.close();
  }
}
