import 'dart:math' as math;

import 'study_document.dart';
import 'study_ink_cluster.dart';

/// Spatial components bound what the model can merge. Model indices refer to
/// this frozen list, never to a slot in the live stroke index.
class InkReviewRequest {
  InkReviewRequest(this.source, this.projected);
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
        if (dx <= h * 1.6 && dy <= h * .55) parents[root(i)] = root(j);
      }
    }
    return List.generate(source.length, root);
  }

  List<Map<String, dynamic>> metadata() {
    double x(double v) => ((v - bounds.left) / bounds.width).clamp(0, 1).toDouble();
    double y(double v) => ((v - bounds.top) / bounds.height).clamp(0, 1).toDouble();
    return [
      for (final (i, s) in projected.indexed)
        {
          'id': s.id,
          'color': s.color,
          'cluster': clusters[i],
          'bounds': [x(s.bounds.left), y(s.bounds.top), x(s.bounds.right), y(s.bounds.bottom)],
        },
    ];
  }

  List<InkBeautifyGroup> parse(List rows) {
    final seen = <String>{};
    final cluster = {for (final (i, s) in source.indexed) s.id: clusters[i]};
    final groups = <InkBeautifyGroup>[];
    for (final raw in rows) {
      final g = InkBeautifyGroup.parse(raw as Map, sources);
      for (final id in g.sourceStrokeIds) {
        if (!seen.add(id) || cluster[id] != cluster[g.sourceStrokeIds.first]) throw const FormatException();
      }
      if (g.item.kind == 'keep_raw') continue;
      final latin = g.item.kind == 'text' && g.item.text.runes.every((r) => r <= 0x024f);
      groups.add(latin ? g.copy(fontFamily: 'caveat') : g);
    }
    return groups;
  }

  List<InkBeautifyGroup> local() {
    final parts = <int, List<StudyStroke>>{};
    for (final (i, s) in source.indexed) {
      (parts[clusters[i]] ??= []).add(s);
    }
    return [
      for (final ss in parts.values)
        InkBeautifyGroup(
          studyId(),
          ss.first.layer,
          ss.first.space,
          [for (final s in ss) s.id],
          InkBeautifyItem('text', InkBeautifyGroup.box(ss), ss.first.color, text: ''),
          mode: InkStyle.aligned,
        ),
    ];
  }
}
