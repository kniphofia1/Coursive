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
    if (region != null)
      'region': [region!.left, region!.top, region!.width, region!.height],
    if (inkRegion case final r?)
      'ink_region': [r.left, r.top, r.width, r.height],
    'stroke_ids': strokeIds,
  };
  factory StudyAnchor.fromJson(Map m, {Rect? inkRegion}) {
    Rect? readRect(dynamic value) => switch (value) {
      [num x, num y, num w, num h] => Rect.fromLTWH(
        x.toDouble(),
        y.toDouble(),
        w.toDouble(),
        h.toDouble(),
      ),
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

class StudyBlock {
  StudyBlock({
    required this.type,
    this.text = '',
    this.items = const [],
    this.columns = const [],
    this.rows = const [],
    this.language = '',
    this.hint = '',
    this.answer = '',
  });
  final String type;
  String text, language, hint, answer;
  List<String> items, columns;
  List<List<String>> rows;
  Map<String, dynamic> json() => {
    'type': type,
    'text': text,
    'items': items,
    'columns': columns,
    'rows': rows,
    'language': language,
    'hint': hint,
    'answer': answer,
  };
  factory StudyBlock.fromJson(Map m) => StudyBlock(
    type: '${m['type']}',
    text: '${m['text'] ?? ''}',
    items: (m['items'] as List? ?? []).cast<String>(),
    columns: (m['columns'] as List? ?? []).cast<String>(),
    rows: [
      for (final r in m['rows'] as List? ?? []) (r as List).cast<String>(),
    ],
    language: '${m['language'] ?? ''}',
    hint: '${m['hint'] ?? ''}',
    answer: '${m['answer'] ?? ''}',
  );
  StudyBlock copy() => StudyBlock(
    type: type,
    text: text,
    items: List.of(items),
    columns: List.of(columns),
    rows: [for (final row in rows) List.of(row)],
    language: language,
    hint: hint,
    answer: answer,
  );
  String get plainText => [
    text,
    ...items,
    columns.join(' | '),
    ...rows.map((r) => r.join(' | ')),
    hint,
    answer,
  ].where((s) => s.isNotEmpty).join('\n');
}

enum StudyCardEdge { top, right, bottom, left }

class StudyConnection {
  StudyConnection(
    this.id,
    this.from,
    this.to,
    this.label, {
    this.fromEdge,
    this.toEdge,
    this.color = 0,
    this.direction = "forward",
    this.showLabel = false,
  });
  final String id, from, to;
  String label, direction;
  int color;
  bool showLabel;
  final StudyCardEdge? fromEdge, toEdge;

  StudyConnection copy({
    String? from,
    String? to,
    StudyCardEdge? fromEdge,
    StudyCardEdge? toEdge,
  }) => StudyConnection(
    id,
    from ?? this.from,
    to ?? this.to,
    label,
    fromEdge: fromEdge ?? this.fromEdge,
    toEdge: toEdge ?? this.toEdge,
    color: color,
    direction: direction,
    showLabel: showLabel,
  );

  Map<String, dynamic> json() => {
    'id': id,
    'from': from,
    'to': to,
    'label': label,
    if (color != 0) 'color': color,
    if (direction != 'forward') 'direction': direction,
    if (showLabel) 'show_label': true,
    if (fromEdge != null) 'from_edge': fromEdge!.name,
    if (toEdge != null) 'to_edge': toEdge!.name,
  };
  factory StudyConnection.fromJson(Map m) => StudyConnection(
    '${m['id']}',
    '${m['from']}',
    '${m['to']}',
    '${m['label']}',
    color: (m['color'] as num?)?.toInt() ?? 0,
    direction: const {'both', 'none'}.contains(m['direction'])
        ? m['direction'] as String
        : 'forward',
    showLabel: m['show_label'] == true,
    fromEdge: StudyCardEdge.values
        .where((edge) => edge.name == m['from_edge'])
        .firstOrNull,
    toEdge: StudyCardEdge.values
        .where((edge) => edge.name == m['to_edge'])
        .firstOrNull,
  );
}

class StudySelection {
  String? objectId;
  int start = 0, end = 0;
  Rect? region;
  final strokeIds = <String>{};
  void clear() {
    objectId = null;
    start = end = 0;
    region = null;
    strokeIds.clear();
  }

  Map<String, dynamic> json() => {
    'object_id': objectId ?? '',
    'start': start,
    'end': end,
    if (region != null)
      'region': [region!.left, region!.top, region!.width, region!.height],
    'stroke_ids': strokeIds.toList(),
  };
}
