import 'dart:math' as math;

import 'dart:ui';

import 'ink_centerlines.dart';
import 'ink_fit.dart';
import 'study_document.dart';
import 'study_ink_alignment.dart';
import 'study_ink_cluster.dart';
import 'study_shape.dart';

/// Spatial components bound what the model can merge. Model indices refer to
/// this frozen list, never to a slot in the live stroke index.
class InkReviewRequest {
  InkReviewRequest(List<StudyStroke> source, List<StudyStroke> projected)
    : source = List.unmodifiable(source),
      projected = List.unmodifiable(projected);
  final List<StudyStroke> source, projected;
  late final bounds = InkBeautifyGroup.box(projected).inflate(8);
  late final sources = {for (final s in source) s.id: s};
  late final clusters = _clusters();

  List<int> _clusters() {
    final parents = List.generate(source.length, (i) => i);
    int root(int i) {
      while (parents[i] != i) {
        parents[i] = parents[parents[i]];
        i = parents[i];
      }
      return i;
    }

    final h = inkLineHeight(projected).clamp(6.0, 96.0);
    for (final (i, s) in source.indexed) {
      final a = projected[i].bounds;
      for (var j = 0; j < i; j++) {
        final o = source[j];
        if (o.layer != s.layer ||
            o.space != s.space ||
            o.color != s.color ||
            o.anchor != s.anchor ||
            o.page != s.page) {
          continue;
        }
        final b = projected[j].bounds;
        final dx = math.max(a.left - b.right, b.left - a.right),
            dy = math.max(a.top - b.bottom, b.top - a.bottom);
        // Horizontal-only characters such as 三 have no tall stroke from
        // which to estimate a line height. Bound the gap by their shared span.
        final span = math.min(a.right, b.right) - math.max(a.left, b.left);
        final verticalGap = math.max(h * .55, math.min(96.0, span) * .5);
        if (dx <= h * 1.6 && dy <= verticalGap) parents[root(i)] = root(j);
      }
    }
    return List.generate(source.length, root);
  }

  List<Map<String, dynamic>> metadata() {
    double x(double v) =>
        ((v - bounds.left) / bounds.width).clamp(0, 1).toDouble();
    double y(double v) =>
        ((v - bounds.top) / bounds.height).clamp(0, 1).toDouble();
    return [
      for (final (i, s) in projected.indexed)
        {
          'id': s.id,
          'color': s.color,
          'cluster': clusters[i],
          'bounds': [
            x(s.bounds.left),
            y(s.bounds.top),
            x(s.bounds.right),
            y(s.bounds.bottom),
          ],
        },
    ];
  }

  late final _indices = {for (final (i, s) in source.indexed) s.id: i};

