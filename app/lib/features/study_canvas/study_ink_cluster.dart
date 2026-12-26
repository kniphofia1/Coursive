import 'dart:math' as math;
import 'dart:ui';

import 'study_document.dart';

/// Session-only. Resolve IDs against the current document so history, erasing,
/// changing pages and hiding layers cannot resurrect a stale capture.
class InkJournal {
  static final _books = Expando<InkJournal>();
  static InkJournal of(StudyDocument d) => _books[d] ??= InkJournal();
  final _events = <(String, DateTime)>[];
  void commit(Iterable<StudyStroke> ink, {DateTime? at}) {
    final now = at ?? DateTime.now();
    for (final s in ink) {
      if (s.tool == 'pen') _events.add((s.id, now));
    }
    if (_events.length > 2048) _events.removeRange(0, _events.length - 2048);
  }

  InkCluster? recent(StudyDocument d, {DateTime? at}) {
    final now = at ?? DateTime.now();
    final trail = <StudyStroke>[];
    var previous = now;
    for (final (id, time) in _events.reversed) {
      if (previous.difference(time) > const Duration(minutes: 5)) break;
      final s = d.strokeById(id);
      if (s == null || !isLiveInk(d, s)) continue;
      if (trail.isNotEmpty &&
          (s.anchor != trail.first.anchor || s.page != trail.first.page)) {
        break;
      }
      trail.add(d.worldStroke(s));
      previous = time;
    }
    if (trail.isEmpty) return null;
    final h = inkLineHeight(trail.take(80));
    var line = trail.first.bounds, box = line;
    final ids = <String>{trail.first.id};
    for (final s in trail.skip(1)) {
      final b = s.bounds;
      final dy = line.center.dy - b.center.dy;
      final gap = math.max(b.left - line.right, line.left - b.right);
      final same = dy.abs() <= h * .82 && gap <= h * 2.35;
      // In reverse reading order the right end of a previous row must
      // return towards the same column. Never bridge a blank gutter.
      final above =
          dy > h * .65 &&
          dy <= h * 2.35 &&
          gap <= 1.2 * h &&
          b.right >= line.left - h &&
          b.left <= line.right + 2 * h;
      if (!same && !above) break;
      line = same ? line.expandToInclude(b) : b;
      box = box.expandToInclude(b);
      ids.add(s.id);
    }
    return InkCluster(
      ids,
      box.inflate(math.max(4, h * .22)),
      trail.first.bounds.center,
    );
  }
}

bool isLiveInk(StudyDocument d, StudyStroke s) {
  if (!d.strokeVisible(s)) return false;
  if (s.anchor.isEmpty) return true;
  final card = d.inkCard(s);
  return card != null && card.onCanvas && d.visible(card.layer);
}

double inkLineHeight(Iterable<StudyStroke> strokes) {
  final heights = <double>[];
  for (final s in strokes) {
    final b = s.bounds;
    if (b.height >= 4 * s.width &&
        b.width <= b.height * 3 &&
        b.height <= math.max(120, s.width * 48)) {
      heights.add(b.height);
    }
  }
  heights.sort();
  return heights.isEmpty ? 22 : heights[heights.length ~/ 2];
}

class InkCluster {
  InkCluster(this.ids, this.bounds, this.last);
  final Set<String> ids;
  final Rect bounds;
  final Offset last;
  InkCluster crop(Rect next) => InkCluster(ids, next, last);
  List<StudyStroke> live(StudyDocument d) => [
    for (final id in ids)
      if (d.strokeById(id) case final s?)
        if (isLiveInk(d, s) && d.worldStroke(s).bounds.overlaps(bounds)) d.worldStroke(s),
  ]..sort((a, b) => d.strokeSlot(a.id).compareTo(d.strokeSlot(b.id)));
}

/// Only visible material is eligible. Do not silently choose between peers.
List<StudyCard> nearbyMaterial(StudyDocument d, Rect view, Offset? ink) {
  if (view.isEmpty || !view.isFinite) return [];
  final origin = ink != null && view.contains(ink) ? ink : view.center;
  final ranked = <(double, StudyCard)>[];
  for (final card in d.cards) {
    if (!card.onCanvas ||
        card.collapsed ||
        !d.visible(card.layer) ||
        !const {
          'pdfdoc',
          'pdf',
          'image',
          'material',
          'document',
          'markdown',
        }.contains(card.type)) {
      continue;
    }
    final rect = card.visualBounds.intersect(view);
    if (rect.isEmpty) continue;
    final delta =
        origin -
        Offset(
          origin.dx.clamp(rect.left, rect.right),
          origin.dy.clamp(rect.top, rect.bottom),
        );
    final distance = delta.distance / view.longestSide;
    final ratio = rect.width * rect.height / (view.width * view.height);
    ranked.add((distance - .18 * math.sqrt(ratio), card));
  }
  ranked.sort((a, b) => a.$1.compareTo(b.$1));
  return [
    for (final item in ranked.take(4))
      if (item.$1 - ranked.first.$1 <= .07) item.$2,
  ];
}
