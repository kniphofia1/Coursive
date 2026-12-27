import 'dart:async';

import 'package:flutter/widgets.dart';

import 'desktop_window.dart';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'library_session.dart';
import 'home_snapshot.dart';
import 'deep_link_gate.dart';
import 'shell_navigation.dart';
import 'android_bridge.dart';
import 'daemon_service.dart';
import 'models.dart';
import '../l10n/l10n.dart';

/// Global app state fed by daemon's SSE event stream.
class AppState extends ChangeNotifier
    with WidgetsBindingObserver, WindowListener {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      onWindowFocus();
    } else if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      onWindowBlur();
    }
  }

  @override
  void onWindowFocus() => unawaited(_syncLifecycle('resume'));
  @override
  void onWindowBlur() => unawaited(_syncLifecycle('flush'));

  Future<void> _syncLifecycle(String action) async {
    if (!connected || _restoringFolderBridge) return;
    try {
      if (action == 'resume' && defaultTargetPlatform == TargetPlatform.android) {
        if (await _renewBridge()) return;
      }
      await api.call('POST', '/api/sync/$action');
    } catch (_) {
      // The periodic sync can retry after a transient connection failure.
    }
  }

  AppState(this.daemon, {this.home}) {
    courses = home?.courses ?? [];
  }
  final HomeSnapshot? home;
  int shellGeneration = 0;
  bool get previewing => !connected && home != null;

  int _dashboardRequest = 0;
  Future<List> dashboardCanvases() async {
    if (previewing) return home!.canvases;
    final request = ++_dashboardRequest;
    final client = api;
    final rows = (await client.listCanvases() as List?) ?? [];
    if (!_disposed && request == _dashboardRequest && client == api) {
      unawaited(home?.save(rows: rows));
    }
    return rows;
  }
  final DaemonService daemon;

  Api? _api;
  Api get api => _api!;
  bool get connected => _api != null;

  /// Installed source plugins with their sources' state (`GET /api/sources`).
  List<SourcePlugin> plugins = [];
  Map<String, dynamic> agent = const {'state': 'starting'};
  Map<String, dynamic> health = const {};

  List<Course> courses = [];
  bool coursesLoaded = false;
  bool coursesLoading = false;
  Object? coursesError;

  bool syncing = false;
  int parsing = 0;
  final Map<String, Job> jobs = {};

  /// Unread items in daemon's notification feed (new replays, assignments …).
  int unreadNotifications = 0;
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  /// Raw daemon events (lecture_changed, notes_changed, ...).
  Stream<Map<String, dynamic>> get events => _events.stream;

  StreamSubscription? _sse;
  bool _disposed = false;
  bool _restoringFolderBridge = false;

  Future<void> init() async {
    WidgetsBinding.instance.addObserver(this);
    DesktopWindow.addListener(this);
    daemon.addListener(_onDaemon);
    await _onDaemon();
  }

  LibrarySession session = const LibrarySession('', 0);
  Map<String, dynamic> upgrade = const {};
  String? _acknowledging;
  Timer? _reconnectTimer;
  Timer? _controlPoll;
  Future<void> _pollStatus() async {
    final client = _api;
    if (client == null || _disposed) return;
    try {
      final status = await client.upgradeStatus();
      if (!_disposed && _api == client) {
        _receiveStatus(status.cast<String, dynamic>());
      }
    } catch (_) {
      _reconnect();
    }
  }

  int _connecting = 0;
  bool _recoveredImports = false;
  Future<void> _recoverImports() async {
    _recoveredImports = true;
    try {
      _recoveredImports = await AndroidBridge.recoverLegacyImports();
    } catch (_) {
      _recoveredImports = false;
    }
  }

  bool importing = false;
  void setImporting(bool value) {
    importing = value;
    if (!_disposed) notifyListeners();
  }

  /// Take ownership of the picker's lease before starting the daemon job.
  /// A transport error can lose an accepted response. Only an explicit
  /// rejection, or a fresh idle status, rules out a reader of this path.
  Future<void> importStagedLibrary(String path) async {
    var waitForIdle = true;
    try {
      try {
        await api.importLibrary(path);
      } on ApiError catch (error) {
        if (error.status == 400 || error.status == 409) waitForIdle = false;
        rethrow;
      }
      while (!_disposed) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (_disposed) return;
        if (_idleImport(await api.upgradeStatus())) {
          waitForIdle = false;
          break;
        }
      }
    } finally {
      if (waitForIdle) {
        // Report the original error to the UI while retrying the status
        // independently of the route that launched the import.
        unawaited(_releaseWhenIdle(path));
      } else {
        await releaseStagedLibrary(path);
      }
    }
  }

  bool _idleImport(Map status) => status['state'] == 'active' || status['state'] == 'failed';

  Future<void> _releaseWhenIdle(String path) async {
    while (!_disposed) {
      try {
        if (_idleImport(await api.upgradeStatus())) {
          await releaseStagedLibrary(path);
          return;
        }
      } catch (_) {
        // A lost status response is not proof that the reader has stopped.
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  }

  Future<void> releaseStagedLibrary(String path) async {
    try {
      if (await AndroidBridge.releaseLegacyLibrary(path)) return;
    } catch (_) {
      // Releasing the specific lease may have failed before the native call.
      if (!_disposed) {
        await Future<void>.delayed(const Duration(seconds: 1));
        try {
          if (await AndroidBridge.releaseLegacyLibrary(path)) return;
        } catch (_) {
          // The import sweep below retries any lease the bridge still owns.
        }
      }
    }
    _recoveredImports = false;
    if (!_disposed && _idleImport(upgrade)) await _recoverImports();
  }

  bool _repairNotice = false;

  /// True once after an upgrade that fixed problems in the old library.
  bool takeRepairNotice() {
    final notice = _repairNotice;
    _repairNotice = false;
    return notice;
  }

  bool get migrating =>
      upgrade.isNotEmpty &&
      (session.epoch == 0 || upgrade['state'] == 'failed');
  bool get frozen =>
      _api?.leases.frozen == true ||
      upgrade['state'] == 'quiescing' ||
      upgrade['state'] == 'switching';

  Future<void> retryConnection() async {
    _reconnectTimer?.cancel();
    if (daemon.state == DaemonState.failed) {
      await daemon.restart();
    } else if (daemon.state == DaemonState.starting) {
      daemon.retryStartup();
    } else if (daemon.state == DaemonState.ready) {
      await _onDaemon();
    }
  }

  Future<void> _onDaemon() async {
    if (daemon.state != DaemonState.ready) {
      notifyListeners();
      return;
    }
    final ticket = ++_connecting;
    final base = daemon.baseUrl, token = daemon.token;
    // A connected embedding may provide its own client through the public getter.
    final provided = connected && !identical(api, _api) ? api : null;
    final probe =
        provided ??
        Api(base, token, providerSettingsKey: daemon.providerSettingsKey);
    Map<String, dynamic> snapshot;
    try {
      snapshot = (await probe.get('/api/health') as Map)
          .cast<String, dynamic>();
    } catch (e) {
      if (!_disposed && ticket == _connecting) {
        _reconnectTimer?.cancel();
        _reconnectTimer = Timer(const Duration(seconds: 1), _onDaemon);
      }
      return;
    } finally {
      if (provided == null) probe.close();
    }
    if (_disposed || ticket != _connecting) return;
    final next = LibrarySession.from(snapshot);
    final status =
        (snapshot['upgrade'] as Map?)?.cast<String, dynamic>() ??
        const <String, dynamic>{};
    if (_api?.baseUrl == base &&
        _api?.token == token &&
        session.key == next.key) {
      _receiveStatus(status);
      return;
    }
    final old = _api;
    _reconnectTimer?.cancel();
    await _sse?.cancel();
    if (_disposed || ticket != _connecting) return;
    _courseRequest++;
    if (old != null) {
      DeepLinkGate.pause();
      rootNavigatorKey.currentState?.popUntil((r) => r.isFirst);
      old.close();
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    }
    _acknowledging = null;
    jobs.clear();
    agent = snapshot['agent'] is Map
        ? (snapshot['agent'] as Map).cast<String, dynamic>()
        : const {'state': 'starting'};
    plugins = [];
    if (old != null || (home?.valid == true && home!.library != next.libraryId)) {
      shellGeneration++;
    }
    _dashboardRequest++;
    home?.activate(next.libraryId);
    courses = home?.courses ?? [];
    coursesLoaded = false;
    coursesLoading = false;
    coursesError = null;
    syncing = false;
    parsing = 0;
    unreadNotifications = 0;
    session = next;
    health = snapshot;
    final client =
        provided ??
        Api(
          base,
          token,
          providerSettingsKey: daemon.providerSettingsKey,
          session: next,
        );
    _api = client;
    _connectEvents();
    _receiveStatus(status);
    if (migrating) return;
    bool current() => !_disposed && _api == client;
    Future<void> run(Future<void> Function() task) async {
      try {
        await task();
      } catch (e) {
        debugPrint('init failed: ${e.runtimeType}');
      }
    }
    // The library identity is now confirmed. None of these reads needs to
    // wait for another read, an agent connection or a folder grant renewal.
    _restoringFolderBridge = defaultTargetPlatform == TargetPlatform.android;
    await Future.wait([
      loadCourses(quiet: true),
      loadSources(),
      run(() async {
        final js = jsonList(await client.get('/api/jobs'));
        if (!current()) return;
        jobs
          ..clear()
          ..addEntries(js.map((e) => Job((e as Map).cast<String, dynamic>()))
              .map((j) => MapEntry(j.id, j)));
        notifyListeners();
      }),
      run(() async {
        final notes = await client.get('/api/notifications') as Map;
        if (!current()) return;
        unreadNotifications = (notes['unread'] as num?)?.toInt() ?? 0;
        notifyListeners();
      }),
      if (_restoringFolderBridge) run(() async {
        try {
          await _restoreFolderBridge();
        } finally {
          if (current()) _restoringFolderBridge = false;
        }
      }),
    ]);
  }

  void _receiveStatus(Map<String, dynamic> status) {
    if (_disposed) return;
    if (status['state'] == 'active' &&
        LibrarySession.from(status).key != session.key) {
      unawaited(_onDaemon());
      return;
    }
    if (const {'upgrading', 'switching', 'quiescing'}.contains(upgrade['state']) &&
        status['state'] == 'active' &&
        (status['repairs'] as List?)?.isNotEmpty == true) {
      _repairNotice = true;
    }
    if (status['state'] == 'active') {
      if (defaultTargetPlatform == TargetPlatform.android &&
          !_recoveredImports &&
          !importing) {
        unawaited(_recoverImports());
      }
      if (status['stage'] == 'rolled_back' &&
          _acknowledging != null &&
          status['operationId'] == _acknowledging) {
        _acknowledging = null;
        unawaited(_resumeAfterRollback(api));
      }
    }
    upgrade = status;
    _controlPoll?.cancel();
    if (const {
      'upgrading',
      'switching',
      'quiescing',
      'cleaning',
    }.contains(status['state'])) {
      _controlPoll = Timer(const Duration(seconds: 2), _pollStatus);
    }
    if (status['state'] == 'quiescing' && status['operationId'] is String) {
      final id = status['operationId'] as String;
      if (_acknowledging != id) {
        _acknowledging = id;
        DeepLinkGate.pause();
        unawaited(_quiesce(api, id));
      }
    }
    notifyListeners();
  }

  Future<void> _resumeAfterRollback(Api client) async {
    try {
      await client.leases.resumeAfterRollback();
    } catch (_) {
      // The failed flush already reports a veto through _quiesce.
    }
    if (!_disposed && _api == client) notifyListeners();
  }

  Future<void> _quiesce(Api client, String id) async {
    var ready = true;
    try {
      await client.quiesce();
    } catch (e) {
      debugPrint('Unable to save changes before switch: ${e.runtimeType}');
      ready = false;
    }
    if (_disposed || _api != client || _acknowledging != id) return;
    try {
      await client.acknowledgeSwitch(id, ready: ready);
    } catch (_) {
      _reconnect();
    }
  }

  DateTime? _lastBridgeRetry;

  Future<bool> _renewBridge({bool retry = false}) async {
    if (_restoringFolderBridge || !connected || _disposed) return false;
    final now = DateTime.now();
    final last = _lastBridgeRetry;
    if (retry && last != null && now.difference(last).inSeconds < 15) return false;
    if (retry) _lastBridgeRetry = now;
    _restoringFolderBridge = true;
    try {
      return await _restoreFolderBridge(renew: true, retry: retry);
    } finally {
      _restoringFolderBridge = false;
    }
  }

  Future<bool> _restoreFolderBridge({bool renew = false, bool retry = false}) async {
    final client = api;
    try {
      final sync = await client.get('/api/sync') as Map;
      final folder = sync['local_folder'];
      if (sync['kind'] != 'folder' || sync['running'] == true ||
          folder is! String || !folder.startsWith('content:')) {
        return false;
      }
      final bridge = await AndroidBridge.syncFolderBridge(folder, renew: renew);
      if (_disposed || !connected || api != client || bridge?['local_folder'] != folder) return false;
      await client.put('/api/sync', {
        'kind': 'folder',
        ...?bridge,
        'restore_bridge': true,
        if (sync['video'] is bool) 'video': sync['video'],
      });
      await client.call('POST', retry ? '/api/sync/run' : '/api/sync/resume');
      return true;
    } catch (_) {
      return false;
    }
  }

  void _connectEvents() {
    _sse?.cancel();
    _sse = api
        .sse('/api/events')
        .listen(_onEvent, onError: (_) => _reconnect(), onDone: _reconnect);
  }

  void _reconnect() {
    if (_disposed || _api == null) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 1), () {
      if (!_disposed && daemon.state == DaemonState.ready) _connectEvents();
    });
  }

  void _onEvent(Map<String, dynamic> e) {
    final Object? data = e['data'];
    switch (e['type']) {
      case 'upgrade':
      case 'quiescing':
      case 'library_switched':
        if (data is Map<String, Object?>) _receiveStatus(data);
        return;
      case 'hello':
        if (data is! Map<String, Object?>) return;
        if (data['upgrade'] case final Map<String, Object?> status) {
          _receiveStatus(status);
        }
        if (data['agent'] case final Map<String, Object?> description) {
          agent = description;
        }
        notifyListeners();
      case 'sources':
        unawaited(loadSources());
      case 'agent':
        if (data is! Map<String, Object?>) return;
        agent = data;
        notifyListeners();
      case 'sync_progress':
      case 'sync_done':
        final running = e['type'] == 'sync_progress';
        if (!running && data is Map && data['rebind'] == true &&
            defaultTargetPlatform == TargetPlatform.android) {
          unawaited(_renewBridge(retry: true));
        }
        if (syncing != running) {
          syncing = running;
          notifyListeners();
        }
      case 'material_parse':
        if (data is! Map<String, Object?> || data['running'] is! bool) return;
        parsing = (parsing + (data['running'] == true ? 1 : -1)).clamp(
          0,
          1 << 30,
        );
        notifyListeners();
      case 'job':
        if (data is! Map<String, Object?> || data['id'] is! String) return;
        final j = Job(data);
        jobs[j.id] = j;
        notifyListeners();
      case 'job_removed':
        if (data is! Map<String, Object?>) return;
        jobs.remove(data['id']);
        notifyListeners();
      case 'library_changed':
      case 'courses_changed':
        unawaited(loadCourses(quiet: true));
      case 'notification':
        unreadNotifications++;
        notifyListeners();
      case 'notifications_read':
        if (data is! Map<String, Object?>) return;
        final unread = data['unread'];
        if (unread is! num || !unread.isFinite || unread < 0) return;
        unreadNotifications = unread.toInt();
        notifyListeners();
    }
    _events.add(e);
  }

  /// Reads daemon's health again, e.g. after installing ffmpeg.
  Future<void> refreshHealth() async {
    if (_disposed || !connected) return;
    final client = api;
    try {
      final Object? next = await client.get('/api/health');
      // Embeddings may supply their own connected client through the getter.
      if (_disposed || !connected || !identical(client, api)) return;
      if (next is! Map<String, Object?>) return;
      health = next;
      notifyListeners();
    } catch (_) {
      // Keep the last successful probe until the next reconnect or refresh.
    }
  }

  int _courseRequest = 0;

  Future<void> loadCourses({bool sync = false, bool quiet = false}) async {
    if (!connected) return;
    final request = ++_courseRequest;
    if (!quiet) {
      coursesLoading = true;
      coursesError = null;
      notifyListeners();
    }
    try {
      final list = jsonList(
        await api.get('/api/courses', sync ? {'sync': '1'} : null),
      );
      if (request != _courseRequest || _disposed) return;
      courses = list
          .map((e) => Course((e as Map).cast<String, dynamic>()))
          .toList();
      coursesLoaded = true;
      unawaited(home?.save(packs: courses));
      coursesError = null;
    } catch (e) {
      if (request == _courseRequest) coursesError = e;
    } finally {
      if (request == _courseRequest && !_disposed) {
        coursesLoading = false;
        notifyListeners();
      }
    }
  }

  Course? course(String id) {
    for (final c in courses) {
      if (c.id == id) return c;
    }
    return null;
  }

  Future<void> loadSources({bool notify = true}) async {
    if (!connected) return;
    try {
      final client = api;
      final r = (await client.get('/api/sources') as Map)
          .cast<String, dynamic>();
      if (_disposed || client != api) return;
      plugins = jsonList(r['plugins'])
          .map((e) => SourcePlugin((e as Map).cast<String, dynamic>()))
          .toList();
      if (notify) notifyListeners();
    } catch (e) {
      debugPrint('sources: ${e.runtimeType}');
    }
  }

  /// Every source of every installed plugin.
  List<Source> get sources => [for (final p in plugins) ...p.sources];

  /// A source by id (`<plugin>/<source>`).
  Source? source(String id) {
    for (final s in sources) {
      if (s.id == id) return s;
    }
    return null;
  }

  bool get anySignedIn => sources.any((s) => s.signedIn);

  /// The first signed-in source account's name, as a profile fallback.
  String get accountName =>
      sources
          .where((s) => s.signedIn && s.account.isNotEmpty)
          .firstOrNull
          ?.account ??
      '';

  Future<void> patchCourse(String id, Map<String, dynamic> patch) async {
    await api.patch('/api/courses/$id', patch);
    await loadCourses(quiet: true);
  }

  Future<List<Job>> enqueue(List<String> lectureIds, List<String> kinds) async {
    final r = jsonList(
      await api.post('/api/jobs', {'lecture_ids': lectureIds, 'kinds': kinds}),
    );
    final js = r.map((e) => Job((e as Map).cast<String, dynamic>())).toList();
    for (final j in js) {
      jobs[j.id] = j;
    }
    notifyListeners();
    return js;
  }

  Future<void> jobAction(String id, String action) async {
    if (action == 'remove') {
      await api.delete('/api/jobs/$id');
      jobs.remove(id);
      notifyListeners();
    } else {
      await api.post('/api/jobs/$id/$action');
    }
  }

  /// Pauses every queued or running job, resumes every paused one, or retries
  /// every failed one ([ids] limits it); returns how many changed.
  Future<int> bulkJobs(String action, {List<String>? ids}) async {
    final r = await api.post('/api/jobs/bulk', {'action': action, 'ids': ?ids});
    return r is Map ? (r['changed'] as num?)?.toInt() ?? 0 : 0;
  }

  /// Clears finished records; with [files] the downloaded files go too.
  /// Returns the number of bytes freed.
  Future<int> clearFinished({bool files = false}) async {
    final r = await api.post('/api/jobs/clear${files ? '?files=1' : ''}');
    jobs.removeWhere((_, j) => j.state == 'done' || j.state == 'canceled');
    notifyListeners();
    return r is Map ? (r['freed'] as num?)?.toInt() ?? 0 : 0;
  }

  /// Removes a job together with the files it produced.
  Future<int> removeJobFiles(String id) async {
    final r = await api.delete('/api/jobs/$id?files=1');
    jobs.remove(id);
    notifyListeners();
    return r is Map ? (r['freed'] as num?)?.toInt() ?? 0 : 0;
  }

  /// Deletes one kind of local asset (video/slides/courseware/transcript) for a lecture.
  Future<int> removeAsset(String lectureId, String kind) async {
    final r = await api.delete('/api/lectures/$lectureId/assets/$kind');
    jobs.remove('$lectureId-$kind');
    notifyListeners();
    return r is Map ? (r['freed'] as num?)?.toInt() ?? 0 : 0;
  }

  List<Job> get sortedJobs {
    final l = jobs.values.toList();
    int rank(Job j) => switch (j.state) {
      'running' => 0,
      'queued' => 1,
      'paused' => 2,
      'failed' => 3,
      _ => 4,
    };
    l.sort(
      (a, b) =>
          rank(a) != rank(b) ? rank(a) - rank(b) : b.updatedAt - a.updatedAt,
    );
    return l;
  }

  int get activeJobCount => jobs.values.where((j) => j.active).length;

  Job? jobFor(String lectureId, String kind) => jobs['$lectureId-$kind'];

  bool get agentReady => agent['state'] == 'ready';

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DesktopWindow.removeListener(this);
    _disposed = true;
    _sse?.cancel();
    _reconnectTimer?.cancel();
    _controlPoll?.cancel();
    _api?.close();
    daemon.removeListener(_onDaemon);
    _events.close();
    super.dispose();
  }
}

