/// Scheduling belongs to a plugin. The host validates and preserves the
/// portable facet without depending on the subject being studied.
class StudySrs {
  StudySrs._(this._data);
  final Map<String, dynamic> _data;
  Map<String, dynamic> json() => _data;
  static StudySrs? read(Object? raw) {
    if (raw is! Map || raw['algorithm'] != 'fsrs') return null;
    final stability = raw['stability'],
        difficulty = raw['difficulty'],
        due = raw['due_ms'],
        history = raw['history'],
        state = raw['state'];
    if (stability is! num ||
        !stability.isFinite ||
        stability < 0 ||
        stability > 36500 ||
        difficulty is! num ||
        !difficulty.isFinite ||
        difficulty < 0 ||
        difficulty > 10 ||
        due is! int ||
        due < 0 ||
        due > 9007199254740991 ||
        history is! List ||
        history.length > 4096) {
      return null;
    }
    if (state == 'new') {
      if (history.isNotEmpty) return null;
    } else if (!const {'learning', 'review', 'relearning'}.contains(state) ||
        stability <= 0 ||
        difficulty < 1 ||
        history.isEmpty) {
      return null;
    }
    int last = 0;
    final entries = <Map<String, int>>[];
    for (final entry in history) {
      if (entry is! Map) return null;
      final at = entry['at_ms'], rating = entry['rating'];
      if (at is! int ||
          at < last ||
          at > due ||
          rating is! int ||
          rating < 1 ||
          rating > 4) {
        return null;
      }
      entries.add(Map.unmodifiable({'at_ms': at, 'rating': rating}));
      last = at;
    }
    return StudySrs._(
      Map.unmodifiable({
        'algorithm': 'fsrs',
        'state': state,
        'stability': stability,
        'difficulty': difficulty,
        'due_ms': due,
        'history': List.unmodifiable(entries),
      }),
    );
  }
}
