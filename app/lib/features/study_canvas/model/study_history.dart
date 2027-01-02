import 'dart:async';

import 'package:flutter/foundation.dart';

import 'ink_beautify.dart';
import 'study_card.dart';
import 'study_content.dart';
import 'study_ink.dart';
import 'study_plugin_objects.dart';

sealed class UndoStep {
  UndoStep([int? at]) : time = at ?? DateTime.now().microsecondsSinceEpoch;
  final int time;
}

class ReceiptUndo extends UndoStep {
  ReceiptUndo(this.key, this.apply, int at, {this.before, this.arrived = false}) : super(at);
  final String key;

  /// The change came by itself, not from the learner's own press.
  final bool arrived;
  final Future<void> Function() apply;

  /// The canvas as it was before the change. Earlier steps stay usable only
  /// if undoing the change brings this back.
  final HistorySnapshot? before;

  /// Strokes finished just before the change and undone ahead of it.
  final undoneInk = <String>{};
}

sealed class DocumentUndo extends UndoStep {
  DocumentUndo inverse(StudyHistoryTarget d);
  void restore(StudyHistoryTarget d);
}

/// A link edit preserves both endpoint adjacency and the original paint slot.
class ConnectionUndo extends DocumentUndo {
  ConnectionUndo.capture(StudyHistoryTarget d, this.id)
    : slot = d.connectionSlot(id),
      old = d.connectionById(id)?.copy();
  final String id;
  final int slot;
  final StudyConnection? old;
  @override
  ConnectionUndo inverse(StudyHistoryTarget d) => ConnectionUndo.capture(d, id);
  @override
  void restore(StudyHistoryTarget d) {
    final current = d.connectionSlot(id);
    if (old == null) {
      if (current >= 0) d.connections.removeAt(current);
    } else if (current < 0) {
      d.connections.insert(slot.clamp(0, d.connections.length), old!.copy());
    } else {
      d.connections[current] = old!.copy();
    }
    d.changed();
  }
}

/// Ink, fitted shapes and duplicated groups only replace the corresponding tails.
class AppendUndo extends DocumentUndo {
  AppendUndo(this.start, this.tail, {this.cardStart, this.cards = const [], this.gesture});

  /// The pen contact this step added, if it was one.
  final String? gesture;
  final int? cardStart;
  final List<StudyCard> cards;
  final int start;
  final List<StudyStroke> tail;
  @override
  AppendUndo inverse(StudyHistoryTarget d) => AppendUndo(
    start,
    d.strokes.sublist(start),
    cardStart: cardStart,
    cards: cardStart == null ? const [] : d.cards.skip(cardStart!).map((c) => c.copy()).toList(),
  );
  @override
  void restore(StudyHistoryTarget d) {
    if (cardStart != null) {
      d.cards.replaceRange(cardStart!, d.cards.length, cards.map((c) => c.copy()));
    }
    d.strokes.replaceRange(start, d.strokes.length, tail);
    d.changed();
  }
}

class HistorySnapshot extends DocumentUndo {
  @override
  HistorySnapshot inverse(StudyHistoryTarget d) => HistorySnapshot(d);
  @override
  void restore(StudyHistoryTarget d) {
    d.layers = layers.map((a) => a.copy()).toList();
    d.cards = cards.map((a) => a.copy()).toList();
    d.strokes = strokes;
    d.review.saved = groups;
    d.connections = [for (final link in connections) link.copy()];
    if (!listEquals(pluginObjects, d.pluginObjects)) d.pluginRevision++;
    d.pluginObjects = List.of(pluginObjects);
    if (!d.layers.any((a) => a.id == d.activeLayer)) {
      d.activeLayer = d.layers.first.id;
    }
    d.changed();
  }

  final List<InkBeautifyGroup> groups;
  HistorySnapshot(StudyHistoryTarget d)
    : groups = d.review.saved,
      layers = d.layers.map((a) => a.copy()).toList(),
      cards = d.cards.map((a) => a.copy()).toList(),
      connections = [for (final link in d.connections) link.copy()],
      strokes = d.committedInk.toList(),
      pluginObjects = List.of(d.pluginObjects);
  final List<StudyLayer> layers;
  final List<StudyCard> cards;
  final List<StudyStroke> strokes;
  final List<StudyConnection> connections;
  final List<StudyPluginObject> pluginObjects;
}

