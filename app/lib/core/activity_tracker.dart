import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'app_state.dart';
import 'api.dart';

/// Measures study time in the app and reports it to daemon for the activity
/// heatmap (docs/specs/0001-learning-activity-heatmap.md).
///
/// Surfaces start a [ActivityClock] while they are in use. Every [tick] the
/// tracker credits the time since the last check to running clocks whose
/// conditions hold, and every [flushEvery] it sends the totals.
class ActivityTracker with WidgetsBindingObserver {
  ActivityTracker(
    this.app, {
    this.now = DateTime.now,
    Future<dynamic> Function(Map<String, Object> report)? post,
  }) : _api = app.connected ? app.api : null,
       _send = post,
       generation = app.session.key {
    final api = _api;
    if (api != null) {
      _unregister = api.leases.register(
        flush: _drain,
        release: () async {
          dispose();
        },
      );
    }
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(tick, (_) => _check());
  }

  /// The current UI scope. Asynchronous work captures a tracker before
  /// yielding, and a player can only obtain the tracker for its own client.
  static ActivityTracker? instance;
  static ActivityTracker? forApi(Api client) =>
      identical(instance?._api, client) ? instance : null;

  static VoidCallback bind(AppState app) {
    void update() {
      final client = app.connected ? app.api : null;
      final old = instance;
      if (old != null &&
          identical(old._api, client) &&
          old.generation == app.session.key) {
        return;
      }
      old?.dispose();
      if (client != null && !client.leases.frozen) {
        instance = ActivityTracker(app);
      }
    }

    app.addListener(update);
    update();
    return () {
      app.removeListener(update);
      if (identical(instance?.app, app)) instance?.dispose();
    };
  }

  static const tick = Duration(seconds: 10);
  static const flushEvery = Duration(seconds: 60);

  /// Reading and practice count only this long after the last interaction.
  static const idleAfter = Duration(minutes: 2);

  final AppState app;
  final DateTime Function() now;
  final String generation;
  final Api? _api;
  final Future<dynamic> Function(Map<String, Object>)? _send;
  VoidCallback? _unregister;
  bool _disposed = false;
  bool get _current =>
      !_disposed &&
      generation == app.session.key &&
      (_api == null
          ? !app.connected
          : app.connected && identical(_api, app.api));
  bool get _accepting => _current && _api?.leases.frozen != true;
  late final Timer _ticker;
  final _clocks = <ActivityClock>{};
  final _pending =
      <(String, String, String), _Bucket>{}; // (kind, lecture, local day)
  AppLifecycleState _life = AppLifecycleState.resumed;
  DateTime? _lastFlush;
  Future<void>? _flushing;

  bool get _visible =>
      _life == AppLifecycleState.resumed || _life == AppLifecycleState.inactive;
  bool get _focused => _life == AppLifecycleState.resumed;

  /// A clock for one surface. [interactive] clocks (reading, practice) need
  /// window focus and recent interaction; others (watching) need visibility.
  ActivityClock clock(
    String kind, {
    String lectureId = '',
    bool interactive = false,
  }) => ActivityClock._(this, kind, lectureId, interactive);

  /// Count a discrete event, such as a question to the assistant.
  void count(String kind, {String lectureId = ''}) {
    if (_accepting) _bucket(kind, lectureId, now()).count++;
  }

  _Bucket _bucket(String kind, String lectureId, DateTime t) {
    final day = '${t.year}-${t.month}-${t.day}';
    return (_pending[(kind, lectureId, day)] ??= _Bucket(t))..at = t;
  }

  void _check() {
    if (!_accepting) return;
    final t = now();
    for (final c in _clocks) {
      c._credit(t);
    }
    if (_lastFlush == null || t.difference(_lastFlush!) >= flushEvery) {
      unawaited(flush());
    }
  }

  /// Runs one tick now.
  @visibleForTesting
  void tickNow() => _check();

  /// Unsent seconds per "kind/lecture".
  @visibleForTesting
  Map<String, double> get pendingSeconds => {
    for (final MapEntry(:key, :value) in _pending.entries)
      if (value.seconds > 0) '${key.$1}/${key.$2}': value.seconds,
  };

  void _add(ActivityClock c, DateTime t, double seconds) {
    if (seconds > 0) _bucket(c.kind, c.lectureId, t).seconds += seconds;
  }

  /// Sends accumulated time and counts. Failed reports stay queued for a day,
  /// the window daemon accepts back-dated reports in. A report keeps its id
  /// until daemon confirms it, so a retry after a lost response counts once.
  Future<void> flush() async {
    if (!_accepting || (_api == null && _send == null)) return;
    try {
      await _start();
    } on Exception {
      // Retain the same report and id until the next tick. The switch
      // barrier retries explicitly and propagates persistent failure.
    }
  }

  Future<void> _start() => _flushing ??= _sendPending().whenComplete(() {
    _flushing = null;
  });

  Future<void> _drain() async {
    if (!_current) return;
    final t = now();
    for (final c in _clocks) {
      c._credit(t);
    }
    final pending = _flushing;
    if (pending != null) {
      try {
        await pending;
      } on Exception {
        // A failed in-flight report remains at the head of its bucket.
      }
    }
    if (_current) await _start();
  }

