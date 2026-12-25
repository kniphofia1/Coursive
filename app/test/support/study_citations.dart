import 'package:coursive/features/study_canvas/study_evidence.dart' show CanvasCitationMark;
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'study_canvas.dart' as fixture;

const passage = '第一句足够长了。';
const pageText = '$passage第二句是更多内容。';

Map<String, dynamic> evidence(
  String id,
  String object, {
  int start = 0,
  int end = 8,
  String quote = passage,
  String kind = 'exact_text',
  Map<String, dynamic> anchor = const {},
}) => {
  'id': id,
  'source_id': 'object-$object',
  'kind': kind,
  'status': 'verified',
  'label': 'Card $object',
  'anchor': {
    'id': 'object-$object',
    'canvasId': 'lec:fixture',
    'objectId': object,
    'kind': 'text',
    'start': start,
    'end': end,
    'quote': quote,
    ...anchor,
  },
};

StudyDocument canvas() => StudyDocument()
  ..camera = Offset.zero
  ..zoom = 1
  ..cards.addAll([
    StudyCard(
      id: 'text',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(100, 150, 300, 200),
      title: '讲义',
      text: pageText,
    ),
    StudyCard(
      id: 'far',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(2600, 1800, 300, 200),
      title: '远处',
      text: 'Far away text.',
    ),
    StudyCard(
      id: 'chat',
      type: 'conversation',
      layer: 'main',
      rect: const Rect.fromLTWH(500, 600, 300, 200),
      title: '对话 1',
      conversationId: 'chat',
    ),
  ]);

/// Opens the canvas with a saved conversation already on stage.
Future<GlobalKey<StudyCanvasState>> openWith(
  WidgetTester t,
  List<Map> turns, {
  fixture.FixtureApi? api,
  StudyDocument? doc,
  fixture.FixturePlayer? player,
}) async {
  final a = api ?? fixture.FixtureApi((doc ?? canvas()).json());
  a.conversations['chat'] = {
    'version': 1,
    'revision': 1,
    'id': 'chat',
    'draft': '',
    'query': {'objects': [], 'selection': {}, 'include_video': false},
    'turns': turns,
  };
  final key = await fixture.open(t, a, player: player);
  await t.tap(find.byKey(const ValueKey('study-ai-tab')));
  await t.pumpAndSettle();
  return key;
}

Finder marks() =>
    find.byType(CanvasCitationMark);
