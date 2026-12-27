import 'package:flutter/foundation.dart';

import 'dart:convert';
import 'dart:ui';

import 'study_ink.dart';

enum InkStyle {
  aligned('aligned_ink'),
  handwritten('handwriting_font'),
  print('clean_print');

  const InkStyle(this.wire);
  final String wire;
}

class InkBeautifyItem {
  const InkBeautifyItem(
    this.kind,
    this.bounds,
    this.color, {
    this.text = '',
    this.shape = '',
    this.sketch = false,
    this.uncertainSpans = const [],
  });
  final String kind, text, shape;
  final bool sketch;
  final Rect bounds;
  final int color;
  final List<String> uncertainSpans;
  InkBeautifyItem copy({Rect? bounds, int? color}) => InkBeautifyItem(
    kind,
    bounds ?? this.bounds,
    color ?? this.color,
    text: text,
    shape: shape,
    sketch: sketch,
    uncertainSpans: uncertainSpans,
  );
  Map<String, dynamic> json() => {
    'kind': kind,
    'bounds': [bounds.left, bounds.top, bounds.right, bounds.bottom],
    'color': color,
    'lineHeight': bounds.height,
    if (text.isNotEmpty) 'text': text,
    if (shape.isNotEmpty) 'shape': shape,
    if (sketch) 'sketch': true,
    if (uncertainSpans.isNotEmpty) 'uncertainSpans': uncertainSpans,
  };
}

/// Compatibility only. Keep version-10 annotations on a round trip while
/// their sources survive. They never control rendering or selection.
class InkBeautifyGroup {
  const InkBeautifyGroup(
    this.id,
    this.layerId,
    this.space,
    this.sourceStrokeIds,
    this.item, {
    this.mode = InkStyle.handwritten,
    this.fontFamily = 'lxgw',
    this.original = false,
  });
  final String id, layerId, fontFamily;
  final InkSpace space;
  final List<String> sourceStrokeIds;
  final InkStyle mode;
  final bool original;
  final InkBeautifyItem item;
  InkBeautifyGroup copy({InkBeautifyItem? item, String? layer}) =>
      InkBeautifyGroup(
        id,
        layer ?? layerId,
        space,
        sourceStrokeIds,
        item ?? this.item,
        mode: mode,
        fontFamily: fontFamily,
        original: original,
      );
  static Rect box(Iterable<StudyStroke> strokes) =>
      strokes.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b));

  static InkBeautifyGroup parse(Map row, Map<String, StudyStroke> strokes) {
    final ids = List<String>.unmodifiable(row['sourceStrokeIds'] as List);
    if (ids.isEmpty || ids.length > 1500 || ids.toSet().length != ids.length) {
      throw const FormatException();
    }
    final sources = [
      for (final id in ids) strokes[id] ?? (throw const FormatException()),
    ];
    final s = sources.first;
    if (sources.any(
      (v) =>
          v.marker ||
          v.space != s.space ||
          v.anchor != s.anchor ||
          v.page != s.page ||
          v.color != s.color ||
          v.layer != s.layer,
    )) {
      throw const FormatException();
    }
    final block = (row['blocks'] as List).single as Map;
    final kind = block['kind'] as String;
    final text = block['text'] as String? ?? '';
    final shape = block['shape'] as String? ?? '';
    final uncertain = List<String>.unmodifiable(
      block['uncertainSpans'] as List? ?? [],
    );
    final font = row['fontFamily'] as String? ?? 'lxgw';
    if (!{'lxgw', 'caveat', 'excalifont'}.contains(font) ||
        !{'text', 'math', 'shape', 'keep_raw'}.contains(kind) ||
        (kind == 'shape'
            ? !{
                'arrow',
                'line',
                'circle',
                'ellipse',
                'rectangle',
              }.contains(shape)
            : shape.isNotEmpty) ||
        (kind == 'text' || kind == 'math'
            ? text.trim().isEmpty && row['mode'] != 'aligned_ink'
            : text.isNotEmpty) ||
        utf8.encode(text).length > 8192 ||
        uncertain.length > 64 ||
        uncertain.any(
          (v) => v.isEmpty || !text.contains(v) || utf8.encode(v).length > 256,
        ) ||
        (row['layerId'] != s.layer || row['space'] != s.space.wire)) {
      throw const FormatException();
    }
    return InkBeautifyGroup(
      row['id'] as String,
      s.layer,
      s.space,
      ids,
      InkBeautifyItem(
        kind,
        box(sources),
        s.color,
        text: text,
        shape: shape,
        sketch: block['sketch'] == true,
        uncertainSpans: uncertain,
      ),
      fontFamily: font,
      mode: InkStyle.values.firstWhere((m) => m.wire == row['mode']),
      original: row['original'] == true,
    );
  }

  Map<String, dynamic> json() => {
    'id': id,
    'layerId': layerId,
    'space': space.wire,
    'sourceStrokeIds': sourceStrokeIds,
    'mode': mode.wire,
    'fontFamily': fontFamily,
    if (original) 'original': true,
    'blocks': [item.json()],
  };
}

