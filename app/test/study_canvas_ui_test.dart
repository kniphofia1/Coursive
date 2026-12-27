// Protocol fixtures verify widgets, not real model inference.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/schedule/schedule_store.dart';

import 'package:coursive/core/models.dart' hide Source;
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:coursive/theme/glass.dart';
import 'package:coursive/widgets/timestamp_links.dart';
import 'package:coursive/widgets/md_reader.dart';

import 'support/study_canvas.dart';
import 'support/toasts.dart';

class DropFixtureApi extends FixtureApi {
  DropFixtureApi(super.doc);
  final imports = <String>[];

  @override
  Future<dynamic> importStudyAsset(
    String id,
    String name,
    Stream<List<int>> data,
    int length,
  ) async {
    expectSync((await data.single).length, length);
    imports.add(name);
    return {
      'objects': [
        StudyCard(
          id: 'dropped-${imports.length}',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(0, 0, 200, 320),
          title: name,
        ).json(),
      ],
    };
  }
}

class CountingStroke extends StudyStroke {
  CountingStroke(String id)
    : super(
        id: id,
        layer: 'main',
        points: const [
          InkPoint(Offset(100, 100), .5),
          InkPoint(Offset(110, 110), .5),
        ],
        color: 0xff000000,
        width: 3,
      );
  int paints = 0;
  @override
  void recordInk(Canvas canvas, {bool dark = false}) {
    paints++;
    super.recordInk(canvas, dark: dark);
  }
}

