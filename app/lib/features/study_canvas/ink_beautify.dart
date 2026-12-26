import 'package:flutter/foundation.dart';

import 'dart:convert';
import 'dart:ui';

import 'study_geometry.dart';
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
  InkBeautifyItem copy({String? correction, bool? sketch, Rect? bounds, int? color}) => InkBeautifyItem(
    kind,
    bounds ?? this.bounds,
    color ?? this.color,
    text: correction ?? text,
    shape: shape,
    sketch: sketch ?? this.sketch,
    uncertainSpans: correction == null ? uncertainSpans : const [],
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

/// One independently reversible group per semantic block. Recompute geometry
/// from the actual samples, including after loading a synchronized document.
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
  InkBeautifyGroup copy({
    InkStyle? mode,
    String? fontFamily,
    bool? original,
    InkBeautifyItem? item,
    String? layer,
  }) => InkBeautifyGroup(
    id,
    layer ?? layerId,
    space,
    sourceStrokeIds,
    item ?? this.item,
    mode: mode ?? this.mode,
    fontFamily: fontFamily ?? this.fontFamily,
    original: original ?? this.original,
  );
  static Rect box(Iterable<StudyStroke> strokes) =>
      strokes.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b));

  static InkBeautifyGroup parse(Map row, Map<String, StudyStroke> strokes, {bool persisted = false}) {
    final ids = List<String>.unmodifiable(row['sourceStrokeIds'] as List);
    if (ids.isEmpty || ids.length > 1500 || ids.toSet().length != ids.length) throw const FormatException();
    final sources = [for (final id in ids) strokes[id] ?? (throw const FormatException())];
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
    final block = persisted ? (row['blocks'] as List).single as Map : row;
    final kind = block['kind'] as String;
    final text = block['text'] as String? ?? '';
    final shape = block['shape'] as String? ?? '';
    final uncertain = List<String>.unmodifiable(block['uncertainSpans'] as List? ?? []);
    final font = row['fontFamily'] as String? ?? 'lxgw';
    if (!{'lxgw', 'caveat', 'excalifont'}.contains(font) ||
        !{'text', 'math', 'shape', 'keep_raw'}.contains(kind) ||
        (kind == 'shape'
            ? !{'arrow', 'line', 'circle', 'ellipse', 'rectangle'}.contains(shape)
            : shape.isNotEmpty) ||
        (kind == 'text' || kind == 'math'
            ? text.trim().isEmpty && row['mode'] != 'aligned_ink'
            : text.isNotEmpty) ||
        utf8.encode(text).length > 8192 ||
        uncertain.length > 64 ||
        uncertain.any((v) => v.isEmpty || !text.contains(v) || utf8.encode(v).length > 256) ||
        persisted && (row['layerId'] != s.layer || row['space'] != s.space.wire)) {
      throw const FormatException();
    }
    return InkBeautifyGroup(
      persisted ? row['id'] as String : studyId(),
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
      mode: persisted ? InkStyle.values.firstWhere((m) => m.wire == row['mode']) : InkStyle.handwritten,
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

/// Preview lives outside history, recovery drafts and synchronization.
class InkReview {
  List<InkBeautifyGroup> _saved = const [];
  List<InkBeautifyGroup> get saved => _saved;
  set saved(List<InkBeautifyGroup> value) {
    _saved = List.unmodifiable(value);
    _index();
  }

  bool original = false, compare = false;
  List<InkBeautifyGroup>? preview;
  bool busy = false;
  void Function()? cancel;
  Map<String, StudyStroke> snapshot = const {};
  final _byStroke = <String, InkBeautifyGroup>{};
  void _index() {
    _byStroke.clear();
    for (final g in _saved) {
      for (final id in g.sourceStrokeIds) {
        _byStroke[id] = g;
      }
    }
  }

  InkBeautifyGroup? owner(String id) => _byStroke[id];
  Iterable<InkBeautifyGroup> get visible sync* {
    for (final g in _saved) {
      if (original ||
          g.original ||
          g.item.kind == 'keep_raw' ||
          preview != null && snapshot.containsKey(g.sourceStrokeIds.first)) {
        continue;
      }
      yield g;
    }
    if (!compare && preview != null) yield* preview!.where((g) => !g.original && g.item.kind != 'keep_raw');
  }

  Set<String> expand(Iterable<String> ids) => {
    for (final id in ids)
      ...(original || owner(id)?.original == true ? [id] : owner(id)?.sourceStrokeIds ?? [id]),
  };
  void reset() {
    busy = false;
    cancel = null;
    preview = null;
    snapshot = const {};
    compare = false;
  }

  void duplicate(Map<String, StudyStroke> copies) {
    if (saved.isEmpty) return;
    final additions = <InkBeautifyGroup>[];
    for (final g in saved) {
      final src = g.sourceStrokeIds.map((id) => copies[id]).nonNulls.toList();
      if (src.length != g.sourceStrokeIds.length) continue;
      additions.add(
        InkBeautifyGroup(
          studyId(),
          src.first.layer,
          g.space,
          [for (final s in src) s.id],
          g.item.copy(bounds: InkBeautifyGroup.box(src)),
          fontFamily: g.fontFamily,
          mode: g.mode,
          original: g.original,
        ),
      );
    }
    if (additions.isNotEmpty) saved = [...saved, ...additions];
  }

  void reconcile(InkLookup lookup) {
    if (_saved.isEmpty) return;
    final next = <InkBeautifyGroup>[];
    var dirty = false;
    for (final g in _saved) {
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
      if (bounds != g.item.bounds || src.first.color != g.item.color || src.first.layer != g.layerId) {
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
        final g = InkBeautifyGroup.parse(row as Map, sources, persisted: true);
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
  bool editable(String id);
  bool visible(String id);
  void changed();
  void checkpoint();
  StudyStroke? strokeById(String id);
  StudyStroke worldStroke(StudyStroke stroke);
  List<StudyStroke> get strokes;
  int strokeSlot(String id);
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

  bool applyInkReview({bool restore = false}) {
    final r = review;
    if (reviewErasing ||
        r.preview == null ||
        r.snapshot.isEmpty ||
        r.snapshot.entries.any((e) => !identical(strokeById(e.key), e.value) || !editable(e.value.layer))) {
      return false;
    }
    checkpoint();
    r.saved = [
      for (final g in r.saved)
        if (!g.sourceStrokeIds.any(r.snapshot.containsKey)) g,
      if (!restore) ...r.preview!,
    ];
    r.reset();
    r.original = false;
    changed();
    return true;
  }

  Rect? linkedInkBounds(Iterable<String> ids, {Rect? region, Rect Function(StudyStroke)? project}) {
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

  void expandReviewCuts(List<(int, List<StudyStroke>)> cuts) {
    if (!review.original && review.saved.isNotEmpty) {
      final ids = review.expand(cuts.map((c) => strokes[c.$1].id));
      final slots = <int>{};
      for (final id in ids) {
        final g = review.owner(id);
        final slot = strokeSlot(id);
        if (slot >= 0 && g != null && !g.original && editable(g.layerId)) slots.add(slot);
      }
      cuts.removeWhere((c) => slots.contains(c.$1));
      cuts.addAll([for (final i in slots) (i, <StudyStroke>[])]);
      cuts.sort((a, b) => a.$1.compareTo(b.$1));
    }
  }
}