  Future<void> _sendPending() async {
    final t = _lastFlush = now();
    for (final MapEntry(:key, value: b) in _pending.entries.toList()) {
      if (t.difference(b.at) > const Duration(hours: 23)) {
        _pending.remove(key);
        continue;
      }
      final at = b.at.millisecondsSinceEpoch ~/ 1000;
      final lecture = {if (key.$2.isNotEmpty) 'lecture_id': key.$2};
      while (true) {
        var r = b.unsent;
        if (r == null) {
          if (b.seconds >= 1) {
            r = {
              'kind': key.$1,
              'seconds': math.min(b.seconds.floor(), 300),
              'at': at,
              ...lecture,
            };
          } else if (b.count > 0) {
            r = {
              'kind': key.$1,
              'count': math.min(b.count, 50),
              'at': at,
              ...lecture,
            };
          } else {
            break;
          }
          b.unsent = r = {...r, 'id': _reportId()};
        }
        if (!_current) return;
        final send = _send;
        if (send != null) {
          await send(r);
        } else {
          await _api!.post('/api/activity', r);
        }
        if (!_current) return;
        b.unsent = null;
        b.seconds -= (r['seconds'] as int?) ?? 0;
        b.count -= (r['count'] as int?) ?? 0;
      }
      // Keep the sub-second remainder only while its clock may add to it.
      if (b.seconds < 1 &&
          b.count == 0 &&
          !_clocks.any((c) => c.kind == key.$1 && c.lectureId == key.$2)) {
        _pending.remove(key);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_accepting) return;
    final t = now();
    for (final c in _clocks) {
      c._credit(t); // close the interval under the old state
    }
    _life = state;
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(flush());
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _unregister?.call();
    if (identical(instance, this)) instance = null;
    for (final clock in _clocks) {
      clock._since = null;
    }
    _clocks.clear();
    _pending.clear();
    _ticker.cancel();
    WidgetsBinding.instance.removeObserver(this);
  }
}

class _Bucket {
  _Bucket(this.at);
  DateTime at;
  double seconds = 0;
  int count = 0;

  /// The report being sent, already counted in [seconds] or [count].
  Map<String, Object>? unsent;
}

final _rand = math.Random.secure();
String _reportId() => [
  for (var i = 0; i < 12; i++)
    _rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
].join();

/// Time on one surface (the player, a reader, a quiz).
class ActivityClock {
  ActivityClock._(this._t, this.kind, this.lectureId, this.interactive);
  final ActivityTracker _t;
  final String kind;
  final String lectureId;
  final bool interactive;
  DateTime? _since;

  /// Last interaction; an interactive clock credits nothing before the first.
  DateTime? _touched;

  bool get running => _since != null;

  void start() {
    if (running || !_t._accepting) return;
    _since = _t.now();
    _touched = interactive ? null : _since;
    _t._clocks.add(this);
  }

  void stop() {
    if (!running) return;
    if (_t._accepting) _credit(_t.now());
    _since = null;
    _t._clocks.remove(this);
  }

  /// Marks user interaction (scroll, click, key, answer). The first one
  /// starts an interactive clock's time.
  void touch() {
    if (!_t._accepting) return;
    final t = _t.now();
    if (interactive && _touched == null && running) _since = t;
    _touched = t;
  }

  void _credit(DateTime t) {
    final since = _since;
    if (since == null) return;
    _since = t;
    var end = t;
    if (interactive) {
      final touched = _touched;
      if (!_t._focused || touched == null) return;
      final idle = touched.add(ActivityTracker.idleAfter);
      if (idle.isBefore(end)) end = idle;
    } else if (!_t._visible) {
      return;
    }
    // A suspended timer must not credit hours at once.
    final s = end.difference(since).inMilliseconds / 1000;
    _t._add(
      this,
      end,
      math.min(s, 2 * ActivityTracker.tick.inSeconds.toDouble()),
    );
  }
}

/// Counts reading or practice time while this subtree is shown and the user
/// interacts with it.
class ActivityRegion extends StatefulWidget {
  const ActivityRegion({
    super.key,
    required this.kind,
    this.lectureId = '',
    required this.child,
  });
  final String kind;
  final String lectureId;
  final Widget child;

  @override
  State<ActivityRegion> createState() => _ActivityRegionState();
}

class _ActivityRegionState extends State<ActivityRegion> {
  ActivityClock? _clock;

  @override
  void initState() {
    super.initState();
    _clock = ActivityTracker.instance?.clock(
      widget.kind,
      lectureId: widget.lectureId,
      interactive: true,
    )?..start();
  }

  @override
  void didUpdateWidget(ActivityRegion old) {
    super.didUpdateWidget(old);
    if (old.kind == widget.kind && old.lectureId == widget.lectureId) return;
    _clock?.stop();
    _clock = ActivityTracker.instance?.clock(
      widget.kind,
      lectureId: widget.lectureId,
      interactive: true,
    )?..start();
  }

  @override
  void dispose() {
    _clock?.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _clock?.touch(),
    onPointerSignal: (_) => _clock?.touch(),
    child: NotificationListener<ScrollNotification>(
      onNotification: (_) {
        _clock?.touch();
        return false;
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, _) {
          _clock?.touch();
          return KeyEventResult.ignored;
        },
        child: widget.child,
      ),
    ),
  );
}
