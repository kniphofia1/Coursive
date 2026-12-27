import 'package:flutter/foundation.dart';

import 'study_ink.dart';

/// A synchronous delta. Keep ownership of historical strokes in the document,
/// not in the most recent update dispatched to each reader.
class InkBatch extends ChangeNotifier {
  InkBatch._([this._subscription]);

  final void Function(InkBatch, bool)? _subscription;
  List<StudyStroke> _added = const [];

  /// Empty during a replacement, which requires a fresh local projection.
  List<StudyStroke> get added => _added;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _subscription?.call(this, true);
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) _subscription?.call(this, false);
  }

  void _publish(List<StudyStroke> rows) {
    final previous = _added;
    _added = rows;
    try {
      notifyListeners();
    } finally {
      _added = previous;
      // ChangeNotifier defers removals made by its own listeners.
      if (!hasListeners) _subscription?.call(this, false);
    }
  }
}

/// An append cannot change existing ink or card geometry. Source edits,
/// undo, visibility and erasure still invalidate the structural projection.
class InkChanges {
  final world = InkBatch._();
  final _papers = <String, Set<InkBatch>>{};
  VoidCallback? onCommit;

  @visibleForTesting
  int get activePapers => _papers.length;

  // A card can have a reader on the canvas and another in focus mode.
  // A dormant widget may reattach its old handle after another has mounted.
  InkBatch paper(String id) =>
      _papers[id]?.first ??
      InkBatch._((batch, active) {
        if (active) {
          (_papers[id] ??= {}).add(batch);
        } else {
          final listeners = _papers[id];
          if (listeners != null && listeners.remove(batch) && listeners.isEmpty) _papers.remove(id);
        }
      });

  void _publish(String id, List<StudyStroke> rows) {
    final papers = _papers[id];
    if (papers == null) return;
    for (final paper in papers.toList()) {
      paper._publish(rows);
    }
  }

  void invalidatePaper(String id) => _publish(id, const []);

  void append(List<StudyStroke> rows) {
    onCommit?.call();
    final stroke = rows.first;
    if (stroke.space != InkSpace.world) _publish(stroke.anchor, rows);
    // PDF pages without an embedded reader are projected into the world.
    if (stroke.space != InkSpace.markdown) world._publish(rows);
  }

  void dispose() {
    onCommit = null;
    world.dispose();
    for (final paper in _papers.values.expand((set) => set)) {
      paper.dispose();
    }
    _papers.clear();
  }
}
