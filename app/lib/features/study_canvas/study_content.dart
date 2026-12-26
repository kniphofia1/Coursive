import 'dart:ui';
import '../../core/locator.dart';
export '../../core/locator.dart' show StudyAnchor;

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
    this.anchorLink,
    this.showLabel = false,
  });
  final AnchorLink? anchorLink;
  final String id, from, to;
  String label, direction;
  int color;
  bool showLabel;
  final StudyCardEdge? fromEdge, toEdge;

  StudyConnection copy({
    String? from,
    String? to,
    StudyCardEdge? fromEdge,
    AnchorLink? anchorLink,
    StudyCardEdge? toEdge,
  }) => StudyConnection(
    id,
    from ?? this.from,
    to ?? this.to,
    label,
    anchorLink:anchorLink??this.anchorLink?.retarget(from??this.from,to??this.to),
    fromEdge: fromEdge ?? this.fromEdge,
    toEdge: toEdge ?? this.toEdge,
    color: color,
    direction: direction,
    showLabel: showLabel,
  );

  Map<String, dynamic> json() => {
    'id': id,
    if(anchorLink!=null)'anchor_link':anchorLink!.json(),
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
    anchorLink: AnchorLink.read(m['anchor_link']),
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
