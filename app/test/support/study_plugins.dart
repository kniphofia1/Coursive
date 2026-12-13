import 'dart:ui';
import 'package:coursive/features/study_canvas/study_document.dart';

import 'study_ink.dart' show sheet;

/// A valid object of [plugin] at [revision].
Map<String, dynamic> object(
  String id, {
  String plugin = 'review-lab',
  int revision = 1,
  String title = '复习卡',
  Rect rect = const Rect.fromLTWH(280, 320, 300, 120),
}) => {
  'id': id,
  'type': '$plugin.card',
  'schemaVersion': 1,
  'geometry': {
    'x': rect.left,
    'y': rect.top,
    'w': rect.width,
    'h': rect.height,
  },
  'content': {
    'title': title,
    'text': '先展开定义，再代入。',
    'data': {
      'cards': [
        {'front': 'Q1', 'back': 'A1'},
      ],
    },
  },
  'sourceAnchors': [
    {
      'kind': 'lecture',
      'lectureId': 'fixture',
      'startMs': 12000,
      'endMs': 34000,
    },
  ],
  'createdBy': {'pluginId': plugin, 'pluginVersion': '0.1.0'},
  'revision': revision,
  'interactionPolicy': {'mode': 'select'},
};

StudyDocument withObjects(List<Map<String, dynamic>> objects) =>
    StudyDocument.fromJson({
      ...sheet().json(),
      'version': 5,
      'plugin_objects': objects,
    });