/// The former state of named cards, strokes and connections. It names them by
/// ID, so ink and cards added since stay where they are.
class PatchUndo extends DocumentUndo {
  PatchUndo.capture(
    StudyHistoryTarget d, {
    Iterable<String> cards = const [],
    Iterable<String> ink = const [],
    Iterable<String> links = const [],
  }) : _groups = d.review.saved,
       _cards = {for (final id in cards) id: (d.cards.indexWhere((c) => c.id == id), d.cardById(id)?.copy())},
       _ink = {for (final id in ink) id: (d.strokeSlot(id), d.strokeById(id))},
       _links = {for (final id in links) id: (d.connectionSlot(id), d.connectionById(id)?.copy())};

  final List<InkBeautifyGroup> _groups;
  final Map<String, (int, StudyCard?)> _cards;
  final Map<String, (int, StudyStroke?)> _ink;
  final Map<String, (int, StudyConnection?)> _links;
  bool get isEmpty => _cards.isEmpty && _ink.isEmpty && _links.isEmpty;
  bool get changesInk => _ink.isNotEmpty;

  @override
  PatchUndo inverse(StudyHistoryTarget d) =>
      PatchUndo.capture(d, cards: _cards.keys, ink: _ink.keys, links: _links.keys);

  static void _put<T>(List<T> rows, Map<String, (int, T?)> old, String Function(T) id) {
    if (old.isEmpty) return;
    rows.removeWhere((row) => old.containsKey(id(row)));
    final back = [
      for (final (slot, row) in old.values)
        if (row != null) (slot, row),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    for (final (slot, row) in back) {
      rows.insert(slot.clamp(0, rows.length), row);
    }
  }

  @override
  void restore(StudyHistoryTarget d) {
    _put(d.cards, {for (final e in _cards.entries) e.key: (e.value.$1, e.value.$2?.copy())}, (c) => c.id);
    _put(d.strokes, _ink, (s) => s.id);
    _put(d.connections, {for (final e in _links.entries) e.key: (e.value.$1, e.value.$2?.copy())}, (e) => e.id);
    d.review.saved = _groups;
    d.changed();
  }
}

/// The preview needs the same geometry and aside rules as the real card.
/// Never retain reader payloads, PDF glyph maps or answers in a transform.
StudyCard captureTransform(StudyCard card) =>
    StudyCard(
        id: card.id,
        type: card.type,
        layer: card.layer,
        rect: card.rect,
        generation: card.generation,
        rotation: card.rotation,
        quarterTurns: card.quarterTurns,
        contentScale: card.contentScale,
        expandedH: card.expandedH,
        collapsed: card.collapsed,
        positionLocked: card.positionLocked,
      )
      ..unfoldedLayoutWidth = card.unfoldedLayoutWidth
      ..settledPlacement = card.settledPlacement;

/// Selection geometry and immutable ink are the entire write set of a drag.
/// Keep unrelated card state and external receipt history out of this step.
class TransformUndo extends DocumentUndo {
  TransformUndo(this.cards, this.ink);
  final List<StudyCard> cards;
  final List<StudyStroke> ink;

  bool sameTargets(List<StudyCard> nextCards, List<StudyStroke> nextInk) {
    if (cards.length != nextCards.length || ink.length != nextInk.length) return false;
    for (int i = 0; i < cards.length; i++) {
      if (cards[i].id != nextCards[i].id) return false;
    }
    for (int i = 0; i < ink.length; i++) {
      if (ink[i].id != nextInk[i].id) return false;
    }
    return true;
  }

  @override
  TransformUndo inverse(StudyHistoryTarget d) => TransformUndo(
    [
      for (final source in cards)
        if (d.cardById(source.id) case final card?) captureTransform(card),
    ],
    [for (final source in ink) ?d.strokeById(source.id)],
  );

