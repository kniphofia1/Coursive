import 'dart:async';

import 'package:coursive/core/api.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'study_canvas.dart' as fixture;
import 'study_citations.dart' as citations;

class DrawerApi extends fixture.FixtureApi {
  DrawerApi(super.doc);
  final signals = <Map>[], reads = <String>[], proposals = <Map>[];
  final actions = <String>[];
  Completer<Map>? pending;
  Completer<List<String>>? restoring;
  @override
  Future<List<String>> canvasSessions(String id) =>
      restoring?.future ?? super.canvasSessions(id);

  String answer = '页表记录虚拟页与物理页框的对应关系。';
  String? keepIntent;
  List<Map> evidence = [];
  Map<String, dynamic> starting = {}, finished = {};
  bool reject = false;
  Future<Map> Function(Map body)? quizUndo;
  int? fileError;
  int? verifiedEnd;
  String pageText = citations.pageText;
  int pageReads = 0;
  @override
  Future<Map> verifyMaterialPassage(
    String id,
    String path, {
    required int offset,
    required int end,
    required String fingerprint,
  }) async {
    verifiedEnd = end;
    if (fileError != null) throw ApiError(fileError!, 'fixture');
    return {
      'offset': offset,
      'end': end,
      'fingerprint': fingerprint,
      'text': 'verified preview',
    };
  }

  @override
  Future<dynamic> studyPDFPage(String id, String source, int page) async {
    pageReads++;
    return {
      'file': 'page-$page.png',
      'width': 600,
      'height': 800,
      'count': 2,
      'text': pageText,
      'boxes': [],
    };
  }

  @override
  Future<Map> listCanvasFolder(
    String id, [
    String path = '',
    String query = '',
  ]) async {
    reads.add(query);
    return {
      'items': [
        {'path': '讲义/虚拟内存.md', 'directory': false},
      ],
    };
  }

  @override
  Future<dynamic> startCanvasRun(Map<String, dynamic> value) async {
    if (reject) throw StateError('queue full');
    request = value;
    expect(
      conversations[value['conversation_id']]!['turns'].last['id'],
      value['turn_id'],
    );
    return {'id': 'job', 'state': 'running', ...starting};
  }

  @override
  Future<dynamic> canvasRun(String id) async =>
      pending?.future ??
      Future.value({
        'id': id,
        'state': 'done',
        'answer': answer,
        if (keepIntent != null) 'keep_intent': keepIntent,
        'schema_version': 2,
        'evidence': evidence,
        ...finished,
      });
  @override
  Future<Map> canvasSignal(String id, Map<String, dynamic> event) async {
    signals.add(event);
    return {'id': 'receipt', 'state': 'queued'};
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path.endsWith('/drafts')) return proposals;
    return super.get(path, query);
  }

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path.endsWith('/workspace-quiz/undo')) return quizUndo!(body as Map);
    if (path.contains('/drafts/')) {
      final id = path.split('/drafts/').last.split('/').first;
      if (path.endsWith(id)) {
        proposals.add({
          ...body as Map,
          'id': id,
          'origin': 'built_in',
          'decision': {'state': 'pending'},
        });
      } else {
        final action = path.split('/').last;
        actions.add(action);
        proposals.single['decision'] = {'state': action};
      }
      return {'task': id, 'retained': []};
    }
    return super.post(path, body, timeout);
  }
}

Finder byKey(String k) => find.byKey(ValueKey(k));
Future<void> show(WidgetTester t) async {
  await t.tap(byKey('drawer-capsule'));
  await t.pumpAndSettle();
}

Future<void> query(WidgetTester t, String question) async {
  await t.enterText(byKey('drawer-input'), question);
  await t.pump();
  await t.tap(find.byTooltip('发送问题'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await t.pump();
}

Future<void> addFile(WidgetTester t) async {
  await t.enterText(byKey('drawer-input'), '@虚拟');
  await t.pump(const Duration(milliseconds: 200));
  await t.pump();
  await t.tap(find.text('讲义/虚拟内存.md'));
  await t.pump();
}

StudyDocument board() => StudyDocument()
  ..camera = Offset.zero
  ..zoom = 1
  ..cards.add(
    StudyCard(
      id: 'notes',
      type: 'text',
      layer: 'main',
      rect: const Rect.fromLTWH(150, 185, 420, 220),
      title: '操作系统 · 虚拟内存',
      text: '虚拟页由页表映射到物理页框。',
    ),
  );
