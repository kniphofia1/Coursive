import 'dart:convert';
import 'dart:math' as math;

import '../../widgets/ui_fabric/fabric_fallback.dart';
import 'study_document.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import 'markdown_passage_locator.dart';

// Grounded answers: numbered citations, the view a citation leads to and the
// way back. Contract: docs/specs/0027-grounded-canvas-answers.md.

final _evidenceMarker = RegExp(r'\[\[e:([A-Za-z0-9_-]{1,12})\]\]');

/// Replaces host-issued markers with numbered links in the order of
/// [evidence]; a marker without kept evidence is dropped.
String studyEvidenceMarkdown(String answer, List evidence) {
  final order = {
    for (var i = 0; i < evidence.length; i++)
      '${(evidence[i] as Map)['id']}': i + 1,
  };
  return answer.replaceAllMapped(_evidenceMarker, (m) {
    final n = order[m[1]];
    return n == null ? '' : '[$n](coursive-evidence:${m[1]})';
  });
}

/// Keep interactive teaching material on the canvas, without composer actions.
String studyCanvasAnswer(String answer) => replaceFabricBlocks(answer,
    (block) => block.kind == 'actions' ? '' : block.source).replaceAll(fabricMarkers, '');

/// The answer as a reader keeps it: no markers.
String studyPlainAnswer(String answer) => portableAnswerMarkdown(answer);

final _legacyCitation = RegExp(r'\[[^\]\n]+\]\(coursive://citation/(e\d+)\)');

/// Course answers from the first course-scope builds linked citations as
/// `[n](coursive://citation/eN)` beside a `citations` table. They load as
/// schema 2 evidence, so one renderer and one way back serve every answer.
void studyUpgradeCitations(Map turn) {
  final result = turn['result'];
  if (result is! Map ||
      result['schema_version'] == 2 ||
      result['citations'] is! List) {
    return;
  }
  final evidence = [
    for (final c in (result['citations'] as List).whereType<Map>())
      if (c['source'] is Map && '${c['id']}'.startsWith('e'))
        _legacyEvidence(c),
  ].take(24).toList();
  final ids = {for (final e in evidence) e['id']};
  turn['answer'] = '${turn['answer'] ?? ''}'.replaceAllMapped(
    _legacyCitation,
    (m) => ids.contains(m[1]) ? '[[e:${m[1]}]]' : '',
  );
  turn['result'] = {
    'sources': result['sources'] ?? const [],
    'schema_version': 2,
    'evidence': evidence,
    'suggestions': const [],
  };
}

Map<String, dynamic> _legacyEvidence(Map c) {
  final s = Map<String, dynamic>.from(c['source'] as Map)
    ..remove('text')
    ..remove('snippet');
  final from = (s['time_start_ms'] as num? ?? 0).toInt();
  final to = (s['time_end_ms'] as num? ?? 0).toInt();
  final page = (s['page'] as num? ?? 0).toInt();
  final label = '${c['label'] ?? ''}';
  return {
    'id': '${c['id']}',
    'source_id': 'course-${s['id']}',
    'kind': to > from ? 'timestamped_transcript' : 'exact_text',
    'status': 'verified',
    'label': label.substring(0, math.min(120, label.length)),
    'anchor': {
      'id': '${s['id']}',
      'canvasId': '',
      'objectId': '',
      'kind': to > from
          ? 'video'
          : page > 0
          ? 'pdf'
          : 'text',
      'source_lecture_id': '${s['lecture_id'] ?? ''}',
      'original_path': '${s['path'] ?? ''}',
      if (page > 0) 'page': page,
      if (to > from) ...{'time_start_ms': from, 'time_end_ms': to},
      'fingerprint': '${s['fingerprint'] ?? ''}',
    },
    'course_source': s,
  };
}

/// A pinned answer's identity: its conversation turn, hashed (FNV-1a) when
/// the key would exceed the 100 characters a card generation may hold.
String studyPinGeneration(String conversation, String turn) {
  final key = 'canvas-turn:$conversation:$turn';
  if (key.length <= 100) return key;
  var h = 0xcbf29ce484222325;
  for (final b in utf8.encode(key)) {
    h = (h ^ b) * 0x100000001b3;
  }
  return 'canvas-turn:#${h.toUnsigned(64).toRadixString(16)}';
}

/// Schema 2 citations of a saved turn, or null for older turns.
List<Map>? studyTurnEvidence(Map turn) {
  final result = turn['result'];
  if (result is! Map || result['schema_version'] != 2) return null;
  return (result['evidence'] as List? ?? const []).whereType<Map>().toList();
}

/// Ordered provenance for both ways of keeping an answer.
List<StudyAnchor> studyAnswerSources(
  Map turn,
  Iterable<StudyCard> cards,
  String workspaceId,
) {
  final ids = cards.map((c) => c.id).toSet();
  final selected = <StudyAnchor>[],
      citations = <StudyAnchor>[],
      sources = <StudyAnchor>[];
  for (final chip in (turn['chips'] as List? ?? []).whereType<Map>()) {
    final raw = chip['anchor'];
    final anchor = raw is Map
        ? StudyAnchor.fromJson(raw)
        : StudyAnchor(
            id: 'object-${chip['object_id']}',
            objectId: '${chip['object_id']}',
            kind: 'text',
          );
    final passage =
        chip['kind'] == 'passage' &&
        (anchor.quote.isNotEmpty || anchor.timeEndMs > anchor.timeStartMs);
    (passage ? selected : sources).add(anchor);
  }
  for (final e in studyTurnEvidence(turn) ?? <Map>[]) {
    if (e['status'] != 'verified' || e['course_source'] != null) continue;
    if (e['anchor'] case final Map raw) {
      final anchor = StudyAnchor.fromJson(raw);
      final precise = const {
        'exact_text',
        'timestamped_transcript',
      }.contains(e['kind']);
      (precise ? citations : sources).add(anchor);
    }
  }
  for (final raw
      in ((turn['result'] as Map?)?['sources'] as List? ?? [])
          .whereType<Map>()) {
    sources.add(
      StudyAnchor.fromJson({'id': 'object-${raw['objectId']}', ...raw}),
    );
  }
  final seen = <String>{};
  String location(StudyAnchor a) {
    final fields = a.json()
      ..remove('fingerprint')
      ..remove('canvasId');
    // A legacy rendered-only locator distinguishes repeated quotations.
    if (a.end > a.start || markdownBlockIndex(a.id) == null) {
      fields.remove('id');
    }
    return jsonEncode(fields);
  }

  return [
    for (final a in [...selected, ...citations, ...sources])
      if ((a.workspaceId.isEmpty || a.workspaceId == workspaceId) &&
          (ids.contains(a.objectId) ||
              a.kind == 'ink' ||
              a.objectId == 'lecture') &&
          seen.add(location(a)))
        a,
  ].take(24).toList();
}
