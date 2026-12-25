import '../plugins/selection_context.dart';
import '../plugins/srs.dart';

import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import 'study_document.dart';

String normalizedStudyKey(String value) => value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

bool samePassage(Map a, Map b) {
  if (a['kind'] != b['kind'] || a['card_id'] != b['card_id'] || a['quote'] != b['quote']) {
    return false;
  }
  if (a['kind'] == 'subtitle') {
    return a['media_ref'] == b['media_ref'] && a['start_ms'] == b['start_ms'] && a['end_ms'] == b['end_ms'];
  }
  return a['page'] == b['page'] && listEquals(a['utf16_range'] as List, b['utf16_range'] as List);
}

extension StudyLearning on StudyDocument {
  /// The host supplies identity, position, revision and owner. A repeat of
  /// the same range is a no-op even when its layout boxes changed.
  StudyPluginBatch? mergeSelection(String owner, Map request, Offset position, {String? sentence}) {
    final key = request['key'], raw = request['selection'], content = request['content'];
    if (key is! String || key.trim().isEmpty || key.length > 240 || raw is! Map || content is! Map) {
      throw const FormatException('选区卡片无效');
    }
    final selection = SelectionContext.parse(raw.cast<String, dynamic>());
    if (selection == null) throw const FormatException('选区无效');
    final normalized = normalizedStudyKey(key);
    final old = pluginObjects
        .where((o) => o.pluginId == owner && normalizedStudyKey(o.mergeKey) == normalized)
        .firstOrNull;
    final data = content['data'];
    if (data != null && data is! Map) throw const FormatException('卡片数据无效');
    final value =
        old?.json() ??
        <String, dynamic>{
          'id': studyId(),
          'schemaVersion': 1,
          'type': '$owner.card',
          'geometry': {'x': position.dx, 'y': position.dy, 'w': 340, 'h': 340},
          'createdBy': {'pluginId': owner},
          'interactionPolicy': {'mode': 'edit'},
          'content': {
            ...content,
            'data': {...?data as Map?, 'merge_key': normalized},
          },
          if (request['srs'] != null) 'srs': request['srs'],
        };
    final anchors = value['sourceAnchors'] as List? ?? [];
    if (anchors.any((a) => a['kind'] == 'selection' && samePassage(a['selection'], raw))) {
      return null;
    }
    value['sourceAnchors'] = [
      ...anchors,
      {'kind': 'selection', 'selection': selection.toJson(), 'text': ?sentence},
    ];
    value['revision'] = (old?.revision ?? 0) + 1;
    return checkPluginBatch(owner, {
      'revision': pluginRevision,
      'objects': [value],
    });
  }

  void setCardSrs(String id, Object? value, int expectedEdit) {
    final card = cardById(id);
    final next = StudySrs.read(value);
    if (edit != expectedEdit || card == null || !editable(card.layer) || (value != null && next == null)) {
      throw const FormatException('卡片已变化或复习状态无效');
    }
    checkpoint();
    card.srs = next;
    changed();
  }
}
