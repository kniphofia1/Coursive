import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'package:coursive/core/api.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_canvas_surface.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'support/study_canvas.dart' show FixtureApi;

class RestartedDeskApi extends FixtureApi {
  RestartedDeskApi(super.doc);
  int lookups = 0;

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path.startsWith('/agent/desk/runs/')) {
      lookups++;
      throw ApiError(404, '这次整理已结束');
    }
    return super.get(path, query);
  }

  @override
  Future<dynamic> delete(String path) async => {};
}

class LostDeskReceiptApi extends RestartedDeskApi {
  LostDeskReceiptApi(super.doc);
  int starts = 0;
  int releases = 0;
  @override
  Future<dynamic> post(String path, [Object? body, Duration? timeout]) async {
    if (path.endsWith('/sessions')) return {'task': 'desk-task', 'key': 'test'};
    if (path == '/agent/desk/runs') {
      starts++;
      throw TimeoutException('response lost');
    }
    return super.post(path, body, timeout);
  }

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path.startsWith('/agent/desk/runs/') && lookups > 0) {
      return {'state': 'running'};
    }
    return super.get(path, query);
  }

  @override
  Future<dynamic> delete(String path) async {
    releases++;
    return {};
  }
}

class _GrantApi extends FixtureApi {
  _GrantApi(super.doc);
  String? revoked;
  @override
  Future<dynamic> delete(String path) async {
    revoked = path;
    return {'revoked': true};
  }
}