  @override
  void restore(StudyHistoryTarget d) {
    for (final old in cards) {
      final c = d.cardById(old.id);
      if (c == null) continue;
      c.rect = old.rect;
      c.quarterTurns = old.quarterTurns;
      c.rotation = old.rotation;
      c.contentScale = old.contentScale;
      c.expandedH = old.expandedH;
      c.settledPlacement = old.settledPlacement;
    }
    for (final old in ink) {
      final slot = d.strokeSlot(old.id);
      if (slot >= 0) d.strokes[slot] = old;
    }
    d.changed();
  }
}

/// One ordered journal per contact. Each cut affects only the slots it hits.
/// Replay in reverse slot/time order, including cuts through earlier fragments.
class EraseUndo extends DocumentUndo {
  EraseUndo(this.changes, [this._reverse = true, this.groups = const []]);
  final List<InkBeautifyGroup> groups;
  final List<(int, List<StudyStroke>, List<StudyStroke>)> changes;
  final bool _reverse;

  void apply(List<StudyStroke> ink) {
    final order = _reverse ? changes.reversed : changes;
    for (final (slot, before, after) in order) {
      final remove = _reverse ? after : before;
      ink.replaceRange(slot, slot + remove.length, _reverse ? before : after);
    }
  }

  @override
  EraseUndo inverse(StudyHistoryTarget d) => EraseUndo(changes, !_reverse, d.review.saved);

