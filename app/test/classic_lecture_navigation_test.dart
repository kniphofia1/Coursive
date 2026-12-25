import 'package:coursive/features/player/player_page.dart';
import 'package:coursive/features/player/side_panel.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/shell_fixture.dart' as shell;

Future<shell.ShellFixtureApi> _fixture(WidgetTester t) async {
  const id = 'switch-fixture';
  final (api, _) = await shell.pump(
    t,
    Builder(
      builder: (context) {
        return TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const PlayerPage(lectureId: id, startInCanvas: true),
            ),
          ),
          child: const Text('Open fixture'),
        );
      },
    ),
  );
  api.responses['/api/lectures/$id'] = {
    'lecture': {
      'id': id,
      'canvasId': 'switch-board',
      'spaceId': 'switch-space',
      'title': 'Switch fixture',
    },
  };
  api.responses['/api/lectures/$id/media'] = {
    'streams': [
      {'label': 'fixture', 'url': 'https://example.invalid/lecture'},
    ],
  };
  return api;
}

void main() {
  testWidgets('a selected card owns the right arrow through key release', (
    t,
  ) async {
    final api = await _fixture(t);
    final source = StudyDocument()
      ..camera = Offset.zero
      ..zoom = 1
      ..cards.addAll([
        StudyCard(
          id: 'lecture',
          type: 'lecture',
          layer: 'main',
          rect: const Rect.fromLTWH(40, 190, 510, 340),
        ),
        StudyCard(
          id: 'target',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(580, 200, 280, 230),
        ),
      ]);
    addTearDown(source.dispose);
    api.doc = source.json();
    await t.tap(find.text('Open fixture'));
    await t.pumpAndSettle();
    final canvas = find.byType(StudyCanvas);
    final d = t.state<StudyCanvasState>(canvas).document!;
    final ctl = t.widget<StudyCanvas>(canvas).ctl;
    final card = d.cardById('target')!;
    final start = card.rect;
    final seeks = ctl.seekEvents.value;
    await t.tapAt(
      t.getTopLeft(find.byKey(const ValueKey('study-card/target'))) +
          const Offset(84, 16),
      kind: PointerDeviceKind.mouse,
    );
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(card.rect.left, closeTo(start.left + 1 / d.zoom, 1e-6));
    expect(ctl.seekEvents.value, seeks);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(ctl.seekEvents.value, seeks + 1);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 400));
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(ctl.seekEvents.value, seeks + 1);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
  testWidgets(
    'a lecture switches from its canvas to the classic player and back',
    (t) async {
      await _fixture(t);
      await t.tap(find.text('Open fixture'));
      await t.pumpAndSettle();
      expect(find.byType(StudyCanvas), findsOneWidget);
      await t.tap(find.byTooltip('页面与材料'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ListTile, '视频'));
      await t.pumpAndSettle();
      await t.tap(find.text('切换到视频页'));
      await t.pumpAndSettle();
      expect(find.byType(StudyCanvas), findsNothing);
      expect(find.byType(PlayerSidePanel), findsOneWidget);
      await t.tap(find.byTooltip('切换到学习画布'));
      await t.pumpAndSettle();
      expect(find.byType(StudyCanvas), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
}