void main() {
  testWidgets('the canvas menu revokes the selected external session', (t) async {
    SharedPreferences.setMockInitialValues({});
    const id = '0123456789abcdef0123456789abcdef';
    final api = _GrantApi(StudyDocument().json());
    api.responses['/api/canvases/$id/document'] = api.doc;
    api.responses['/api/desk/notebook/$id/drafts'] = [];
    api.responses['/api/desk-bridge/sessions'] = [
      {'caller': 'MCP · fixture', 'id': 'external-fixture'},
    ];
    final prefs = await UiPrefs.load();
    t.view.physicalSize = const Size(1000, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              api: api,
              id: id,
              name: '验收',
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('画布菜单'));
    await t.pumpAndSettle();
    await t.tap(find.text('外部助手授权'));
    await t.pumpAndSettle();
    expect(find.text('MCP · fixture'), findsOneWidget);
    await t.tap(find.text('撤销授权'));
    await t.pumpAndSettle();
    expect(api.revoked, '/api/desk-bridge/sessions/external-fixture');
    await t.pumpWidget(const SizedBox());
    await api.syncEvents.close();
  });
  testWidgets('a card lights up while a desk assistant reads it', (t) async {
    SharedPreferences.setMockInitialValues({});
    const id = '0123456789abcdef0123456789abcdef';
    final doc = StudyDocument()..zoom = 1;
    doc.cards.add(
      StudyCard(
        id: 'card',
        type: 'text',
        layer: 'main',
        title: '页表',
        text: '页表',
        rect: const Rect.fromLTWH(200, 200, 320, 200),
      ),
    );
    final api = FixtureApi(doc.json());
    api.responses['/api/canvases/$id/document'] = api.doc;
    api.responses['/api/desk/notebook/$id/drafts'] = [];
    final prefs = await UiPrefs.load();
    t.view.physicalSize = const Size(1000, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              api: api,
              id: id,
              name: '验收',
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    void read(String kindId, String card) => api.syncEvents.add({
      'type': 'desk_reading',
      'data': {'kind': 'notebook', 'id': kindId, 'card': card, 'origin': 'external'},
    });
    read('f' * 32, 'card');
    read(id, 'missing');
    await t.pump();
    expect(find.text('外部助手正在读'), findsNothing);
    read(id, 'card');
    await t.pump();
    expect(find.text('外部助手正在读'), findsOneWidget);
    await t.pump(const Duration(seconds: 7));
    expect(find.text('外部助手正在读'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await api.syncEvents.close();
  });
  testWidgets('the organizing dialog lists decided drafts with their outcome', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = FixtureApi(StudyDocument().json());
    const id = '0123456789abcdef0123456789abcdef';
    final at = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 120;
    api.responses['/api/canvases/$id/document'] = api.doc;
    api.responses['/api/desk/notebook/$id/drafts'] = [
      {
        'id': 'a' * 32,
        'title': '按章节排好',
        'origin': 'built_in',
        'operations': [],
        'decision': {'id': 'a' * 32, 'state': 'accepted', 'at': at},
      },
      {
        'id': 'b' * 32,
        'title': '连上相关卡片',
        'origin': 'external',
        'operations': [],
        'decision': {
          'id': 'b' * 32,
          'state': 'undone',
          'retained': ['card'],
          'at': at,
        },
      },
    ];
    final prefs = await UiPrefs.load();
    t.view.physicalSize = const Size(1000, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: Scaffold(
          body: StudyCanvasSurface(
            prefs: prefs,
            child: StudyCanvas.notebook(
              api: api,
              id: id,
              name: '验收',
              onBack: () {},
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('画布菜单'));
    await t.pumpAndSettle();
    await t.tap(find.text('整理当前画布'));
    await t.pumpAndSettle();
    expect(find.text('小 C · 已应用 · 2 分钟前'), findsOneWidget);
    expect(find.text('外部助手 · 已撤销，保留 1 项后续修改 · 2 分钟前'), findsOneWidget);
    final undone = t.widget<ListTile>(
      find.ancestor(of: find.text('连上相关卡片'), matching: find.byType(ListTile)),
    );
    expect(undone.enabled, isFalse);
    expect(find.text('撤销'), findsOneWidget);
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    await t.pumpWidget(const SizedBox());
    await api.syncEvents.close();
  });
  testWidgets(
    'in-app organizing always uses little C regardless of a previously chosen assistant',
    (t) async {
      SharedPreferences.setMockInitialValues({
        'desk.preferred-assistant': 'offline-fixture',
      });
      final api = FixtureApi(StudyDocument().json());
      const id = '0123456789abcdef0123456789abcdef';
      api.responses['/api/canvases/$id/document'] = api.doc;
      api.responses['/api/desk/notebook/$id/drafts'] = [];
      final prefs = await UiPrefs.load();
      t.view.physicalSize = const Size(1000, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
          home: Scaffold(
            body: StudyCanvasSurface(
              prefs: prefs,
              child: StudyCanvas.notebook(
                api: api,
                id: id,
                name: '验收',
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      await t.tap(find.text('整理当前画布'));
      await t.pumpAndSettle();
      expect(find.byTooltip('选择助手'), findsNothing);
      expect(find.text('本机 Codex'), findsNothing);
      final field = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await t.enterText(field, '按章节整理');
      await t.pump();
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, '生成草稿'))
            .onPressed,
        isNotNull,
      );
      await t.tap(find.text('关闭'));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );
  testWidgets(
    'after losing a host task the original instruction survives and is not resubmitted',
    (t) async {
      const id = '0123456789abcdef0123456789abcdef';
      const key = 'desk-task:/api/desk/notebook/$id';
      const prompt = '把三张例题卡放到讲义旁';
      SharedPreferences.setMockInitialValues({
        key: jsonEncode({'task': 'old-task', 'prompt': prompt}),
      });
      final api = RestartedDeskApi(StudyDocument().json());
      api.responses['/api/canvases/$id/document'] = api.doc;
      api.responses['/api/desk/notebook/$id/drafts'] = [];
      final prefs = await UiPrefs.load();
      t.view.physicalSize = const Size(1000, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
          home: Scaffold(
            body: StudyCanvasSurface(
              prefs: prefs,
              child: StudyCanvas.notebook(
                api: api,
                id: id,
                name: '验收',
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(api.lookups, 1);
      final storage = await SharedPreferences.getInstance();
      expect(jsonDecode(storage.getString(key)!), {'prompt': prompt});
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      await t.tap(find.text('整理当前画布'));
      await t.pumpAndSettle();
      final input = t.widget<TextField>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
      );
      expect(input.controller!.text, prompt);
      await t.tap(find.text('关闭'));
      await t.pumpAndSettle();
      expect(storage.containsKey(key), false);
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );
  testWidgets(
    'a lost start response keeps the grant and polls the original task',
    (t) async {
      const id = '0123456789abcdef0123456789abcdef';
      const key = 'desk-task:/api/desk/notebook/$id';
      SharedPreferences.setMockInitialValues({});
      final api = LostDeskReceiptApi(StudyDocument().json());
      api.responses['/api/canvases/$id/document'] = api.doc;
      api.responses['/api/desk/notebook/$id/drafts'] = [];
      final prefs = await UiPrefs.load();
      t.view.physicalSize = const Size(1000, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
          home: Scaffold(
            body: StudyCanvasSurface(
              prefs: prefs,
              child: StudyCanvas.notebook(
                api: api,
                id: id,
                name: '验收',
                onBack: () {},
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('画布菜单'));
      await t.pumpAndSettle();
      await t.tap(find.text('整理当前画布'));
      await t.pumpAndSettle();
      await t.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '整理例题',
      );
      await t.pump();
      await t.tap(find.text('生成草稿'));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      expect(api.starts, 1);
      expect(api.lookups, 1);
      expect(api.releases, 0);
      final storage = await SharedPreferences.getInstance();
      expect(jsonDecode(storage.getString(key)!)['task'], 'desk-task');
      expect(find.byType(AlertDialog), findsNothing);
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );
}
