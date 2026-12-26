import 'dart:ui';

/// UTF-16 ranges match Dart/JavaScript selection offsets; regions are object-normalized.
class StudyAnchor {
  StudyAnchor({
    required this.id,
    required this.objectId,
    required this.kind,
    this.workspaceId = '',
    this.spaceId = '',
    this.materialId = '',
    this.snapshotMaterialId = '',
    this.snapshotPage = false,
    this.documentId = '',
    this.sourceLectureId = '',
    this.originalPath = '',
    this.page = 0,
    this.start = 0,
    this.end = 0,
    this.timeStartMs = 0,
    this.timeEndMs = 0,
    this.fingerprint = '',
    this.quote = '',
    this.region,
    this.inkRegion,
    List<String> strokeIds = const [],
  }) : strokeIds = List.unmodifiable(strokeIds);
  final String id,
      objectId,
      kind,
      documentId,
      fingerprint,
      quote,
      workspaceId,
      spaceId,
      materialId,
      snapshotMaterialId,
      sourceLectureId,
      originalPath;
  final int page, start, end, timeStartMs, timeEndMs;
  final bool snapshotPage;
  final Rect? region;

  /// Selected part of the linked strokes, normalized to their combined bounds.
  final Rect? inkRegion;
  final List<String> strokeIds;
  Map<String, dynamic> json() => {
    'id': id,
    'objectId': objectId,
    'kind': kind,
    'canvasId': workspaceId,
    if (spaceId.isNotEmpty) 'spaceId': spaceId,
    if (materialId.isNotEmpty) 'materialId': materialId,
    if (snapshotPage) 'snapshotPage': true,
    if (snapshotMaterialId.isNotEmpty) 'snapshotMaterialId': snapshotMaterialId,
    'document_id': documentId,
    'source_lecture_id': sourceLectureId,
    'original_path': originalPath,
    'page': page,
    'start': start,
    'end': end,
    'time_start_ms': timeStartMs,
    'time_end_ms': timeEndMs,
    'fingerprint': fingerprint,
    'quote': quote,
    if (region != null) 'region': [region!.left, region!.top, region!.width, region!.height],
    if (inkRegion case final r?) 'ink_region': [r.left, r.top, r.width, r.height],
    'stroke_ids': strokeIds,
  };
  factory StudyAnchor.fromJson(Map m, {Rect? inkRegion}) {
    Rect? readRect(dynamic value) => switch (value) {
      [num x, num y, num w, num h] => Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
      _ => null,
    };
    return StudyAnchor(
      id: '${m['id']}',
      objectId: '${m['objectId']}',
      kind: m['kind'] == 'pdfdoc' ? 'pdf' : '${m['kind']}',
      workspaceId: '${m['canvasId'] ?? ''}',
      spaceId: m['spaceId'] ?? '',
      materialId: m['materialId'] ?? '',
      snapshotPage: m['snapshotPage'] == true,
      snapshotMaterialId: m['snapshotMaterialId'] ?? '',
      documentId: '${m['document_id'] ?? ''}',
      sourceLectureId: '${m['source_lecture_id'] ?? ''}',
      originalPath: '${m['original_path'] ?? ''}',
      page: (m['page'] as num? ?? 0).toInt(),
      start: (m['start'] as num? ?? 0).toInt(),
      end: (m['end'] as num? ?? 0).toInt(),
      timeStartMs: (m['time_start_ms'] as num? ?? 0).toInt(),
      timeEndMs: (m['time_end_ms'] as num? ?? 0).toInt(),
      fingerprint: '${m['fingerprint'] ?? ''}',
      quote: '${m['quote'] ?? ''}',
      region: readRect(m['region']),
      inkRegion: inkRegion ?? readRect(m['ink_region']),
      strokeIds: (m['stroke_ids'] as List? ?? []).cast<String>(),
    );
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
    if (row is! Map || row['id'] is! String || (row['id'] as String).isEmpty || row['preview'] is! String) {
      return null;
    }
    final from = Locator.read(row['source']), to = Locator.read(row['target']);
    final kind = AnchorRelation.values.where((k) => k.name == row['relation']).firstOrNull;
    if (from == null || to == null || kind == null) return null;
    return AnchorLink(row['id'], from, to, kind, row['preview'], extra: Map.unmodifiable(row.cast<String, dynamic>()));
  }