typedef InkLookup = StudyStroke? Function(String);

class InkReview {
  List<InkBeautifyGroup> saved = const [];
  void Function()? cancel;
  bool get busy => cancel != null;

  void reconcile(InkLookup lookup) {
    if (saved.isEmpty) return;
    final next = <InkBeautifyGroup>[];
    var dirty = false;
    for (final g in saved) {
      final src = g.sourceStrokeIds.map(lookup).nonNulls.toList();
      if (src.length != g.sourceStrokeIds.length ||
          src.any(
            (s) =>
                s.space != g.space ||
                s.layer != src.first.layer ||
                s.color != src.first.color ||
                s.anchor != src.first.anchor ||
                s.page != src.first.page,
          )) {
        dirty = true;
        continue;
      }
      final bounds = InkBeautifyGroup.box(src);
      if (bounds != g.item.bounds ||
          src.first.color != g.item.color ||
          src.first.layer != g.layerId) {
        next.add(
          g.copy(
            item: g.item.copy(bounds: bounds, color: src.first.color),
            layer: src.first.layer,
          ),
        );
        dirty = true;
      } else {
        next.add(g);
      }
    }
    if (dirty) saved = next;
  }

  void load(List rows, List<StudyStroke> strokes) {
    if (rows.isEmpty) return;
    final sources = {for (final s in strokes) s.id: s};
    final ids = <String>{}, taken = <String>{};
    final groups = <InkBeautifyGroup>[];
    for (final row in rows) {
      try {
        final g = InkBeautifyGroup.parse(row as Map, sources);
        if (g.sourceStrokeIds.any(taken.contains) || !ids.add(g.id)) continue;
        groups.add(g);
        taken.addAll(g.sourceStrokeIds);
      } on Object {
        continue;
      } // Corrupt optional metadata cannot suppress valid ink.
    }
    saved = groups;
  }
}

mixin InkReviewHost on ChangeNotifier {
  bool get reviewErasing;
  bool visible(String id);
  StudyStroke? strokeById(String id);
  StudyStroke worldStroke(StudyStroke stroke);
  final review = InkReview();
  bool refreshingReview = false;
  void refreshReview() {
    refreshingReview = true;
    try {
      notifyListeners();
    } finally {
      refreshingReview = false;
    }
  }

  Rect? linkedInkBounds(
    Iterable<String> ids, {
    Rect? region,
    Rect Function(StudyStroke)? project,
  }) {
    Rect? bounds;
    for (final id in ids) {
      final stroke = strokeById(id);
      if (stroke == null || !visible(stroke.layer)) return null;
      final box = project?.call(stroke) ?? worldStroke(stroke).bounds;
      bounds = bounds?.expandToInclude(box) ?? box;
    }
    if (bounds == null || region == null) return bounds;
    return Rect.fromLTWH(
      bounds.left + region.left * bounds.width,
      bounds.top + region.top * bounds.height,
      region.width * bounds.width,
      region.height * bounds.height,
    ).intersect(bounds);
  }
}