  /// Prepare a complete replacement away from the live index. An invalid
  /// ownership claim rejects the whole proposal before any document mutation.
  Map<String, List<StudyStroke>> refine({
    List? blocks,
    InkCenterlines? library,
  }) {
    final result = <String, List<StudyStroke>>{};
    void keep(StudyStroke s) => result[s.id] = [s];
    void store(InkContact contact, StudyStroke stroke) {
      for (final s in contact.split(stroke)) {
        keep(s);
      }
    }

    bool arrow(StudyStroke s) =>
        recognizeStudyShape([for (final p in s.points) p.p])?.kind == 'arrow';
    final parts = <int, List<StudyStroke>>{};
    for (final (i, s) in projected.indexed) {
      (parts[clusters[i]] ??= []).add(s);
    }
    if (blocks == null) {
      for (final group in parts.values) {
        final contacts = InkContact.collect(group);
        final ink = [for (final c in contacts) c.stroke];
        final aligned = ink.any(arrow) ? null : alignedInkSamples(ink);
        final lookup = {for (final c in contacts) c.stroke.id: c};
        for (final s in aligned ?? ink) {
          store(
            lookup[s.id]!,
            aligned == null ? fitConnector(s) : smoothInk(s),
          );
        }
      }
      return result;
    }
    for (final s in projected) {
      keep(smoothInk(s));
    }
    final seen = <String>{};
    final contactsByGesture = <String, Set<String>>{};
    for (final s in source) {
      (contactsByGesture[s.gesture] ??= {}).add(s.id);
    }
    bool whole(List<StudyStroke> lines) {
      final all = lines.map((s) => s.id).toSet();
      return lines.every((s) => all.containsAll(contactsByGesture[s.gesture]!));
    }

    for (final row in blocks) {
      final ids = List<String>.from(row['sourceStrokeIds'] as List);
      final first = ids.isEmpty ? null : _indices[ids.first];
      if (first == null) throw const FormatException();
      for (final id in ids) {
        final index = _indices[id];
        if (index == null ||
            clusters[index] != clusters[first] ||
            !seen.add(id)) {
          throw const FormatException();
        }
      }
      final kind = row['kind'];
      if (!_confident(row['confidence']) ||
          kind == 'complex_derivation' ||
          kind == 'uncertain') {
        continue;
      }
      if (kind == 'connector_shape') {
        final owned = ids.map((id) => projected[_indices[id]!]).toList()
          ..sort((a, b) => _indices[a.id]!.compareTo(_indices[b.id]!));
        if (!whole(owned)) continue;
        for (final c in InkContact.collect(owned)) {
          store(c, fitConnector(c.stroke, row['shape'] as String));
        }
        continue;
      }
      if (kind != 'text' && kind != 'inline_math') {
        throw const FormatException();
      }
      final available = ids.toSet();
      final letters =
          <({int rune, List<StudyStroke> ink, Rect box, bool confident})>[];
      for (final glyph in row['glyphs'] as List) {
        final rune = (glyph['char'] as String).runes.single;
        final ink = <StudyStroke>[];
        for (final id in glyph['sourceStrokeIds'] as List) {
          if (!available.remove(id)) throw const FormatException();
          ink.add(projected[_indices[id]!]);
        }
        if (ink.isEmpty) throw const FormatException();
        ink.sort((a, b) => _indices[a.id]!.compareTo(_indices[b.id]!));
        letters.add((
          rune: rune,
          ink: ink,
          box: sampleBounds(ink),
          confident: _confident(glyph['confidence']),
        ));
      }
      if (available.isNotEmpty) throw const FormatException();
      if (library == null || letters.isEmpty) continue;
      final h = letters.map((g) => g.box.height).toList()..sort();
      final height = h[h.length ~/ 2];
      final bottoms = letters.map((g) => g.box.bottom).toList()..sort();
      final baseline = bottoms[bottoms.length ~/ 2];
      // Never linearize a stacked expression, reverse reading order, or
      // manufacture whitespace. Inline subscripts retain their own boxes.
      if (letters.indexed.any(
            (e) =>
                e.$1 > 0 &&
                e.$2.box.center.dx <= letters[e.$1 - 1].box.center.dx,
          ) ||
          letters.any(
            (g) =>
                (g.box.bottom - baseline).abs() > height * .7 &&
                g.box.height > height * .6,
          )) {
        continue;
      }
      for (final g in letters) {
        if (!g.confident || !whole(g.ink)) continue;
        final paths = library.glyph(g.rune);
        final han = g.rune >= 0x3400 && g.rune <= 0x9fff;
        final contacts = InkContact.collect(g.ink);
        final ink = [for (final c in contacts) c.stroke];
        if (paths == null ||
            g.rune == 0x2192 ||
            ink.any(arrow) ||
            !resembles(ink, paths, han)) {
          continue;
        }
        var target = g.box;
        if (kind == 'text' &&
            height > 0 &&
            (target.bottom - baseline).abs() <= .22 * height &&
            (target.height - height).abs() < height * .25) {
          target = Rect.fromLTRB(
            target.left,
            baseline - height,
            target.right,
            baseline,
          );
        }
        final replacement = sampleGlyph(paths, target, ink);
        for (final (i, c) in contacts.indexed) {
          store(c, replacement[i]);
        }
      }
    }
    if (seen.length != source.length) throw const FormatException();
    return result;
  }

  bool _confident(Object? score) => score is num && score >= .96 && score <= 1;

  /// Keep unrelated edits that arrived during inference. A moved paper,
  /// changed source, ongoing erase or locked layer invalidates this result.
  bool apply(StudyDocument doc, Map<String, List<StudyStroke>> next) {
    if (doc.reviewErasing || next.length != source.length || source.isEmpty) {
      return false;
    }
    final edits = <String, List<StudyStroke>>{};
    var count = doc.inkPointCount;
    final gestures = source.map((s) => s.gesture).toSet();
    if (doc.strokes.any(
      (s) => gestures.contains(s.gesture) && !_indices.containsKey(s.id),
    )) {
      return false;
    }
    for (final (i, s) in source.indexed) {
      if (!identical(doc.strokeById(s.id), s) ||
          s.marker ||
          !isLiveInk(doc, s) ||
          !doc.editable(s.layer)) {
        return false;
      }
      final world = doc.worldStroke(s);
      if (world.width != projected[i].width ||
          world.points.length != projected[i].points.length ||
          world.points.indexed.any(
            (p) => p.$2.p != projected[i].points[p.$1].p,
          )) {
        return false;
      }
      final card = doc.inkCard(s);
      final surface = s.space == InkSpace.world || card == null
          ? null
          : doc.surfaceFor(card);
      if (s.space != InkSpace.world && surface == null) return false;
      final fitted = next[s.id];
      if (fitted == null || fitted.isEmpty || fitted.first.id != s.id) {
        return false;
      }
      final restored = <StudyStroke>[];
      count -= s.points.length;
      for (final line in fitted) {
        if (line.points.isEmpty ||
            line.points.any((p) => !p.p.isFinite || !p.pressure.isFinite)) {
          return false;
        }
        final points = surface == null
            ? line.points
            : line.mappedPoints(surface.local);
        count += points.length;
        restored.add(s.withPoints(points, id: line.id, gesture: line.gesture));
      }
      edits[s.id] = restored;
    }
    if (count > math.max(StudyDocument.maxInkPoints, doc.inkPointCount)) {
      return false;
    }
    final strokes = [
      for (final s in doc.strokes) ...edits[s.id] ?? [s],
    ];
    if (strokes.length > 30000 ||
        strokes.map((s) => s.id).toSet().length != strokes.length) {
      return false;
    }
    doc.checkpoint();
    doc.review.saved = [
      for (final g in doc.review.saved)
        if (!g.sourceStrokeIds.any(edits.containsKey)) g,
    ];
    doc.strokes = strokes;
    doc.changed();
    return true;
  }
}