  @override
  void restore(StudyHistoryTarget d) {
    apply(d.strokes);
    d.review.saved = groups;
    d.changed();
  }
}

abstract interface class StudyHistoryTarget {
  InkReview get review;
  String get activeLayer;
  set activeLayer(String value);
  List<StudyLayer> get layers;
  set layers(List<StudyLayer> value);
  List<StudyCard> get cards;
  set cards(List<StudyCard> value);
  StudyCard? cardById(String id);
  List<StudyStroke> get strokes;
  set strokes(List<StudyStroke> value);
  List<StudyStroke> get committedInk;
  StudyStroke? strokeById(String id);
  int strokeSlot(String id);
  List<StudyConnection> get connections;
  set connections(List<StudyConnection> value);
  int connectionSlot(String id);
  StudyConnection? connectionById(String id);
  List<StudyPluginObject> get pluginObjects;
  set pluginObjects(List<StudyPluginObject> value);
  int get pluginRevision;
  set pluginRevision(int value);
  void changed();
}

bool sameJson(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final MapEntry(:key, :value) in a.entries) {
      if (!b.containsKey(key) || !sameJson(value, b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!sameJson(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

bool sameCard(StudyCard a, StudyCard b) => identical(a, b) || sameJson(cardRow(a), cardRow(b));
bool sameLink(StudyConnection a, StudyConnection b) => identical(a, b) || sameJson(a.json(), b.json());
bool samePlugin(StudyPluginObject a, StudyPluginObject b) => identical(a, b) || sameJson(a.json(), b.json());

/// Strokes hold most of a document, so compare samples without encoding them.
bool sameStroke(StudyStroke a, StudyStroke b) {
  if (identical(a, b)) return true;
  if (a.id != b.id ||
      a.layer != b.layer ||
      a.tool != b.tool ||
      a.anchor != b.anchor ||
      a.gesture != b.gesture ||
      a.page != b.page ||
      a.space != b.space ||
      a.color != b.color ||
      a.width != b.width ||
      a.points.length != b.points.length ||
      !sameJson(a.brush?.json(), b.brush?.json())) {
    return false;
  }
  if (identical(a.points, b.points)) return true;
  for (var i = 0; i < a.points.length; i++) {
    if (a.points[i].p != b.points[i].p || a.points[i].pressure != b.points[i].pressure) return false;
  }
  return true;
}

/// Both sides changed the same thing, so a person has to choose.
class MergeOverlap implements Exception {
  const MergeOverlap();
}

/// One ordered collection of a document, merged by ID. A row equal on both
/// sides keeps its local instance and everything on screen that hangs off it.
class MergedRows<T> {
  MergedRows._(this.rows, this.changed);
  final List<T> rows;

  /// IDs whose row was added, replaced or removed in the local document.
  final Set<String> changed;

  /// [base] is the state both sides started from. Without local edits it is
  /// null and the incoming rows win.
  factory MergedRows(
    List<T> local,
    List<T>? base,
    List<T> incoming, {
    required String Function(T) id,
    required bool Function(T, T) same,
    T Function(T local, T base, T incoming)? combine,
  }) {
    final mine = {for (final row in local) id(row): row};
    final theirs = {for (final row in incoming) id(row): row};
    final before = base == null ? mine : {for (final row in base) id(row): row};
    final merged = <String, T>{};
    final changed = <String>{};

    T? resolve(String key) {
      final l = mine[key], r = theirs[key], b = before[key];
      if (l != null && r != null && same(l, r)) return l;
      if (base == null) return r;
      final unchangedHere = l == null ? b == null : b != null && same(l, b);
      if (unchangedHere) return r;
      final unchangedThere = r == null ? b == null : b != null && same(r, b);
      if (unchangedThere) return l;
      if (l == null || r == null || b == null || combine == null) throw const MergeOverlap();
      return combine(l, b, r);
    }

    for (final key in {...mine.keys, ...theirs.keys}) {
      final row = resolve(key);
      if (row != null) merged[key] = row;
      if (!identical(row, mine[key])) changed.add(key);
    }
    // Paint order follows whichever side rearranged it. New rows of the other
    // side go on top.
    final shared = {
      for (final key in before.keys)
        if (mine.containsKey(key) && theirs.containsKey(key)) key,
    };
    final reordered =
        base != null &&
        !listEquals(mine.keys.where(shared.contains).toList(), before.keys.where(shared.contains).toList());
    final first = reordered ? mine.keys : theirs.keys, second = reordered ? theirs.keys : mine.keys;
    final order = {...first.where(merged.containsKey), ...second.where(merged.containsKey)};
    return MergedRows._([for (final key in order) merged[key] as T], changed);
  }
}

/// Combines edits to different fields of one card, such as a move here and a
/// new text there.
StudyCard combineCard(StudyCard local, StudyCard base, StudyCard incoming) {
  final l = cardRow(local), b = cardRow(base), r = cardRow(incoming);
  // Left and width describe one frame. Mixing them would draw a third one.
  const frame = {'x', 'y', 'w', 'h', 'expanded_h', 'collapsed'};
  bool moved(Map<String, Object?> row) => frame.any((key) => !sameJson(row[key], b[key]));
  if (moved(l) && moved(r) && frame.any((key) => !sameJson(l[key], r[key]))) throw const MergeOverlap();
  for (final key in {...l.keys, ...b.keys, ...r.keys}) {
    if (sameJson(r[key], b[key]) || sameJson(l[key], r[key])) continue;
    if (!sameJson(l[key], b[key])) throw const MergeOverlap();
    if (r.containsKey(key)) {
      l[key] = r[key];
    } else {
      l.remove(key);
    }
  }
  return StudyCard.fromJson(l);
}

/// Replaces only the rows that differ, so an index keeps its other entries.
void applyRows<T>(List<T> target, List<T> next, String Function(T) id) {
  final ids = {for (final row in next) id(row)};
  if (target.any((row) => !ids.contains(id(row)))) target.removeWhere((row) => !ids.contains(id(row)));
  var kept = 0;
  while (kept < target.length && id(target[kept]) == id(next[kept])) {
    if (!identical(target[kept], next[kept])) target[kept] = next[kept];
    kept++;
  }
  if (kept < target.length || kept < next.length) {
    target.replaceRange(kept, target.length, next.sublist(kept));
  }
}

/// Whether two states hold the same content, ignoring the strokes in [without].
bool sameContent(HistorySnapshot a, HistorySnapshot b, {Set<String> without = const {}}) {
  bool same<T>(Iterable<T> x, Iterable<T> y, bool Function(T, T) equal) {
    final i = x.iterator, j = y.iterator;
    while (i.moveNext()) {
      if (!j.moveNext() || !equal(i.current, j.current)) return false;
    }
    return !j.moveNext();
  }

  Iterable<StudyStroke> ink(HistorySnapshot s) => s.strokes.where((stroke) => !without.contains(stroke.id));
  return same(a.layers, b.layers, (x, y) => sameJson(x.json(), y.json())) &&
      same(a.cards, b.cards, sameCard) &&
      same(a.connections, b.connections, sameLink) &&
      same(a.pluginObjects, b.pluginObjects, samePlugin) &&
      same(ink(a), ink(b), sameStroke);
}

/// The incoming document worked into the open one, before anything changes.
class DocumentMerge {
  /// Throws [MergeOverlap] when both sides changed the same thing. Pass
  /// [base], the last state both sides had, only if the open document has
  /// edits that are not saved yet.
  factory DocumentMerge(
    StudyHistoryTarget open,
    StudyHistoryTarget incoming,
    HistorySnapshot? base, {
    Set<String> retained = const {},
  }) {
    final layers = MergedRows(
      open.layers,
      base?.layers,
      incoming.layers,
      id: (l) => l.id,
      same: (a, b) => sameJson(a.json(), b.json()),
    );
    // A retained writing surface is a local addition against the new
    // revision. The next save writes it alongside its anchored strokes.
    final cards = MergedRows(
      open.cards,
      retained.isEmpty ? base?.cards : base?.cards.where((c) => !retained.contains(c.id)).toList(),
      incoming.cards,
      id: (c) => c.id,
      same: sameCard,
      combine: combineCard,
    );
    final ink = MergedRows(open.committedInk, base?.strokes, incoming.strokes, id: (s) => s.id, same: sameStroke);
    final plugins = MergedRows(
      open.pluginObjects,
      base?.pluginObjects,
      incoming.pluginObjects,
      id: (o) => o.id,
      same: samePlugin,
    );
    final links = MergedRows(
      open.connections,
      base?.connections,
      incoming.connections,
      id: (e) => e.id,
      same: sameLink,
    );
    final layerIds = {for (final layer in layers.rows) layer.id};
    final cardIds = {for (final card in cards.rows) card.id};
    final ends = {...cardIds, for (final s in ink.rows) s.id, for (final o in plugins.rows) o.id};
    // One side removed what the other side built on.
    if (cards.rows.any((c) => !layerIds.contains(c.layer)) ||
        ink.rows.any(
          (s) => !layerIds.contains(s.layer) || s.anchor.isNotEmpty && _lost(s.anchor, cardIds, open, incoming),
        ) ||
        links.rows.any((e) => _lost(e.from, ends, open, incoming) || _lost(e.to, ends, open, incoming))) {
      throw const MergeOverlap();
    }
    return DocumentMerge._(open, incoming, layers, cards, ink, plugins, links);
  }
  DocumentMerge._(this._open, this._incoming, this._layers, this._cards, this._ink, this._plugins, this._links);

  static bool _lost(String id, Set<String> kept, StudyHistoryTarget a, StudyHistoryTarget b) =>
      !kept.contains(id) &&
      (a.cardById(id) != null || b.cardById(id) != null || a.strokeById(id) != null || b.strokeById(id) != null);

  final StudyHistoryTarget _open, _incoming;
  final MergedRows<StudyLayer> _layers;
  final MergedRows<StudyCard> _cards;
  final MergedRows<StudyStroke> _ink;
  final MergedRows<StudyPluginObject> _plugins;
  final MergedRows<StudyConnection> _links;

  Set<String> get cards => _cards.changed;
  Set<String> get ink => _ink.changed;
  int get objects => _cards.rows.length + _plugins.rows.length;

  /// Undoes the merge itself, by ID.
  PatchUndo inverse() => PatchUndo.capture(_open, cards: _cards.changed, ink: _ink.changed, links: _links.changed);

  void apply() {
    if (_layers.changed.isNotEmpty) {
      _open.layers = [for (final layer in _layers.rows) layer.copy()];
      if (!_open.layers.any((l) => l.id == _open.activeLayer)) _open.activeLayer = _open.layers.first.id;
    }
    for (final card in _cards.rows) {
      final previous = _open.cardById(card.id);
      // A linked note is saved without its text. Keep showing it until the
      // note is read again.
      if (previous != null && !identical(previous, card) && card.linkedNote && card.documentId == previous.documentId) {
        card.text = previous.text;
      }
    }
    applyRows(_open.cards, _cards.rows, (c) => c.id);
    if (_plugins.changed.isNotEmpty) {
      applyRows(_open.pluginObjects, _plugins.rows, (o) => o.id);
      _open.pluginRevision++;
    }
    applyRows(_open.strokes, _ink.rows, (s) => s.id);
    applyRows(_open.connections, _links.rows, (e) => e.id);
    if (_incoming.review.saved.isNotEmpty || _open.review.saved.isNotEmpty) {
      final groups = {for (final g in _incoming.review.saved) g.id: g};
      _open.review.saved = [...groups.values, ..._open.review.saved.where((g) => !groups.containsKey(g.id))];
    }
  }
}
