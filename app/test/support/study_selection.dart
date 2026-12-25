import 'dart:convert';
import 'dart:typed_data';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'study_canvas.dart';

class ToolsApi extends FixtureApi {
  ToolsApi(super.doc);
  Uint8List? uploaded;
  int starts = 0;
  @override
  Future<dynamic> importStudyAsset(
    String id,
    String name,
    Stream<List<int>> data,
    int length,
  ) async {
    final b = BytesBuilder();
    await for (final c in data) {
      b.add(c);
    }
    uploaded = b.toBytes();
    return {
      'objects': [
        StudyCard(
          id: 'capture',
          type: 'image',
          layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 320, 240),
        ).json(),
      ],
    };
  }

  @override
  Future<dynamic> studyContext(String id, Map<String, dynamic> q) async => {
    'sources': [
      for (final key in q['objects'] as List? ?? [])
        {
          'anchor': {
            'id': 'object-$key',
            'kind': 'text',
            'objectId': key,
            'page': 3,
          },
        },
      if (((q['selection'] as Map?)?['stroke_ids'] as List? ?? []).isNotEmpty)
        {
          'anchor': {
            'id': 'selected-ink',
            'kind': 'ink',
            'objectId': '',
            'stroke_ids': q['selection']['stroke_ids'],
          },
        },
    ],
  };
  @override
  Future<dynamic> startCanvasRun(Map<String, dynamic> v) async {
    starts++;
    request = v;
    return {'id': 'recognition'};
  }

  @override
  Future<dynamic> canvasRun(String id) async => {
    'state': 'done',
    'answer': 'Recognized writing',
  };
  @override
  Future<dynamic> cancelCanvasRun(String id) async => {'state': 'cancelled'};
}

class SelectionApi extends FixtureApi {
  SelectionApi(super.doc);
  final uploads = <Uint8List>[];
  final metadata = <Map>[];
  bool failUpload = false;
  Map<String, dynamic>? answerResult;
  @override
  Future<dynamic> canvasRun(String id) async =>
      answerResult ?? await super.canvasRun(id);
  @override
  Future<dynamic> studyContext(String id, Map<String, dynamic> query) async {
    selection = query;
    return {
      'sources': [
        if ((query['selection']?['stroke_ids'] as List?)?.isNotEmpty == true)
          {
            'id': 'selected-ink',
            'kind': 'ink',
            'availability': 'vision_required',
            'anchor': {
              'id': 'selected-ink',
              'kind': 'ink',
              'objectId': query['selection']['object_id'] ?? '',
              'stroke_ids': query['selection']['stroke_ids'],
            },
          },
        for (final id in query['objects'] as List? ?? [])
          {
            'id': 'object-$id',
            'label': 'Selected page',
            'text': 'Page text',
            'availability': 'text',
            'anchor': {
              'id': 'object-$id',
              'kind': 'text',
              'objectId': id,
              'canvasId': 'lec:fixture',
              'fingerprint': 'page',
            },
          },
      ],
    };
  }

  @override
  Future<dynamic> uploadStudyAttachment(
    String lecture,
    Uint8List bytes,
    Map selection,
  ) async {
    uploads.add(Uint8List.fromList(bytes));
    metadata.add(jsonDecode(jsonEncode(selection)) as Map);
    if (failUpload) throw Exception('upload failed');
    return {
      'id': 'snapshot-${uploads.length}',
      'sha256': 'fixture-hash',
      'resource': 'saved.png',
      'mime_type': 'image/png',
      'width': 100,
      'height': 100,
      'selection': selection,
    };
  }
}

StudyDocument document() => StudyDocument()
  ..camera = Offset.zero
  ..zoom = 1
  ..cards = [
    for (var i = 0; i < 3; i++)
      StudyCard(
        id: 'p$i',
        type: 'text',
        layer: 'main',
        rect: Rect.fromLTWH(200 + i * 220, 220, 180, 200),
        title: 'Page $i',
        text: 'Content $i',
      ),
  ];

Future<void> settleAsync(WidgetTester t) async {
  await t.runAsync(() async {
    for (var i = 0; i < 35; i++) {
      await t.pump();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  await t.pumpAndSettle();
}
