import 'dart:convert';
import 'dart:ui';

import 'study_card.dart';
import 'study_content.dart';

/// A wire locator uses the same half-open UTF-16 offsets as desk locate.
/// Reading an unknown field never drops it from the stored document.
class Locator {
  Locator._(this._data);
  final Map<String, dynamic> _data;
  String get card => _data['card'];
  String get canvasId => _data['canvas_id'] ?? '';
  String get kind => _data['kind'];
  String get quote => _data['quote'] ?? '';
  int get start => kind == 'text' ? _data['start'] : 0;
  int get end => kind == 'text' ? _data['end'] : 0;
  int get page => kind == 'pdf' ? _data['page'] : 0;
  int get fromMs => kind == 'media' ? _data['from_ms'] : 0;
  int get toMs => kind == 'media' ? _data['to_ms'] : 0;
  int get itemIndex => kind == 'quiz_item' ? _data['item_index'] : 0;
  Rect? get region {
    if (kind != 'pdf') return null;
    final box = _data['region'] as List?;
    if (box == null) return null;
    final v = box.cast<num>().map((n) => n.toDouble()).toList();
    return Rect.fromLTWH(v[0], v[1], v[2], v[3]);
  }

  Map<String, dynamic> json() => Map.of(_data);

  static Locator? read(Object? data) {
    if (data is! Map ||
        data['card'] is! String ||
        (data['card'] as String).isEmpty ||
        data['quote'] != null && data['quote'] is! String ||
        data['canvas_id'] != null && data['canvas_id'] is! String) {
      return null;
    }
    bool index(String key) => data[key] is int && data[key] >= 0;
    bool range(String a, String b) => index(a) && index(b) && data[b] > data[a];
    final r = data['region'];
    final valid = switch (data['kind']) {
      'card' => true,
      'text' => range('start', 'end'),
      'media' => range('from_ms', 'to_ms'),
      'quiz_item' => index('item_index'),
      'pdf' =>
        index('page') &&
            data['page'] > 0 &&
            (r == null ||
                r is List &&
                    r.length == 4 &&
                    r.every((v) => v is num && v >= 0 && v <= 1) &&
                    r[2] > 0 &&
                    r[3] > 0 &&
                    r[0] + r[2] <= 1.000001 &&
                    r[1] + r[3] <= 1.000001),
      _ => false,
    };
    return valid
        ? Locator._(Map.unmodifiable(data.cast<String, dynamic>()))
        : null;
  }

  /// An exact old match wins. After drift an ambiguous quote is stale.
  Locator? relocate(String text) {
    if (kind != 'text') return this;
    bool boundary(int n) =>
        n == 0 ||
        n == text.length ||
        text.codeUnitAt(n) < 0xdc00 ||
        text.codeUnitAt(n) > 0xdfff;
    if (end <= text.length &&
        boundary(start) &&
        boundary(end) &&
        (quote.isEmpty || text.substring(start, end) == quote)) {
      return this;
    }
    if (quote.isEmpty) return null;
    final at = text.indexOf(quote);
    if (at < 0 || text.indexOf(quote, at + 1) >= 0) return null;
    return Locator._({..._data, 'start': at, 'end': at + quote.length});
  }

  static Locator legacy(StudyAnchor a) {
    final common = {
      'card': a.objectId,
      if (a.workspaceId.isNotEmpty) 'canvas_id': a.workspaceId,
      if (a.quote.isNotEmpty) 'quote': a.quote,
    };
    final rect = a.region;
    return read({
          ...common,
          if (a.page > 0) ...{
            'kind': 'pdf',
            'page': a.page,
            if (rect != null)
              'region': [rect.left, rect.top, rect.width, rect.height],
          } else if (a.timeEndMs > a.timeStartMs) ...{
            'kind': 'media',
            'from_ms': a.timeStartMs,
            'to_ms': a.timeEndMs,
          } else ...{
            'kind': 'text',
            'start': a.start,
            'end': a.end,
          },
        }) ??
        Locator._({...common, 'kind': 'card'});
  }
}

enum AnchorRelation { define, evidence, drill, expand, compare }

class AnchorLink {
  const AnchorLink(
    this.id,
    this.source,
    this.target,
    this.relation,
    this.preview, {
    this.legacy = false,
    this._extra = const {},
  });
  final String id, preview;
  final Locator source, target;
  final AnchorRelation relation;
  final bool legacy;
  final Map<String, dynamic> _extra;
  static AnchorLink? read(Object? row) {
    if (row is! Map ||
        row['id'] is! String ||
        (row['id'] as String).isEmpty ||
        row['preview'] is! String) {
      return null;
    }
    final from = Locator.read(row['source']), to = Locator.read(row['target']);
    final kind = AnchorRelation.values
        .where((k) => k.name == row['relation'])
        .firstOrNull;
    if (from == null || to == null || kind == null) return null;
    return AnchorLink(
      row['id'],
      from,
      to,
      kind,
      row['preview'],
      extra: Map.unmodifiable(row.cast<String, dynamic>()),
    );
  }

  Map<String, dynamic> json() => {
    ..._extra,
    'id': id,
    'source': source.json(),
    'target': target.json(),
    'relation': relation.name,
    'preview': preview,
  };
}

class AnchorGraph {
  final _out = <String, List<AnchorLink>>{}, _in = <String, List<AnchorLink>>{};
  Iterable<AnchorLink> outgoing(String id) => _out[id] ?? const [];
  Iterable<AnchorLink> backlinks(String id) => _in[id] ?? const [];

  AnchorGraph(Iterable<StudyCard> cards, {String canvasId = ''}) {
    final ids = cards.map((c) => c.id).toSet();
    bool local(Locator l) => l.canvasId.isEmpty || l.canvasId == canvasId;
    void add(AnchorLink edge) {
      if (local(edge.source) && ids.contains(edge.source.card)) {
        (_out[edge.source.card] ??= []).add(edge);
      }
      if (local(edge.target) && ids.contains(edge.target.card)) {
        (_in[edge.target.card] ??= []).add(edge);
      }
    }

    for (final card in cards) {
      for (final raw in card.anchorLinks) {
        final edge = AnchorLink.read(raw);
        if (edge != null && edge.source.card == card.id && local(edge.source)) {
          add(edge);
        }
      }
    }
    for (final card in cards.where((c) => c.derivedAsideCard)) {
      for (final a in card.sources) {
        if (a.objectId.isEmpty || a.objectId == card.id) continue;
        final from = Locator.legacy(a);
        if (backlinks(card.id).any(
          (e) =>
              e.source.card == from.card &&
              e.source.start == from.start &&
              e.source.page == from.page,
        )) {
          continue;
        }
        final title = card.title.isEmpty ? card.text : card.title;
        add(
          AnchorLink(
            'legacy:${jsonEncode([card.id, a.id])}',
            from,
            Locator.read({'kind': 'card', 'card': card.id})!,
            AnchorRelation.expand,
            title.split('\n').first,
            legacy: true,
          ),
        );
      }
    }
  }
}