void main() {
  testWidgets('card ports save the chosen relationship and undo it', (t) async {
    final doc = StudyDocument()
      ..cards.addAll([
        StudyCard(
          id: 'source',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(265, 410, 240, 150),
          title: '源材料',
        ),
        StudyCard(
          id: 'target',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(720, 410, 240, 150),
          title: '目标材料',
        )..rotation = .27,
      ]);
    final api = FixtureApi(doc.json());
    final key = await open(t, api);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    await t.tap(find.text('源材料'));
    await t.pumpAndSettle();
    final ports = {
      for (final edge in StudyCardEdge.values)
        edge: find.byKey(ValueKey('study-card-link-${edge.name}')),
    };
    for (final port in ports.values) {
      expect(port.hitTestable(), findsOneWidget);
    }
    final top = t.getCenter(ports[StudyCardEdge.top]!);
    final rotation = t.getCenter(
      find.byKey(const ValueKey('study-rotation-handle')),
    );
    expect(rotation.dy, lessThan(top.dy - 30));
    final right = t.getCenter(ports[StudyCardEdge.right]!);
    final current = key.currentState!.document!;
    final source = StudyCardTransform(
      current.cards.firstWhere((c) => c.id == 'source'),
    );
    final target = StudyCardTransform(
      current.cards.firstWhere((c) => c.id == 'target'),
    );
    final drop =
        right +
        (target.edgeCenter(StudyCardEdge.left) -
                source.edgeCenter(StudyCardEdge.right)) *
            current.zoom;
    final drag = await t.startGesture(right);
    await drag.moveTo(drop);
    await t.pump();
    expect(api.doc['connections'], isEmpty);
    await drag.up();
    await t.pumpAndSettle();
    final link = StudyDocument.fromJson(api.doc).connections.single;
    expect((link.from, link.fromEdge), ('source', StudyCardEdge.right));
    expect((link.to, link.toEdge), ('target', StudyCardEdge.left));
    final pending = await t.startGesture(
      t.getCenter(ports[StudyCardEdge.top]!),
    );
    await pending.moveBy(const Offset(0, -140));
    await pending.cancel();
    await t.pumpAndSettle();
    expect(api.doc['connections'], hasLength(1));
    await t.tap(find.byTooltip('撤销'));
    await t.pumpAndSettle();
    expect(current.connections, isEmpty);
    expect(await key.currentState!.flush(), isTrue);
    expect(api.doc['connections'], isEmpty);
    await t.tap(find.byTooltip('重做'));
    await t.pumpAndSettle();
    expect(await key.currentState!.flush(), isTrue);
    expect(
      StudyDocument.fromJson(api.doc).connections.single.toEdge,
      StudyCardEdge.left,
    );
  });

  testWidgets('tap a canvas relationship to edit its saved label in place', (
    t,
  ) async {
    final doc = StudyDocument()
      ..cards.addAll([
        StudyCard(
          id: 'a',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(265, 410, 240, 150),
          title: '讲义',
        ),
        StudyCard(
          id: 'b',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(720, 410, 240, 150),
          title: '例题',
        ),
      ])
      ..connections.add(
        StudyConnection(
          'edge',
          'a',
          'b',
          '旧说明',
          fromEdge: StudyCardEdge.right,
          toEdge: StudyCardEdge.left,
        ),
      );
    final api = FixtureApi(doc.json());
    final key = await open(t, api);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    Offset midpoint() => origin + d.camera + const Offset(612, 485) * d.zoom;
    double hoverWidth() {
      final layer = t.widget<CustomPaint>(
        find.byKey(const ValueKey('study-connection-hover')),
      );
      final canvas = TestRecordingCanvas();
      layer.painter!.paint(canvas, const Size(1600, 1100));
      final path = canvas.invocations
          .where((call) => call.invocation.memberName == #drawPath)
          .firstOrNull;
      return path == null
          ? 0
          : (path.invocation.positionalArguments.last as Paint).strokeWidth *
                d.zoom;
    }

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: midpoint() - const Offset(0, 40));
    await mouse.moveTo(midpoint());
    await t.pump();
    await t.pump(const Duration(milliseconds: 30));
    final entering = hoverWidth();
    expect(entering, greaterThan(1.8));
    await t.pump(const Duration(milliseconds: 100));
    expect(hoverWidth(), greaterThan(entering));
    expect(find.byTooltip('关系说明'), findsNothing);
    await mouse.moveTo(midpoint() + const Offset(0, 42));
    await t.pump();
    await t.pump(const Duration(milliseconds: 30));
    expect(hoverWidth(), inExclusiveRange(1.8, 3.3));
    await t.pumpAndSettle();
    expect(hoverWidth(), 0);
    await mouse.removePointer();
    await t.dragFrom(midpoint(), const Offset(35, 30));
    await t.pumpAndSettle();
    expect(find.text('关系说明'), findsNothing);
    await t.tapAt(midpoint() + const Offset(0, 24));
    await t.pumpAndSettle();
    expect(find.text('关系说明'), findsNothing);
    await t.tapAt(midpoint() + const Offset(0, 5));
    await t.pumpAndSettle();
    final field = find.widgetWithText(TextField, '关系说明');
    expect(field, findsNothing);
    await t.tap(find.byTooltip('关系说明'));
    await t.pumpAndSettle();
    expect(field, findsOneWidget);
    await t.enterText(field, '这道例题用到了讲义里的定义');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(await key.currentState!.flush(), isTrue);
    expect(
      StudyDocument.fromJson(api.doc).connections.single.label,
      '这道例题用到了讲义里的定义',
    );
    await t.tapAt(midpoint());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('关系说明'));
    await t.pumpAndSettle();
    await t.enterText(field, '放弃这次修改');
    await t.tapAt(midpoint() - const Offset(0, 130));
    await t.pumpAndSettle();
    expect(field, findsNothing);
    expect(d.connections.single.label, '这道例题用到了讲义里的定义');
    await t.tap(find.byTooltip('撤销'));
    await t.pumpAndSettle();
    expect(d.connections.single.label, '旧说明');
    await t.tapAt(midpoint());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('颜色'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('connection-color-4291786547')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('方向'));
    await t.pumpAndSettle();
    await t.tap(find.text('双向'));
    await t.pumpAndSettle();
    expect(await key.currentState!.flush(), isTrue);
    final styled = StudyDocument.fromJson(api.doc).connections.single;
    expect(styled.direction, 'both');
    expect(styled.color, 0xffcf7733);
    await t.tap(find.byTooltip('移除关联'));
    await t.pumpAndSettle();
    expect(d.connections, isEmpty);
    await t.tap(find.byTooltip('撤销'));
    await t.pumpAndSettle();
    expect(d.connections.single.direction, 'both');
  });

  testWidgets('only a visible endpoint grip can reconnect a relationship', (
    t,
  ) async {
    final doc = StudyDocument()
      ..cards.addAll([
        StudyCard(
          id: 'a',
          type: 'text',
          layer: 'main',
          title: '原起点',
          rect: const Rect.fromLTWH(265, 410, 240, 150),
        ),
        StudyCard(
          id: 'b',
          type: 'text',
          layer: 'main',
          title: '原终点',
          rect: const Rect.fromLTWH(720, 410, 240, 150),
        ),
        StudyCard(
          id: 'c',
          type: 'text',
          layer: 'main',
          title: '新卡片',
          rect: const Rect.fromLTWH(490, 650, 240, 130),
        ),
      ])
      ..connections.add(
        StudyConnection(
          'edge',
          'a',
          'b',
          '保留说明',
          color: 0xff458669,
          direction: 'both',
          showLabel: true,
        ),
      );
    final api = FixtureApi(doc.json());
    final key = await open(t, api);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    final d = key.currentState!.document!;
    final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
    Offset screen(Offset point) => origin + d.camera + point * d.zoom;
    final preview = find.byKey(const ValueKey('study-card-link-preview'));
    const firstHalf = Offset(552, 485), secondHalf = Offset(675, 485);
    const drop = Offset(610, 650);

    Future<Offset> endpoint(String side) async {
      final grip = find.byKey(ValueKey('canvas-reconnect-$side'));
      if (grip.evaluate().isEmpty) {
        await t.tapAt(screen(firstHalf));
        await t.pumpAndSettle();
      }
      expect(grip, findsOneWidget);
      return t.getCenter(grip);
    }

    final body = await t.startGesture(screen(firstHalf), kind: PointerDeviceKind.mouse);
    await body.moveTo(screen(drop));
    await t.pump();
    expect(preview, findsNothing);
    await body.up();
    await t.pumpAndSettle();
    expect(d.connections.single.from, 'a');
    expect(d.canUndo, isFalse);
    final initialZoom = d.zoom;
    final firstTouch = await t.startGesture(await endpoint('from'));
    await firstTouch.moveBy(const Offset(0, 24));
    await t.pump();
    expect(preview, findsOneWidget);
    final secondTouch = await t.startGesture(screen(const Offset(647, 584)));
    await secondTouch.moveBy(const Offset(24, 30));
    await t.pump();
    expect(preview, findsNothing);
    expect(d.zoom, greaterThan(initialZoom));
    await secondTouch.up();
    await firstTouch.up();
    await t.pumpAndSettle();
    expect(d.connections.single.from, 'a');
    expect(d.canUndo, isFalse);
    final camera = (d.camera, d.zoom);

    final mouse = await t.startGesture(
      await endpoint('from'),
      kind: PointerDeviceKind.mouse,
    );
    // Crossing the midpoint during the drag keeps the endpoint chosen at down.
    await mouse.moveTo(screen(secondHalf));
    await mouse.moveTo(screen(drop));
    await t.pump();
    expect(preview, findsOneWidget);
    final previewCanvas = TestRecordingCanvas();
    t
        .widget<CustomPaint>(preview)
        .painter!
        .paint(previewCanvas, t.getSize(preview));
    final stroke = previewCanvas.invocations.firstWhere(
      (call) => call.invocation.memberName == #drawPath,
    );
    final curve = (stroke.invocation.positionalArguments.first as Path)
        .computeMetrics()
        .single;
    final fixed = screen(const Offset(720, 485)) - t.getTopLeft(preview);
    expect(
      (curve.getTangentForOffset(curve.length)!.position - fixed).distance,
      lessThan(0.01),
    );
    expect((d.camera, d.zoom), camera);
    expect(d.connections.single.from, 'a');
    await mouse.up();
    await t.pumpAndSettle();
    expect(preview, findsNothing);
    expect(await key.currentState!.flush(), isTrue);
    final saved = StudyDocument.fromJson(api.doc).connections.single;
    expect((saved.from, saved.fromEdge), ('c', StudyCardEdge.top));
    expect((saved.to, saved.toEdge), ('b', StudyCardEdge.left));
    expect(
      (saved.id, saved.label, saved.color, saved.direction, saved.showLabel),
      ('edge', '保留说明', 0xff458669, 'both', true),
    );

    await t.tap(find.byTooltip('撤销'));
    await t.pumpAndSettle();
    expect((d.connections.single.from, d.connections.single.to), ('a', 'b'));
    expect(d.connections.single.fromEdge, isNull);
    expect(d.connections.single.toEdge, isNull);
    expect(d.canUndo, isFalse);

    final cancelled = await t.startGesture(await endpoint('to'));
    await cancelled.moveTo(screen(drop));
    await cancelled.cancel();
    await t.pumpAndSettle();
    expect(preview, findsNothing);
    expect(d.connections.single.to, 'b');
    expect(d.canUndo, isFalse);

    final invalid = await t.startGesture(await endpoint('to'));
    await invalid.moveTo(screen(const Offset(610, 580)));
    await invalid.up();
    await t.pumpAndSettle();
    expect(d.connections.single.to, 'b');
    expect(d.canUndo, isFalse);
    expect((d.camera, d.zoom), camera);

    final finger = await t.startGesture(await endpoint('to'));
    await finger.moveTo(screen(drop));
    await finger.up();
    await t.pumpAndSettle();
    expect(
      (d.connections.single.from, d.connections.single.fromEdge),
      ('a', StudyCardEdge.right),
    );
    expect(
      (d.connections.single.to, d.connections.single.toEdge),
      ('c', StudyCardEdge.top),
    );
    expect((d.camera, d.zoom), camera);

    final blank = await t.startGesture(screen(const Offset(610, 330)));
    await blank.moveBy(const Offset(40, 20));
    await blank.up();
    await t.pumpAndSettle();
    expect(d.camera, camera.$1 + const Offset(40, 20));
  });

  testWidgets('legacy opt-out does not disable snap on the rotation handle', (
    t,
  ) async {
    SharedPreferences.setMockInitialValues({
      'study.notein-layout.v2': '{"angle_snapping":false}',
    });
    final doc = StudyDocument()
      ..cards.add(
        StudyCard(
          id: 'rotate-card',
          type: 'text',
          layer: 'main',
          title: '旋转测试',
          rect: const Rect.fromLTWH(300, 400, 240, 160),
        ),
      );
    final key = await open(t, FixtureApi(doc.json()), resetPreferences: false);
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    await t.tap(find.text('旋转测试'));
    await t.pumpAndSettle();
    final top = t.getCenter(find.byKey(const ValueKey('study-card-link-top')));
    final bottom = t.getCenter(
      find.byKey(const ValueKey('study-card-link-bottom')),
    );
    final pivot = (top + bottom) / 2;
    final grip = t.getCenter(
      find.byKey(const ValueKey('study-rotation-handle')),
    );
    final drag = await t.startGesture(grip, kind: PointerDeviceKind.mouse);
    final v = grip - pivot;
    final card = key.currentState!.document!.cards.singleWhere(
      (c) => c.id == 'rotate-card',
    );
    await drag.moveTo(pivot + Offset(-v.dy * .25, v.dy));
    await t.pump();
    final rotatedTop = t.getCenter(
      find.byKey(const ValueKey('study-card-link-top')),
    );
    expect(
      (rotatedTop - pivot).direction - (top - pivot).direction,
      greaterThan(.2),
    );
    expect(card.rotation, 0);
    await drag.moveTo(pivot + Offset(-v.dy * .05, v.dy));
    await drag.up();
    await t.pumpAndSettle();
    expect(card.rotation, 0);
    final repeat = await t.startGesture(grip, kind: PointerDeviceKind.mouse);
    await repeat.moveTo(pivot + Offset(-v.dy * .25, v.dy));
    await repeat.up();
    await t.pumpAndSettle();
    expect(card.rotation, greaterThan(.2));
  });

  testWidgets(
    'legacy microphone take shows its date and keeps its stored identity',
    (t) async {
      final time = DateTime(2026, 11, 27, 10, 42);
      final id = '${time.microsecondsSinceEpoch.toRadixString(36)}-7';
      final stored = '${sha256.convert(utf8.encode('lec:fixture/$id'))}.m4a';
      final doc = StudyDocument()
        ..cards.clear()
        ..cards.add(
          StudyCard(
            id: id,
            type: 'video',
            layer: 'main',
            title: stored,
            rect: const Rect.fromLTWH(320, 180, 380, 160),
            collapsed: true,
          ),
        );
      final canvas = await open(t, FixtureApi(doc.json()));
      expect(find.text('录音 2026-11-27 10-42.m4a'), findsOneWidget);
      expect(
        canvas.currentState!.document!.cards
            .singleWhere((c) => c.id == id)
            .title,
        stored,
      );
    },
  );

  testWidgets('the primary recording header supports rename, delete and undo', (
    t,
  ) async {
    final player = FixturePlayer();
    final doc = StudyDocument()
      ..cards.add(
        StudyCard(
          id: 'lecture',
          type: 'lecture',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 120, 450, 280),
          title: '课程视频',
        ),
      );
    final api = FixtureApi(doc.json());
    final canvas = await open(t, api, player: player);
    Future<void> menu() async {
      await t.tap(find.byTooltip('更多').first);
      await t.pumpAndSettle();
    }

    await menu();
    await t.tap(find.text('重命名'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextFormField), '进程与线程');
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(find.text('进程与线程'), findsOneWidget);
    final current = canvas.currentState!.document!;
    expect(
      StudyDocument.fromJson(current.json()).cards.single.headerTitle,
      '进程与线程',
    );
    expect(current.cards.single.title, '课程视频');
    await menu();
    await t.tap(find.text('删除'));
    await t.pumpAndSettle();
    expect(current.cards, isEmpty);
    expect(player.pausedAfterCitation, isTrue);
    await t.tap(find.byTooltip('撤销'));
    await t.pumpAndSettle();
    expect(find.text('进程与线程'), findsOneWidget);
  });

  testWidgets('Expanded Markdown keeps the reader and returns to the canvas', (
    t,
  ) async {
    final doc = StudyDocument()
      ..cards.clear()
      ..cards.add(
        StudyCard(
          id: 'handout',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(100, 100, 620, 520),
          title: '复习讲义.md',
          source: 'study-assets/fixture/source.md',
          text:
              '# 概述\n\n${List.generate(80, (index) => '第 $index 段正文').join('\n\n')}\n\n## 练习\n问题',
        ),
      );

    final key = await open(t, FixtureApi(doc.json()));
    final initialCamera = key.currentState!.document!.camera;
    final reader = find.byKey(const PageStorageKey('study-reader/handout'));
    final scroll = find
        .descendant(of: reader, matching: find.byType(Scrollable))
        .first;
    final scrollState = t.state<ScrollableState>(scroll);

    await t.drag(reader, const Offset(0, -280));
    await t.pumpAndSettle();
    final offset = scrollState.position.pixels;
    expect(offset, greaterThan(0));
    await t.tap(find.byTooltip('展开阅读或播放'));
    await t.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '复习讲义.md'), findsOneWidget);
    expect(find.byType(ReaderToc), findsOneWidget);
    expect(find.byType(MarkdownReader), findsOneWidget);
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pumpAndSettle();
    expect(find.byType(ReaderSearchBar), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    expect(t.state<ScrollableState>(scroll), same(scrollState));
    expect(scrollState.position.pixels, closeTo(offset, 1));
    expect(key.currentState!.document!.camera, initialCamera);
    expect(t.takeException(), isNull);
  });

  for (final primary in [true, false]) {
    testWidgets(
      'Recording card verifies course controls before opening its reader (primary: $primary)',
      (t) async {
        final player = FixturePlayer()
          ..source = Source(label: 'fixture', uri: 'file:///recording.mp4');
        final doc = StudyDocument()
          ..cards.clear()
          ..cards.addAll([
            StudyCard(
              id: 'lecture',
              type: 'lecture',
              layer: 'main',
              rect: const Rect.fromLTWH(40, 120, 450, 280),
              title: '主课堂',
            ),
            StudyCard(
              id: 'copy',
              type: 'video',
              layer: 'main',
              rect: const Rect.fromLTWH(580, 120, 500, 320),
              title: '同节录像',
              sourceLectureId: 'fixture',
              originalPath: primary
                  ? 'lesson/recording.mp4'
                  : 'lesson/extra.mp4',
            ),
          ]);
        final api = FixtureApi(doc.json())
          ..responses['/api/lectures/fixture'] = {
            'assets': [
              {'kind': 'video', 'path': 'lesson/recording.mp4'},
              {'kind': 'video', 'path': 'lesson/extra.mp4'},
              {'kind': 'transcript', 'path': 'lesson/captions.srt'},
            ],
          };
        SharedPreferences.setMockInitialValues({});
        final prefs = await UiPrefs.load();
        addTearDown(prefs.dispose);
        final state = AppState(DaemonService());
        addTearDown(state.dispose);
        final canvas = await open(
          t,
          api,
          player: player,
          wrap: (app) => MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: prefs),
              ChangeNotifierProvider(create: (_) => ScheduleStore(state)),
            ],
            child: app,
          ),
        );
        final camera = canvas.currentState!.document!.camera;
        expect(find.text('字幕 · 资料 · 练习'), findsNothing);
        expect(
          find.byIcon(Icons.bookmark_add_outlined),
          primary ? findsOneWidget : findsNothing,
        );
        final openCard = find.descendant(
          of: find
              .ancestor(of: find.text('同节录像'), matching: find.byType(Row))
              .first,
          matching: find.byTooltip('展开阅读或播放'),
        );
        await t.tap(openCard);
        await t.pumpAndSettle();
        expect(find.widgetWithText(AppBar, '同节录像'), findsOneWidget);
        await t.tap(find.byType(BackButton));
        await t.pumpAndSettle();
        expect(canvas.currentState!.document!.camera, camera);
        expect(find.text('同节录像'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'a canvas recording link pans to the recording and seeks in place',
    (t) async {
      final player = FixturePlayer();
      final doc = StudyDocument()
        ..cards.clear()
        ..cards.addAll([
          StudyCard(
            id: 'lecture',
            type: 'lecture',
            layer: 'main',
            rect: const Rect.fromLTWH(1900, 120, 450, 280),
            title: '课程录像',
          ),
          StudyCard(
            id: 'handout',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(600, 120, 550, 420),
            title: '讲义.md',
            source: 'study-assets/fixture/source.md',
            text: '[课堂录像](coursive://lecture/fixture?t=83)',
          ),
        ]);
      final key = await open(t, FixtureApi(doc.json()), player: player);
      final canvas = key.currentState!;
      final before = canvas.document!.camera;
      await t.tap(find.byType(TimestampChip));
      await t.pumpAndSettle();
      expect(player.seekedMs, 83000);
      expect(player.pausedAfterCitation, isTrue);
      expect(player.requestedPlayback, isNull);
      expect(canvas.document!.camera.dx, lessThan(before.dx));
      expect(find.byType(AppBar), findsNothing);
      final frame = find.byKey(const ValueKey('study-card/lecture'));
      expect(t.getCenter(frame).dx, inInclusiveRange(0, 1600));
      expect(canvas.returnFromSource(), isTrue);
      await t.pumpAndSettle();
      expect(canvas.document!.camera, before);
    },
  );

  testWidgets('A recording citation returns to the expanded handout', (
    t,
  ) async {
    final player = FixturePlayer()
      ..source = Source(label: 'fixture', uri: 'file:///fixture.mp4');
    final doc = StudyDocument()
      ..cards.clear()
      ..cards.addAll([
        StudyCard(
          id: 'lecture',
          type: 'lecture',
          layer: 'main',
          rect: const Rect.fromLTWH(80, 120, 450, 280),
          title: '课程录像',
        ),
        StudyCard(
          id: 'handout',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(600, 120, 550, 420),
          title: '讲义.md',
          source: 'study-assets/fixture/source.md',
          text: '[回听原文](coursive://lecture/fixture?t=83)\n\n讲义正文',
        ),
      ]);

    await open(t, FixtureApi(doc.json()), player: player);
    final openHandout = find.descendant(
      of: find
          .ancestor(of: find.text('讲义.md'), matching: find.byType(Row))
          .first,
      matching: find.byTooltip('展开阅读或播放'),
    );
    await t.tap(openHandout);
    await t.pumpAndSettle();
    final reader = find.byType(MarkdownReader);
    final scroll = find
        .descendant(of: reader, matching: find.byType(Scrollable))
        .first;
    final scrollState = t.state<ScrollableState>(scroll);
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pumpAndSettle();
    final search = find.descendant(
      of: find.byType(ReaderSearchBar),
      matching: find.byType(TextField),
    );
    await t.enterText(search, '正文');
    await t.pumpAndSettle();
    await t.tap(find.byType(TimestampChip));
    await t.pumpAndSettle();
    expect(player.requestedPlayback, 83000);
    expect(find.widgetWithText(AppBar, '课程录像'), findsOneWidget);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '讲义.md'), findsOneWidget);
    expect(t.state<ScrollableState>(scroll), same(scrollState));
    expect(t.widget<TextField>(search).controller!.text, '正文');
    expect(player.pausedAfterCitation, isTrue);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'First-open materials yield to a canvas saved on another device',
    (t) async {
      final recording = StudyCard(
        id: 'lecture',
        type: 'lecture',
        layer: 'main',
        rect: const Rect.fromLTWH(0, 0, 880, 550),
        title: '课程录像',
      );
      final doc = StudyDocument()..cards.add(recording);
      final api = FixtureApi(doc.json());
      final note = {
        'id': 'seed-note',
        'course_id': 'test-course',
        'lecture_id': 'fixture',
        'title': '新的讲义',
        'body': '原文',
      };
      api.responses['/api/notes/seed-note'] = note;
      api.responses['/api/lectures/fixture/courseware'] = [];
      final player = FixturePlayer()..notes = [Note(note)];

      final key = await open(t, api, player: player, seedLessonMaterials: true);
      expect(
        key.currentState!.document!.cards.any(
          (c) => c.documentId == 'seed-note',
        ),
        isTrue,
      );
      final remote = StudyDocument()
        ..revision = 1
        ..baseHash = 'remote'
        ..cards.addAll([
          recording,
          StudyCard(
            id: 'existing',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(950, 30, 350, 220),
            title: '远端已编辑',
          ),
        ]);
      api.doc = remote.json();
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards.map((c) => c.id), [
        'lecture',
        'existing',
      ]);
      expect(api.doc['revision'], 1);
    },
  );

  testWidgets(
    'Dropping mixed files imports recognized and generic materials once',
    (t) async {
      final api = DropFixtureApi(StudyDocument().json());
      final key = await open(t, api);
      final target = t.widget<DropTarget>(find.byType(DropTarget));
      expect(target.enable, isTrue);
      const point = Offset(500, 300);
      target.onDragDone!(
        DropDoneDetails(
          files: [
            for (final name in ['课件.pdf', '复习 讲义.MD', '课堂.mp4', '附件.bin'])
              DropItemFile.fromData(Uint8List.fromList([1]), path: name),
          ],
          localPosition: point,
          globalPosition: point,
        ),
      );
      await t.pumpAndSettle();
      for (var i = 0; i < 12 && api.imports.length < 4; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      final notices = t.widgetList<Text>(toastText).map((v) => v.data).toList();
      expect(api.imports, [
        '课件.pdf',
        '复习 讲义.MD',
        '课堂.mp4',
        '附件.bin',
      ], reason: '$notices');
      expect(
        key.currentState!.document!.cards.map((c) => c.title),
        api.imports,
      );
      expect((api.doc['objects'] as List).length, 4);
    },
  );

  testWidgets(
    'Command V reads Finder only on the active canvas outside text entry',
    (t) async {
      var reads = 0;
      final doc = StudyDocument()
        ..cards.add(
          StudyCard(
            id: 'practice',
            type: 'practice',
            layer: 'main',
            rect: const Rect.fromLTWH(130, 60, 520, 650),
            title: '自测',
            generation: 'fixture-run',
            blocks: [StudyBlock(type: 'exercise', text: '操作系统', answer: '答案')],
          ),
        );
      final key = await open(
        t,
        FixtureApi(doc.json()),
        clipboard: () async {
          reads++;
          return [];
        },
      );
      final platform =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      platform.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? {'text': '正文'} : null,
      );
      addTearDown(
        () => platform.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      Future<void> paste() async {
        await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await t.sendKeyEvent(LogicalKeyboardKey.keyV);
        await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await t.pump();
      }

      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      expect(reads, 0);
      await paste();
      expect(reads, 1);
      final field = find.widgetWithText(TextField, '我的作答');
      await t.tap(field);
      await t.pumpAndSettle();
      await paste();
      expect(reads, 1);
      expect(t.widget<TextField>(field).controller!.text, '正文');
      FocusManager.instance.primaryFocus!.unfocus();
      await t.pumpAndSettle();
      final dialog = showDialog<void>(
        context: key.currentContext!,
        builder: (_) => const AlertDialog(content: TextField(autofocus: true)),
      );
      await t.pumpAndSettle();
      await paste();
      expect(reads, 1);
      expect(
        t
            .widget<EditableText>(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        '正文',
      );
      Navigator.of(key.currentContext!).pop();
      await t.pumpAndSettle();
      await dialog;
      await paste();
      expect(reads, 2);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
    skip: !Platform.isMacOS,
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
  testWidgets(
    'a long new stroke retains already painted history through pen-up and undo',
    (t) async {
      final key = await open(t, FixtureApi(StudyDocument().json()));
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      final doc = key.currentState!.document!;
      final history = List.generate(128, (i) => CountingStroke('test-$i'));
      doc.strokes.addAll(history);
      doc.changed();
      await t.pumpAndSettle();
      int paints() => history.fold(0, (n, s) => n + s.paints);
      final count = paints();
      expect(count, greaterThan(0));
      final pen = await t.startGesture(
        const Offset(420, 360),
        kind: ui.PointerDeviceKind.stylus,
      );
      for (var i = 0; i < 100; i++) {
        await pen.moveTo(Offset(421 + i * 3, i.isEven ? 367 : 360));
        if (i % 8 == 0) await t.pump();
      }
      await pen.up();
      await t.pumpAndSettle();
      expect(doc.strokes.length, greaterThan(129));
      expect(paints(), count);
      doc.undo();
      await t.pump();
      expect(doc.strokes, history);
      await t.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Android pen mode suspends backdrop sampling until browsing resumes',
    (t) async {
      await open(t, FixtureApi(StudyDocument().json()));
      final filters = find.byType(BackdropFilter);
      final drawer = find.descendant(
        of: find.byKey(const ValueKey('drawer-capsule')),
        matching: filters,
      );
      expect(drawer, findsOneWidget);
      expect(filters, findsWidgets);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('drawer-capsule')), findsOneWidget);
      expect(filters, findsNothing);
      await t.tap(find.byKey(const ValueKey('study-tool-select')));
      await t.pumpAndSettle();
      expect(filters, findsWidgets);
      expect(drawer, findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
  testWidgets(
    'video fills the card body and the top shelf button opens materials',
    (t) async {
      final doc = StudyDocument()
        ..camera = const Offset(100, 120)
        ..cards.add(
          StudyCard(
            id: 'lecture',
            type: 'lecture',
            layer: 'main',
            rect: const Rect.fromLTWH(100, 100, 700, 500),
          ),
        );
      const videoKey = ValueKey('test-course-video');
      await open(
        t,
        FixtureApi(doc.json()),
        video: const ColoredBox(key: videoKey, color: Colors.black),
      );
      final video = t.getRect(find.byKey(videoKey));
      final card = t.getRect(find.byKey(const ValueKey('study-card/lecture')));
      expect(video.bottom, closeTo(card.bottom, 1));
      expect(video.top, greaterThan(card.top));
      expect(find.text('字幕 · 资料 · 练习'), findsNothing);
      await t.tap(find.byKey(const ValueKey('study-open-shelf')));
      await t.pumpAndSettle();
      expect(find.text('这节课还没有字幕'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'paper appearance survives reopening without editing the course',
    (t) async {
      final api = FixtureApi(StudyDocument().json());
      final capture = GlobalKey();
      final key = await open(t, api, capture: capture);
      final before = jsonEncode(key.currentState!.document!.json());
      await t.tap(find.byTooltip('纸张背景'));
      await t.pumpAndSettle();
      await t.tap(find.text('空白'));
      await t.tap(find.widgetWithText(ChoiceChip, '米色'));
      await t.tap(find.text('完成'));
      await t.pumpAndSettle();
      expect(jsonEncode(key.currentState!.document!.json()), before);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      await open(t, api, capture: capture, resetPreferences: false);
      final boundary =
          capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = (await t.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
      final pixels = (await t.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      final i = (500 * image.width + 500) * 4;
      expect(
        [pixels.getUint8(i), pixels.getUint8(i + 1), pixels.getUint8(i + 2)],
        [255, 246, 221],
      );
      image.dispose();
      await t.tap(find.byTooltip('纸张背景'));
      await t.pumpAndSettle();
      expect(
        t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '米色')).selected,
        isTrue,
      );
      await t.tap(find.text('方格'));
      await t.tap(find.text('完成'));
      await t.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(
        jsonDecode(prefs.getString('study.notein-layout.v2')!)['paper'],
        'grid',
      );
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );

  testWidgets('edge docking persists without changing course content', (
    t,
  ) async {
    final doc = StudyDocument()
      ..camera = Offset.zero
      ..zoom = 1;
    final api = FixtureApi(doc.json());
    final key = await open(t, api);
    final before = jsonEncode(key.currentState!.document!.json());
    await t.sendEventToBinding(
      PointerScrollEvent(
        position: t.getCenter(
          find.byKey(const ValueKey('study-dock-handle-pens')),
        ),
        scrollDelta: const Offset(0, 80),
      ),
    );
    await t.pumpAndSettle();
    final stage = t.getRect(find.byKey(const ValueKey('study-input')));
    expect(stage.top, 0);
    expect(find.textContaining('拖动卡片标题'), findsNothing);
    final handle = find.byKey(const ValueKey('study-dock-handle-pens'));
    expect(t.widget<SizedBox>(handle).child, isNull);
    final swatch = find.byKey(const ValueKey('study-pen-color-4293284709'));
    expect(
      t.getRect(handle).bottom,
      lessThanOrEqualTo(t.getRect(swatch).top + .01),
    );
    Future<void> dragDock(Offset target) async {
      final start = t.getCenter(handle);
      final gesture = await t.startGesture(start);
      await gesture.moveTo((start + target) / 2);
      await t.pump(const Duration(milliseconds: 32));
      await gesture.moveTo(target);
      await t.pump(const Duration(milliseconds: 32));
      await gesture.up();
      await t.pumpAndSettle();
    }

    // Navigation stays at the top and dragging its background never pans ink.
    final modules = find.byKey(const ValueKey('study-top-navigation'));
    final original = t.getRect(modules);
    final toolbar = find.byKey(const ValueKey('study-top-tools'));
    final tools = t.getRect(toolbar);
    expect(find.byTooltip('手写 / 浏览'), findsNothing);
    expect(find.byTooltip('课程资料'), findsNothing);
    final actions = find.byKey(const ValueKey('study-top-actions'));
    expect(
      t
          .widgetList<Icon>(
            find.descendant(of: actions, matching: find.byType(Icon)),
          )
          .map((icon) => icon.icon),
      [Icons.more_horiz],
    );
    expect(
      find.descendant(
        of: toolbar,
        matching: find.byIcon(Icons.near_me_outlined),
      ),
      findsOneWidget,
    );
    expect(tools.height, 44);
    expect(t.getSize(find.byKey(const ValueKey('study-tool-select'))), const Size.square(44));
    expect(tools.width, lessThan(stage.width * .6));
    expect((tools.center.dx - stage.center.dx).abs(), lessThan(1));
    await t.dragFrom(
      original.topLeft + const Offset(4, 4),
      const Offset(80, 280),
    );
    await t.pumpAndSettle();
    expect(t.getRect(modules), original);
    expect(
      find.byKey(const ValueKey('study-dock-handle-modules')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('study-dock-handle-tools')), findsNothing);

    // Docks keep an 8 px margin from the edge they snap to.
    const margin = 8.0;
    await dragDock(stage.centerLeft);
    expect(
      t.getRect(find.byKey(const ValueKey('study-dock-pens'))).left,
      margin,
    );
    expect(t.getRect(modules), original);
    for (final target in [
      stage.topCenter,
      stage.bottomCenter,
      stage.centerRight,
      stage.centerLeft,
    ]) {
      await dragDock(target);
      final rect = t.getRect(find.byKey(const ValueKey('study-dock-pens')));
      expect(stage.contains(rect.topLeft), isTrue);
      expect(rect.right, lessThanOrEqualTo(stage.right));
      expect(rect.bottom, lessThanOrEqualTo(stage.bottom));
      final error = t.takeException();
      expect(error, isNull, reason: 'docking to $target');
    }
    t.view.physicalSize = const Size(400, 700);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    t.view.physicalSize = const Size(1600, 1100);
    await t.pumpAndSettle();
    expect(jsonEncode(key.currentState!.document!.json()), before);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await open(t, api, resetPreferences: false);
    expect(
      t.getRect(find.byKey(const ValueKey('study-dock-pens'))).left,
      margin,
    );
    await t.pumpWidget(const SizedBox());
    await api.syncEvents.close();
  });

  testWidgets(
    'pen dock unfolds and stays clear of the fixed conversation entry',
    (t) async {
      final api = FixtureApi(StudyDocument().json());
      final key = await open(t, api);
      await t.tap(find.byTooltip('收起笔盒'));
      await t.pumpAndSettle();
      final handle = find.byKey(const ValueKey('study-dock-handle-pens'));
      final drag = await t.startGesture(t.getCenter(handle));
      await drag.moveTo(const Offset(1450, 550));
      await t.pump();
      expect(
        find.byKey(const ValueKey('study-dock-floating-pens')),
        findsOneWidget,
      );
      await drag.up();
      await t.pumpAndSettle();
      expect(find.byTooltip('收起笔盒'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      expect(find.byTooltip('发送问题'), findsOneWidget);
      // Navigation stays available while the card is open and folded.
      expect(find.byTooltip('页面与材料').hitTestable(), findsOneWidget);
      await t.tap(find.byTooltip('收起小 C').hitTestable().last);
      await t.pumpAndSettle();
      await key.currentState!.flush();
      final original = jsonEncode(key.currentState!.document!.json());
      expect(find.byTooltip('页面与材料').hitTestable(), findsOneWidget);
      void separated() {
        final rects = [
          t.getRect(find.byKey(const ValueKey('study-dock-pens'))),
          for (final id in ['navigation', 'tools', 'actions'])
            t.getRect(find.byKey(ValueKey('study-top-$id'))),
        ];
        for (var i = 0; i < rects.length; i++) {
          expect(rects[i].left, greaterThanOrEqualTo(0));
          expect(rects[i].right, lessThanOrEqualTo(t.view.physicalSize.width));
          expect(
            rects[i].bottom,
            lessThanOrEqualTo(t.view.physicalSize.height),
          );
          for (var j = i + 1; j < rects.length; j++) {
            expect(
              rects[i].overlaps(rects[j]),
              false,
              reason: '${rects[i]} vs ${rects[j]}',
            );
          }
        }
      }

      separated();
      t.view.physicalSize = const Size(400, 700);
      await t.pumpAndSettle();
      separated();
      expect(t.takeException(), isNull);
      t.view.physicalSize = const Size(1600, 1100);
      await t.pumpAndSettle();
      final aiRect = t.getRect(find.byKey(const ValueKey('study-ai-tab')));
      expect(jsonEncode(key.currentState!.document!.json()), original);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      await open(t, api, resetPreferences: false);
      expect(t.getRect(find.byKey(const ValueKey('study-ai-tab'))), aiRect);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      // Previously saved overlapping collapsed controls must also recover.
      SharedPreferences.setMockInitialValues({
        'study.notein-layout.v2': jsonEncode({
          for (final name in ['pens', 'tools', 'modules', 'ai'])
            name: {'edge': 'right', 'offset': .5},
          'pens_small': true,
          'tools_small': true,
        }),
      });
      await open(t, api, resetPreferences: false);
      separated();
      expect(find.byTooltip('展开笔盒'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('study-tool-select')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byTooltip('展开工具栏'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets(
    'width slider edits one slot above the dock and survives reopening',
    (t) async {
      final api = FixtureApi(StudyDocument().json());
      await open(t, api);
      final button = find.byTooltip('笔宽 3');
      final buttonTop = t.getTopLeft(button).dy;
      await t.tap(button);
      await t.pumpAndSettle();
      final slider = find.byKey(const ValueKey('study-width-slider'));
      expect(t.getBottomLeft(slider).dy, lessThanOrEqualTo(buttonTop));
      await t.tapAt(t.getCenter(slider));
      await t.pumpAndSettle();
      final value = t.widget<Slider>(slider).value;
      expect(value, greaterThan(3));
      final label = value == value.roundToDouble()
          ? value.toInt().toString()
          : value.toStringAsFixed(1);
      await t.tapAt(const Offset(60, 120));
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      await open(t, api, resetPreferences: false);
      expect(find.byTooltip('笔宽 $label'), findsOneWidget);
      expect(find.byTooltip('笔宽 1'), findsOneWidget);
      expect(find.byTooltip('笔宽 6'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('pen artwork shares a common height and baseline', (t) async {
    await open(t, FixtureApi(StudyDocument().json()));
    final tools = [
      'study-tool-pen',
      for (var i = 1; i < 5; i++) 'study-pen-$i',
      'study-tool-eraser',
      'study-tool-region',
    ];
    final bounds = <String, (int, int)>{};
    for (final key in tools) {
      final artwork = find.descendant(
        of: find.byKey(ValueKey(key)),
        matching: find.byType(CustomPaint),
      );
      final paint = t.widget<CustomPaint>(artwork);
      final recorder = ui.PictureRecorder();
      paint.painter!.paint(Canvas(recorder), const Size(22, 38));
      final picture = recorder.endRecording();
      final image = picture.toImageSync(22, 38);
      final pixels = (await t.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      image.dispose();
      picture.dispose();
      final rows = [
        for (var y = 0; y < 38; y++)
          if (Iterable<int>.generate(22)
              .any((x) => pixels.getUint8((y * 22 + x) * 4 + 3) >= 128))
            y,
      ];
      bounds[key] = (rows.first, rows.last);
    }
    final (referenceTip, referenceBase) = bounds.values.first;
    for (final MapEntry(key: key, value: (tip, base)) in bounds.entries) {
      // Pointed and rounded tips cover different fractions of the first pixel.
      expect(tip, closeTo(referenceTip, 2), reason: key);
      expect(base, closeTo(referenceBase, 1), reason: key);
    }
  });

  testWidgets(
    'pen selection recalls its settings and second tap opens settings',
    (t) async {
      final api = FixtureApi(StudyDocument().json());
      await open(t, api);
      final first = find.byKey(const ValueKey('study-tool-pen'));
      final second = find.byKey(const ValueKey('study-pen-1'));
      await t.tap(first);
      await t.pumpAndSettle();
      expect(find.text('实时笔迹预览'), findsNothing);
      await t.tap(find.byTooltip('笔宽 6'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('study-width-slider')), findsOneWidget);
      await t.tapAt(const Offset(60, 120));
      await t.pumpAndSettle();
      await t.tap(second);
      await t.pumpAndSettle();
      expect(
        t
            .widget<IconButton>(
              find
                  .ancestor(
                    of: find.byTooltip('笔宽 6'),
                    matching: find.byType(IconButton),
                  )
                  .first,
            )
            .isSelected,
        isFalse,
      );
      await t.tap(first);
      await t.pumpAndSettle();
      expect(
        t
            .widget<IconButton>(
              find
                  .ancestor(
                    of: find.byTooltip('笔宽 6'),
                    matching: find.byType(IconButton),
                  )
                  .first,
            )
            .isSelected,
        isTrue,
      );
      await t.tap(first);
      await t.pumpAndSettle();
      expect(find.text('实时笔迹预览'), findsOneWidget);
      expect(
        t.getRect(find.byKey(const ValueKey('study-pen-popover'))).bottom,
        lessThan(t.getRect(first).top),
      );
      await t.tap(find.byTooltip('关闭设置'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-tool-eraser')));
      await t.pumpAndSettle();
      final color = find.byKey(const ValueKey('study-pen-color-4293284709'));
      await t.ensureVisible(color);
      await t.tap(color);
      await t.pumpAndSettle();
      expect(
        t
            .getSemantics(find.byKey(const ValueKey('study-tool-eraser')))
            .getSemanticsData()
            .flagsCollection.isSelected == ui.Tristate.isTrue,
        isFalse,
      );
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('canvas controls remain readable in ${brightness.name} mode', (
      t,
    ) async {
      await open(t, FixtureApi(StudyDocument().json()), brightness: brightness);

      void readable(Finder control, double minimum) {
        final glyph = find
            .descendant(of: control, matching: find.byType(RichText))
            .first;
        final foreground = t.widget<RichText>(glyph).text.style!.color!;
        final page = find
            .ancestor(of: glyph, matching: find.byType(Material))
            .evaluate()
            .map((e) => e.widget as Material)
            .where((m) => m.color?.a == 1)
            .firstOrNull?.color ??
            // The pen popover is a separate overlay above the canvas.
            Theme.of(t.element(glyph)).colorScheme.surface;
        // Glass panes composite their fill over what lies beneath.
        final glass = find.ancestor(
          of: glyph,
          matching: find.byType(GlassSurface),
        );
        final background = glass.evaluate().isEmpty
            ? page
            : Color.alphaBlend(
                GlassSurface.fillOf(
                  t.element(glass.first),
                  depth: t.widget<GlassSurface>(glass.first).depth,
                  tint: t.widget<GlassSurface>(glass.first).tint,
                ),
                page,
              );
        final ink = Color.alphaBlend(foreground, background).computeLuminance();
        final paper = background.computeLuminance();
        final ratio =
            (ink > paper ? ink + .05 : paper + .05) /
            (ink > paper ? paper + .05 : ink + .05);
        expect(ratio, greaterThanOrEqualTo(minimum), reason: '$control');
      }

      readable(find.byKey(const ValueKey('study-tool-select')), 3);
      expect(find.byKey(const ValueKey('study-tool-hand')), findsNothing);
      readable(find.byTooltip('画笔与橡皮设置'), 3);
      readable(find.byTooltip('画布菜单'), 3);
      readable(find.byKey(const ValueKey('study-insert')), 3);
      readable(find.byKey(const ValueKey('study-ai-tab')), 3);
      expect(
        t
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.undo))
            .onPressed,
        isNull,
      );
      final pen = find.byKey(const ValueKey('study-tool-pen'));
      await t.tap(pen);
      await t.pumpAndSettle();
      await t.tap(pen);
      await t.pumpAndSettle();
      readable(find.text('实时笔迹预览'), 4.5);
      await t.tap(find.byTooltip('关闭设置'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('画笔与橡皮设置'));
      await t.pumpAndSettle();
      readable(find.text('笔盒'), 4.5);
      readable(find.text('实时笔迹预览'), 4.5);
      readable(find.text('圆珠笔与荧光笔保持均匀宽度；钢笔、铅笔与软笔响应压力。鼠标使用固定压力。'), 4.5);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    });
  }

  testWidgets(
    'split canvas refreshes and retains a concurrent local draft for review',
    (t) async {
      final first = StudyDocument()..baseHash = 'old';
      final api = FixtureApi(first.json());
      var key = await open(t, api);
      final remote = StudyDocument()..baseHash = 'remote';
      remote.cards.add(
        StudyCard(
          id: 'remote',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '另一端内容',
          title: '远端',
        ),
      );
      api.doc = remote.json();
      api.syncEvents.add({
        'type': 'sync_done',
        'data': {'downloaded': 1},
      });
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards.single.id, 'remote');
      final local = key.currentState!.document!;
      local.cards.single.text = '本机未保存';
      local.changed();
      await t.pump(const Duration(milliseconds: 10));
      final latest = StudyDocument.fromJson(remote.json())
        ..baseHash = 'new-remote';
      latest.cards.single.text = '另一端再次修改';
      api.doc = latest.json();
      api.syncEvents.add({
        'type': 'sync_done',
        'data': {'downloaded': 1},
      });
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards.single.text, '本机未保存');
      expect(find.text('保留本机'), findsNothing);
      expect(find.text('采用另一端'), findsNothing);
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(api.doc['objects'].single['text'], '另一端再次修改');
      expect(key.currentState!.document!.cards.single.text, '本机未保存');
      expect(find.text('保留本机'), findsOneWidget);

      void writeInk(String id) {
        key.currentState!.document!.addStroke(
          StudyStroke(
            id: id,
            layer: 'main',
            points: const [
              InkPoint(Offset(360, 440), .5),
              InkPoint(Offset(390, 455), .6),
            ],
            color: 0xff000000,
            width: 3,
          ),
        );
      }

      final prefs = await SharedPreferences.getInstance();
      List<String> storedInk() => StudyDocument.fromJson(
        jsonDecode(prefs.getString('study-draft-fixture')!) as Map,
      ).strokes.map((stroke) => stroke.id).toList();
      writeInk('after-conflict');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(storedInk(), ['after-conflict']);
      writeInk('before-background');
      key.currentState!.didChangeAppLifecycleState(AppLifecycleState.paused);
      await t.pumpAndSettle();
      expect(storedInk(), ['after-conflict', 'before-background']);
      expect(api.doc['strokes'], isEmpty);

      await close(t);
      key = await open(t, api, resetPreferences: false);
      expect(key.currentState!.document!.strokes.map((stroke) => stroke.id), [
        'after-conflict',
        'before-background',
      ]);
      final remoteRead = Completer<Map<String, dynamic>>();
      api.nextRead = remoteRead;
      await t.tap(find.text('采用另一端'));
      await t.pump();
      expect(await key.currentState!.flush(commitEditor: false), isFalse);
      remoteRead.completeError(StateError('remote fixture unavailable'));
      await t.pumpAndSettle();
      expect(storedInk(), ['after-conflict', 'before-background']);
      expect(find.text('保留本机'), findsOneWidget);
      expect(key.currentState!.document!.cards.single.text, '本机未保存');
      await t.tap(find.text('采用另一端'));
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards.single.text, '另一端再次修改');
      expect(key.currentState!.document!.strokes, isEmpty);
      expect(prefs.getString('study-draft-fixture'), isNull);
      final next = StudyDocument.fromJson(api.doc)..baseHash = 'next';
      next.cards.clear();
      api.doc = next.json();
      api.syncEvents.add({
        'type': 'sync_done',
        'data': {'downloaded': 1},
      });
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards, isEmpty);
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );

  testWidgets(
    'keeping the local canvas retains its draft until save succeeds',
    (t) async {
      final first = StudyDocument()..baseHash = 'old';
      final api = DelayedCanvasSaveApi(first.json());
      final key = await open(t, api);
      final local = key.currentState!.document!;
      local.cards.add(
        StudyCard(
          id: 'local',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '本机修改',
        ),
      );
      local.changed();
      api.doc =
          (StudyDocument()
                ..revision = 1
                ..baseHash = 'remote')
              .json();
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('study-draft-fixture'), isNotNull);
      final write = api.nextWrite = Completer<void>();
      await t.tap(find.text('保留本机'));
      await t.pump();
      expect(api.nextWrite, isNull);
      expect(prefs.getString('study-draft-fixture'), isNotNull);
      expect(api.doc['objects'], isEmpty);
      local.cards.single.text = '保存期间继续写';
      local.changed();
      key.currentState!.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await t.pumpAndSettle();
      final pending =
          jsonDecode(prefs.getString('study-draft-fixture')!) as Map;
      expect(pending['objects'].single['text'], '保存期间继续写');
      write.complete();
      await t.pumpAndSettle();
      expect(api.doc['objects'].single['text'], '保存期间继续写');
      expect(prefs.getString('study-draft-fixture'), isNull);
      expect(find.text('保留本机'), findsNothing);
      await close(t);
      await api.syncEvents.close();
    },
  );

  testWidgets(
    'a disconnected canvas reopens locally and resumes on the same base',
    (t) async {
      final api = DelayedCanvasSaveApi(
        (StudyDocument()..baseHash = 'original').json(),
      );
      var key = await open(t, api);
      final local = key.currentState!.document!;
      local.cards.add(
        StudyCard(
          id: 'local',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '断线前写的内容',
        ),
      );
      local.changed();
      api.offline = true;
      expect(await key.currentState!.flush(commitEditor: false), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('study-draft-fixture'), contains('断线前写的内容'));
      expect(await key.currentState!.flush(allowLocalRecovery: true), isTrue);
      final card = local.cards.single;
      final frame = card.rect;
      card.rect = Rect.fromLTWH(
        double.nan,
        frame.top,
        frame.width,
        frame.height,
      );
      local.changed();
      expect(await key.currentState!.flush(allowLocalRecovery: true), isFalse);
      card.rect = frame;
      local.changed();
      await close(t);

      key = await open(t, api, resetPreferences: false);
      final restored = key.currentState!.document!;
      expect(restored.cards.single.text, '断线前写的内容');
      expect(restored.baseHash, 'original');
      expect(find.text('保留本机'), findsNothing);
      restored.cards.single.text = '重开后补的内容';
      restored.changed();
      api.offline = false;
      key.currentState!.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(api.doc['objects'].single['text'], '重开后补的内容');
      expect(prefs.getString('study-draft-fixture'), isNull);
      await close(t);
      await api.syncEvents.close();
    },
  );

  testWidgets(
    'a reopened canvas recognizes a committed save with a lost reply',
    (t) async {
      final original = StudyDocument()..baseHash = 'original';
      original.cards.add(
        StudyCard(
          id: 'local',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '旧正文',
        ),
      );
      final api = DelayedCanvasSaveApi(original.json());
      var key = await open(t, api);
      final local = key.currentState!.document!;
      local.cards.single.text = '已经由后台存下的正文';
      local.changed();
      api.loseAcknowledgement = true;
      expect(await key.currentState!.flush(commitEditor: false), isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('study-draft-fixture'), isNotNull);
      await close(t);

      final baselineRead = api.nextRead = Completer<Map<String, dynamic>>();
      key = await open(t, api, resetPreferences: false);
      expect(key.currentState!.document!.cards.single.text, '已经由后台存下的正文');
      expect(api.nextRead, isNull);
      expect(prefs.getString('study-draft-fixture'), isNotNull);
      baselineRead.complete(api.doc);
      await t.pumpAndSettle();
      expect(api.saveAttempts, 1);
      expect(find.text('保留本机'), findsNothing);
      expect(key.currentState!.document!.baseHash, api.doc['base_hash']);
      expect(prefs.getString('study-draft-fixture'), isNull);
      await close(t);
      await api.syncEvents.close();
    },
  );

  testWidgets('a closed canvas cannot clear edits from a later view', (
    t,
  ) async {
    final original = StudyDocument()..baseHash = 'original';
    original.cards.add(
      StudyCard(
        id: 'local',
        type: 'text',
        layer: 'main',
        rect: const Rect.fromLTWH(40, 70, 300, 200),
        text: '旧正文',
      ),
    );
    final api = DelayedCanvasSaveApi(original.json());
    var key = await open(t, api);
    final local = key.currentState!.document!;
    local.cards.single.text = '旧窗口的编辑';
    local.changed();
    final reply = api.nextReply = Completer<void>();
    final oldFlush = key.currentState!.flush(commitEditor: false);
    await t.pump();
    expect(api.doc['objects'].single['text'], '旧窗口的编辑');
    key.currentState!.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await t.pump();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('study-draft-fixture'), contains('旧窗口的编辑'));
    await close(t);

    api.offline = true;
    key = await open(t, api, resetPreferences: false);
    final reopened = key.currentState!.document!;
    reopened.cards.single.text = '新窗口的编辑';
    reopened.changed();
    key.currentState!.didChangeAppLifecycleState(AppLifecycleState.inactive);
    await t.pumpAndSettle();
    expect(prefs.getString('study-draft-fixture'), contains('新窗口的编辑'));
    reply.complete();
    await t.pumpAndSettle();
    expect(await oldFlush, isFalse);
    expect(prefs.getString('study-draft-fixture'), contains('新窗口的编辑'));

    api.offline = false;
    key.currentState!.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(api.saveAttempts, 1);
    expect(api.doc['objects'].single['text'], '旧窗口的编辑');
    expect(reopened.cards.single.text, '新窗口的编辑');
    expect(find.text('保留本机'), findsOneWidget);
    expect(await key.currentState!.flush(allowLocalRecovery: true), isFalse);
    await close(t);
    await api.syncEvents.close();
  });

  testWidgets(
    'canvas navigation waits for a known revision rejection to resolve',
    (t) async {
      final first = StudyDocument()..baseHash = 'original';
      final api = DelayedCanvasSaveApi(first.json());
      final key = await open(t, api);
      final local = key.currentState!.document!;
      local.cards.add(
        StudyCard(
          id: 'local',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '待保存',
        ),
      );
      local.changed();
      api.doc = (StudyDocument()..baseHash = 'other-branch').json();
      final read = api.nextRead = Completer<Map<String, dynamic>>();
      final leave = key.currentState!.flush(allowLocalRecovery: true);
      await t.pump();
      read.completeError(
        const SocketException('fixture disconnected on refresh'),
      );
      expect(await leave, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('study-draft-fixture'), contains('待保存'));
      api.offline = true;
      expect(await key.currentState!.flush(allowLocalRecovery: true), isFalse);
      api.offline = false;
      expect(await key.currentState!.flush(allowLocalRecovery: true), isFalse);
      await t.pumpAndSettle();
      expect(find.text('保留本机'), findsOneWidget);
      expect(api.doc['objects'], isEmpty);
      await close(t);
      await api.syncEvents.close();
    },
  );

  testWidgets('canvas catches up when a sync notification is missed', (
    t,
  ) async {
    final api = FixtureApi(StudyDocument().json());
    final key = await open(t, api);
    final remote = StudyDocument()..baseHash = 'arrived-without-event';
    remote.cards.add(
      StudyCard(
        id: 'arrived',
        type: 'text',
        layer: 'main',
        rect: const Rect.fromLTWH(40, 70, 300, 200),
        text: '已到本机但未推送',
        title: '收到更新',
      ),
    );
    api.doc = remote.json();
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(key.currentState!.document!.cards.single.id, 'arrived');
    await t.pumpWidget(const SizedBox());
    await api.syncEvents.close();
  });

  testWidgets(
    'a local edit started during a remote read remains a draft on conflict',
    (t) async {
      final api = FixtureApi(StudyDocument().json());
      final key = await open(t, api);
      final read = Completer<Map<String, dynamic>>();
      api.nextRead = read;
      api.syncEvents.add({
        'type': 'sync_done',
        'data': {'downloaded': 1},
      });
      await t.pump();
      final doc = key.currentState!.document!;
      doc.cards.add(
        StudyCard(
          id: 'typing',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '刚刚开始写',
          title: '本机',
        ),
      );
      doc.changed();
      api.doc = (StudyDocument()..baseHash = 'remote-read').json();
      read.complete(api.doc);
      await t.pumpAndSettle();
      expect(key.currentState!.document!.cards.single.text, '刚刚开始写');
      await t.pump(const Duration(seconds: 2));
      await t.pumpAndSettle();
      expect(api.doc['objects'], isEmpty);
      expect(key.currentState!.document!.cards.single.text, '刚刚开始写');
      await t.tap(find.text('保留本机'));
      await t.pumpAndSettle();
      expect(api.doc['objects'].single['text'], '刚刚开始写');
      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );

  testWidgets(
    'a failed canvas save preserves the local edit and remote history',
    (t) async {
      final initial = StudyDocument()..formatVersion = 8;
      final api = FixtureApi(initial.json());
      final key = await open(t, api);
      api.doc = {...api.doc, 'revision': 1, 'base_hash': 'remote'};
      final doc = key.currentState!.document!;
      doc.camera = const Offset(90, 100);
      doc.cards.add(
        StudyCard(
          id: 'local',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 70, 300, 200),
          text: '本机新增',
        ),
      );
      doc.changed();

      expect(await key.currentState!.flush(), isFalse);
      expect(key.currentState!.document!.formatVersion, 8);
      expect(key.currentState!.document!.camera, const Offset(90, 100));
      expect(key.currentState!.document!.cards.single.text, '本机新增');
      expect(api.doc['version'], 8);
      expect(api.doc['revision'], 1);
      expect(api.doc['objects'], isEmpty);

      await t.pumpWidget(const SizedBox());
      await api.syncEvents.close();
    },
  );

  testWidgets('pen dock does not draw ink and brush choice is saved', (
    t,
  ) async {
    final capture = GlobalKey();
    final key = await open(
      t,
      FixtureApi(StudyDocument().json()),
      capture: capture,
    );
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('画笔与橡皮设置'));
    await t.pumpAndSettle();
    final header = t.getRect(find.text('笔盒'));
    final boundary =
        capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = (await t.runAsync(() => boundary.toImage(pixelRatio: 1)))!;
    final pixels = (await t.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    var dark = 0;
    for (var y = header.top.ceil(); y < header.bottom.floor(); y++) {
      for (var x = header.left.ceil(); x < header.right.floor(); x++) {
        final i = (y * image.width + x) * 4;
        if (pixels.getUint8(i) < 120 &&
            pixels.getUint8(i + 1) < 120 &&
            pixels.getUint8(i + 2) < 120) {
          dark++;
        }
      }
    }
    image.dispose();
    expect(dark, greaterThan(20), reason: '笔触预览不能覆盖其边界外的笔盒标题');
    await t.tap(find.text('铅笔').last);
    await t.pumpAndSettle();
    expect(key.currentState!.document!.strokes, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('study.brush-presets.v1'), contains('pencil'));
    final saved = jsonDecode(prefs.getString('study.brush-presets.v1')!);
    expect(saved['presets'][0]['name'], '铅笔');
    // Older versions could save a new brush under a stale built-in name.
    saved['presets'][0]['name'] = '钢笔';
    await prefs.setString('study.brush-presets.v1', jsonEncode(saved));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await open(t, FixtureApi(StudyDocument().json()), resetPreferences: false);
    expect(find.byTooltip('钢笔：点选，再点设置'), findsNothing);
    expect(find.byTooltip('铅笔：点选，再点设置'), findsNWidgets(2));
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets(
    'real text selection offsets and video time reach context; missing model is visible',
    (t) async {
      final d = StudyDocument()
        ..cards.add(
          StudyCard(
            id: 'text',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(130, 80, 500, 400),
            text: '前😀后选中内容',
            title: '材料',
          ),
        );
      final api = FixtureApi(d.json());
      final key = await open(t, api);
      final selectable = t.widget<SelectableText>(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == '前😀后选中内容',
        ),
      );
      selectable.onSelectionChanged!(
        const TextSelection(baseOffset: 3, extentOffset: 6),
        SelectionChangedCause.drag,
      );
      await t.tap(find.byKey(const ValueKey('study-ai-tab')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('drawer-input')), '解释选区');
      await t.pump();
      await t.tap(find.byTooltip('发送问题'));
      await t.pumpAndSettle();
      final chip = api.request!['drawer']['chips'].single;
      expect(chip['object_id'], 'text');
      expect(chip['quote'], '后选中');
      expect((chip['anchor']['start'], chip['anchor']['end']), (3, 6));
      expect(find.text(l10n.drawerModelMissing), findsOneWidget);
      expect(find.text('尚未配置模型，请到设置添加'), findsNothing);
      expect(key.currentState!.document!.cards.length, 1);
      expect(api.conversations.values.single['turns'], isNotEmpty);

      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets('exercise responses persist and undo refreshes the editor', (
    t,
  ) async {
    final d = StudyDocument()
      ..cards.add(
        StudyCard(
          id: 'practice',
          type: 'practice',
          layer: 'main',
          rect: const Rect.fromLTWH(130, 60, 520, 650),
          title: '自测',
          generation: 'fixture-run',
          blocks: [
            StudyBlock(
              type: 'exercise',
              text: '为什么 miss 更慢？',
              answer: '需要访问主存',
            ),
          ],
        ),
      );
    final api = FixtureApi(d.json());
    final key = await open(t, api);
    final input = find.widgetWithText(TextField, '我的作答');
    await t.tap(input);
    await t.enterText(input, '需要访问下一层存储');
    await t.pumpAndSettle();
    expect(
      key.currentState!.document!.cards.single.responses['0'],
      '需要访问下一层存储',
    );
    await key.currentState!.flush();
    expect(
      StudyDocument.fromJson(api.doc).cards.single.responses['0'],
      '需要访问下一层存储',
    );
    key.currentState!.document!.undo();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(input).controller!.text, '');
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets('drawn ink is attached as one bounded real PNG after 「看图」', (
    t,
  ) async {
    final api = FixtureApi(StudyDocument().json());
    final key = await open(t, api);
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('笔宽 6'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(800, 700));
    await t.pumpAndSettle();
    final pen = await t.startGesture(
      const Offset(400, 350),
      kind: ui.PointerDeviceKind.stylus,
    );
    for (var i = 1; i <= 16; i++) {
      await pen.moveTo(Offset(400 + 10.0 * i, 350 + 5.0 * i));
      await t.pump();
    }
    await pen.up();
    await t.pump(const Duration(seconds: 1));
    expect(key.currentState!.document!.strokes, isNotEmpty);
    final bounds = key.currentState!.document!.strokes.last.bounds.inflate(20);
    await t.tap(find.byKey(const ValueKey('study-tool-region')));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('矩形框选'));
    await t.pumpAndSettle();
    final doc = key.currentState!.document!;
    final origin =
        t.getTopLeft(find.byKey(const ValueKey('study-input'))) + doc.camera;
    final select = await t.startGesture(
      origin + bounds.topLeft * doc.zoom,
      kind: ui.PointerDeviceKind.stylus,
    );
    await select.moveTo(origin + bounds.bottomRight * doc.zoom);
    await select.up();
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('study-ai-tab')));
    await t.runAsync(() async {
      for (
        var i = 0;
        i < 80 &&
            find
                .byKey(const ValueKey('drawer-image-preview'))
                .evaluate()
                .isEmpty;
        i++
      ) {
        await t.pump();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await t.pumpAndSettle();
    expect(api.uploadedSnapshot, isNull);
    await t.tap(find.byKey(const ValueKey('drawer-image-consent-0')));
    await t.enterText(find.byKey(const ValueKey('drawer-input')), '解释这条实际笔迹');
    await t.pump();
    await t.tap(find.byTooltip('发送问题'));
    await t.pumpAndSettle();
    final attachment = (api.request!['attachments'] as List).single as Map;
    expect(attachment['id'], 'snapshot');
    final bytes = api.uploadedSnapshot!;
    expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final codec = (await t.runAsync(() => ui.instantiateImageCodec(bytes)))!;
    final frame = (await t.runAsync(codec.getNextFrame))!;
    expect(frame.image.width, lessThanOrEqualTo(1600));
    expect(frame.image.height, lessThanOrEqualTo(1600));
    expect(bytes.length, lessThanOrEqualTo(3 * 1024 * 1024));
    final pixels = (await t.runAsync(
      () => frame.image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    var dark = 0;
    for (var i = 0; i < pixels.lengthInBytes; i += 4) {
      if (pixels.getUint8(i) < 120 &&
          pixels.getUint8(i + 1) < 120 &&
          pixels.getUint8(i + 2) < 120) {
        dark++;
      }
    }
    expect(dark, greaterThan(10), reason: '选区附件必须包含实际画出的深色笔迹');
    frame.image.dispose();
    codec.dispose();

    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets(
    'clicking a citation focuses the moved source and exposes its real excerpt',
    (t) async {
      final d = StudyDocument()
        ..zoom = 1.3
        ..cards.addAll([
          StudyCard(
            id: 'source',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(1800, 800, 1000, 1200),
            title: '原资料',
            text: '前😀后选中内容',
          ),
          StudyCard(
            id: 'answer',
            type: 'explanation',
            layer: 'main',
            rect: const Rect.fromLTWH(130, 60, 520, 440),
            title: '协议卡',
            generation: 'protocol-fixture',
            blocks: [StudyBlock(type: 'paragraph', text: '引用导航测试')],
            sources: [
              StudyAnchor(
                id: 'object-source',
                objectId: 'source',
                kind: 'text',
                workspaceId: 'lec:fixture',
                start: 3,
                end: 6,
                quote: '后选中',
              ),
            ],
          ),
        ]);
      final key = await open(t, FixtureApi(d.json()));
      final before = key.currentState!.document!.camera;
      await t.tap(find.textContaining('TEXT · 后选中'));
      await t.pumpAndSettle();
      expect(key.currentState!.document!.camera, isNot(before));
      expect(key.currentState!.document!.zoom, 1.3);
      // It lands like a citation: the passage lit, and a way back.
      expect(
        key.currentState!.document!.cards
            .singleWhere((c) => c.id == 'source')
            .text,
        '前😀后选中内容',
      );
      expect(find.text('原资料'), findsOneWidget);
      expect(key.currentState!.returnFromSource(), isTrue);
      await t.pumpAndSettle();
      expect(key.currentState!.document!.camera, before);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
}