/// What the user is looking at, shared with the assistant.
class ScreenContext extends ChangeNotifier {
  Map<String, String> value = {'screen': l10n.navCanvas};

  /// Visible reporters, the latest last. A page under a root-navigator route
  /// (the player) stays here and takes over again once that route closes.
  final _reports = <Object, Map<String, String>>{};
  bool _disposed = false;

  void set(Map<String, String> v) {
    if (mapEquals(v, value)) return;
    value = v;
    notifyListeners();
  }

  void report(Object owner, Map<String, String> v) {
    _reports.remove(owner);
    _reports[owner] = v;
    set(v);
  }

  void retract(Object owner) {
    if (_disposed || _reports.remove(owner) == null) return;
    if (_reports.isNotEmpty) set(_reports.values.last);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The active player registers here so the assistant can seek it.
abstract class PlayerHandle {
  String get lectureId;
  int get positionMs;
  void seekTo(int ms);
}

class PlayerHub extends ValueNotifier<PlayerHandle?> {
  PlayerHub() : super(null);
  bool _disposed = false;

  void detach(PlayerHandle player) {
    // Route disposal runs while Flutter locks the widget tree.
    if (!identical(value, player)) return;
    scheduleMicrotask(() {
      if (!_disposed && identical(value, player)) value = null;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