  AnchorLink retarget(String from, String to) => AnchorLink(
    id,
    source.card == from ? source : Locator.cardRef(from),
    target.card == to ? target : Locator.cardRef(to),
    relation,
    preview,
    extra: _extra,
  );
  Map<String, dynamic> json() => {
    ..._extra,
    'id': id,
    'source': source.json(),
    'target': target.json(),
    'relation': relation.name,
    'preview': preview,
  };
}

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
  int get toMs => kind == 'media' ? _data['to_ms'] ?? 0 : 0;
  int get itemIndex => kind == 'quiz_item' ? _data['item_index'] : 0;
  Rect? get region {
    if (!const {'image', 'pdf', 'ink'}.contains(kind)) return null;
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
    final validRect =
        r == null ||
        r is List &&
            r.length == 4 &&
            r.every((n) => n is num && n >= 0 && n <= 1) &&
            r[2] > 0 &&
            r[3] > 0 &&
            r[0] + r[2] <= 1.000001 &&
            r[1] + r[3] <= 1.000001;
    final strokes = data['stroke_ids'];
    final valid = switch (data['kind']) {
      'card' => true,
      'text' => range('start', 'end'),
      'media' => index('from_ms') && (data['to_ms'] == null || range('from_ms', 'to_ms')),
      'image' => validRect,
      'ink' =>
        validRect &&
            strokes is List &&
            strokes.isNotEmpty &&
            strokes.length <= 512 &&
            strokes.every((v) => v is String && v.isNotEmpty),
      'quiz_item' => index('item_index'),
      'pdf' => index('page') && data['page'] > 0 && validRect,
      _ => false,
    };
    return valid ? Locator._(Map.unmodifiable(data.cast<String, dynamic>())) : null;
  }

  /// An exact old match wins. After drift an ambiguous quote is stale.
  Locator? relocate(String text) {
    if (kind != 'text') return this;
    bool boundary(int n) => n == 0 || n == text.length || text.codeUnitAt(n) < 0xdc00 || text.codeUnitAt(n) > 0xdfff;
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

  List<String> get strokeIds => (_data['stroke_ids'] as List? ?? const []).cast<String>();
  static Locator cardRef(String id) => Locator._({'kind': 'card', 'card': id});
  Locator forCard(String value) => Locator._({..._data, 'card': value});
  static Locator legacy(StudyAnchor a) {
    final common = {
      'card': a.objectId.isEmpty && a.strokeIds.isNotEmpty ? a.strokeIds.first : a.objectId,
      if (a.workspaceId.isNotEmpty) 'canvas_id': a.workspaceId,
      if (a.quote.isNotEmpty) 'quote': a.quote,
    };
    final rect = a.region ?? a.inkRegion;
    return read({
          ...common,
          if (a.strokeIds.isNotEmpty || a.kind == 'image') ...{
            'kind': a.strokeIds.isNotEmpty ? 'ink' : 'image',
            if (a.strokeIds.isNotEmpty) 'stroke_ids': a.strokeIds,
            if (rect != null) 'region': [rect.left, rect.top, rect.width, rect.height],
          } else if (a.page > 0) ...{
            'kind': 'pdf',
            'page': a.page,
            if (rect != null) 'region': [rect.left, rect.top, rect.width, rect.height],
          } else if (a.timeEndMs > a.timeStartMs || a.kind == "video") ...{
            'kind': 'media',
            'from_ms': a.timeStartMs,
            if (a.timeEndMs > a.timeStartMs) 'to_ms': a.timeEndMs,
          } else ...{
            'kind': 'text',
            'start': a.start,
            'end': a.end,
          },
        }) ??
        Locator._({...common, 'kind': 'card'});
  }
}
