// Playback belongs to a user action, even when opening a recording needs I/O.
class PlaybackFocus {
  static final instance = PlaybackFocus();

  int _latest = 0;
  Object? _owner;
  Future<void> Function()? _releaseOwner;
  Future<void>? _tail;

  int request() => ++_latest;
  bool current(int ticket) => ticket == _latest;
  void cancel(int? ticket) {
    if (ticket == _latest) _latest++;
  }

  Future<void> _serialize(Future<void> Function() action) {
    final next = (_tail ?? Future<void>.value()).then((_) => action());
    // Serialize pending handoffs only. A completed Future retains the zone
    // where the earlier player ran, even after that player has closed.
    late final Future<void> tail;
    tail = next.catchError((Object _) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return next;
  }

  Future<void> start(
    int ticket,
    Object owner, {
    required Future<void> Function() release,
    required Future<void> Function() play,
  }) => _serialize(() async {
    if (!current(ticket)) return;
    if (_owner != null && !identical(_owner, owner)) {
      await _releaseOwner!();
      _owner = _releaseOwner = null;
    }
    if (!current(ticket)) return;
    _owner = owner;
    _releaseOwner = release;
    await play();
  });

  Future<void> withOwner(Object owner, Future<void> Function() action) =>
      _serialize(() async {
        if (identical(_owner, owner)) await action();
      });

  Future<void> stop(Object owner, Future<void> Function() stop) =>
      _serialize(() async {
        await stop();
        if (identical(_owner, owner)) _owner = _releaseOwner = null;
      });
}
