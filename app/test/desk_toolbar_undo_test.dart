import 'dart:io';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/desk_capture.dart';
import 'support/study_canvas.dart' as fixture;
import 'support/toasts.dart';

class _Api extends fixture.FixtureApi {
  _Api() : super({...StudyDocument().json(), 'base_hash': 'before'});
  final actions = <String>[];
  bool refuseUndo = false;
  final draft = <String, dynamic>{
    'id': 'batch',
    'origin': 'external',
    'title': '讲义',
    'decision': {'state': 'pending'},
    'operations': [
      {
        'op': 'add',
        'id': 'handout',
        'layer': 'main',
        'format': 'markdown',
        'title': '本周讲义',
        'text': '# 第一讲\n\n复习本周资料。',
        'x': 360,
        'y': 290,
      },
    ],
  };
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path.endsWith('/drafts')) return [draft];
    if (path.endsWith('/folder-undo')) return [];
    return super.get(path, query);
  }

  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path.contains('/drafts/batch/')) {
      final action = path.split('/').last;
      actions.add(action);
      draft['decision'] = {'state': action};
      doc = {
        ...doc,
        'base_hash': action,
        'revision': (doc['revision'] as int) + 1,
        'objects': [
          if (action == 'accepted')
            {
              ...(draft['operations'] as List).first as Map,
              'type': 'text',
              'w': 480,
              'h': 280,
            },
        ],
      };
      return {'retained': []};
    }
    if (path == '/api/desk-actions/folder/undo') {
      actions.add('folder');
      if (refuseUndo) throw StateError('receipt unavailable');
      return {'undone': true, 'changes': []};
    }
    return super.post(path, body, timeout);
  }
}

void main() {
  testWidgets('a failed receipt leaves earlier ink reachable by Cmd+Z', (
    t,
  ) async {
    final api = _Api()..refuseUndo = true;
    api.responses['${api.canvasPath('fixture')}/document'] = api.doc;
    final key = await fixture.open(t, api, notebook: true);
    final doc = key.currentState!.document!;
    doc.addStroke(
      StudyStroke(
        id: 'ink',
        layer: 'main',
        color: 0xff000000,
        width: 2,
        points: const [
          InkPoint(Offset(30, 30), .5),
          InkPoint(Offset(80, 80), .5),
        ],
      ),
    );
    api.syncEvents.add({
      'type': 'desk_folder_receipt',
      'data': {
        'canvas_id': 'fixture',
        'request_id': 'folder',
        'created_at': DateTime.now().microsecondsSinceEpoch,
      },
    });
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('撤销').first);
    await t.pumpAndSettle();
    expect(find.textContaining('receipt unavailable'), findsNothing);
    expect(find.textContaining('未能撤销此次操作'), findsOneWidget);
    expect(doc.strokes, hasLength(1));
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await t.pumpAndSettle();
    expect(doc.strokes, isEmpty);
    expect(api.actions, ['folder']);
    await fixture.close(t);
  });
  testWidgets('accept, import, and undo both receipts in toolbar order', (
    t,
  ) async {
    final api = _Api();
    final boundary = GlobalKey();
    await loadDeskCaptureFonts(t);
    final key = await fixture.open(t, api, capture: boundary);
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final beforeAccept = key.currentState!.document!;
    await t.tap(find.text('全部接受'));
    expect(beforeAccept.strokes, isEmpty);
    await t.pumpAndSettle();
    expect(
      key.currentState!.document!.cards.map((c) => c.id),
      contains('handout'),
    );
    expect(toastText, findsNothing);
    if (Platform.environment.containsKey('COURSIVE_UNDO_CAPTURE')) {
      await captureDeskWidget(t, boundary, 'COURSIVE_UNDO_CAPTURE');
    }
    final event = {
      'type': 'desk_folder_receipt',
      'data': {
        'canvas_id': 'lec:fixture',
        'request_id': 'folder',
        'created_at': DateTime.now().microsecondsSinceEpoch,
      },
    };
    api.syncEvents.add(event);
    api.syncEvents.add(event);
    await t.pumpAndSettle();
    expect(find.byType(MaterialBanner), findsNothing);
    expect(toastAction, findsNothing);
    final undo = find.byTooltip('撤销');
    key.currentState!.document!.addStroke(
      StudyStroke(
        id: 'latest-ink',
        layer: 'main',
        color: 0xff000000,
        width: 2,
        points: const [
          InkPoint(Offset(50, 70), .5),
          InkPoint(Offset(90, 80), .5),
        ],
      ),
    );
    await t.pumpAndSettle();
    await t.tap(undo.first);
    await t.pumpAndSettle();
    expect(key.currentState!.document!.strokes, isEmpty);
    expect(api.actions, ['accepted']);
    await t.tap(undo.first);
    await t.pumpAndSettle();
    expect(api.actions, ['accepted', 'folder']);
    await t.tap(undo.first);
    await t.pumpAndSettle();
    expect(api.actions, ['accepted', 'folder', 'undone']);
    expect(
      key.currentState!.document!.cards.where((c) => c.id == 'handout'),
      isEmpty,
    );
    expect(toastAction, findsNothing);
    await fixture.close(t);
  });
}
