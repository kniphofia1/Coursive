import 'package:coursive/features/study_canvas/canvas_graph_actions.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';

import 'support/study_canvas.dart' as fixture;

import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart';

class _Target extends fixture.FixturePlayer {
  @override
  String get canvasId => 'lec:other';
}

class _Destination extends fixture.FixtureApi {
  _Destination(super.doc);
  final requests = <Map>[];
  @override
  Future<Map> transferSelection(String id, Map<String, dynamic> graph) async {
    requests.add(graph);
    final pasted = sheet()
      ..baseHash = 'after'
      ..revision = 1;
    if (graph['undo'] == null) {
      pasted.cards.add(
        StudyCard(
          id: 'arrived',
          type: 'text',
          layer: 'main',
          rect: const Rect.fromLTWH(310, 300, 290, 190),
        ),
      );
    }
    doc = pasted.json();
    pasted.dispose();
    return {
      'receipt': 'result',
      'target': id,
      'cards': ['arrived'],
    };
  }
}

void main() {
  for (final cut in [false, true]) {
    testWidgets(
      'keyboard ${cut ? "cut" : "copy"} across canvases carries the saved selection and undo receipt',
      (t) async {
        final d = sheet()
          ..baseHash = 'saved'
          ..cards = [
            for (var i = 0; i < 2; i++)
              StudyCard(
                id: 'c$i',
                type: 'text',
                layer: 'main',
                title: 'Question ${i + 1}',
                text: 'Find the slope',
                rect: Rect.fromLTWH(230 + i * 370, 240, 310, 220),
              ),
          ];
        addTearDown(d.dispose);
        final key = await fixture.open(t, fixture.FixtureApi(d.json()));
        final platform =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        String? clipboard;
        platform.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = call.arguments['text'] as String;
          }
          if (call.method == 'Clipboard.getData') return {'text': clipboard};
          return null;
        });
        addTearDown(
          () =>
              platform.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        Future<void> shortcut(LogicalKeyboardKey key) async {
          await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await t.sendKeyEvent(key);
          await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await t.pumpAndSettle();
        }

        await t.tap(find.byKey(const ValueKey('study-tool-select')));
        await t.pumpAndSettle();
        final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
        final g = await t.startGesture(
          origin + const Offset(150, 150),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveTo(origin + const Offset(1020, 540));
        await t.pump();
        await g.up();
        await t.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('canvas-arrange-grid')),
          findsOneWidget,
        );
        await shortcut(cut ? LogicalKeyboardKey.keyX : LogicalKeyboardKey.keyC);
        expect(clipboard, startsWith('coursive-clipboard/v1'));
        expect(key.currentState!.document!.cards, hasLength(2));
        expect(key.currentState!.document!.canUndo, isFalse);
        await fixture.close(t);
        final other = sheet()..baseHash = 'other';
        addTearDown(other.dispose);
        final api = _Destination(other.json());
        final target = await fixture.open(t, api, player: _Target());
        await shortcut(LogicalKeyboardKey.keyV);
        expect(api.requests.single['move'], cut);
        expect(api.requests.single['source_base'], 'saved');
        expect(api.requests.single['target_base'], 'other');
        expect(api.requests.single['cards'], unorderedEquals(['c0', 'c1']));
        expect(target.currentState!.document!.cardById('arrived'), isNotNull);
        await shortcut(LogicalKeyboardKey.keyZ);
        expect(api.requests.last['undo'], 'result');
        expect(target.currentState!.document!.cardById('arrived'), isNull);
        await fixture.close(t);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  }

  test(
    'section survives reload, folds links and moves attached ink in one undo',
    () async {
      final d = sheet()
        ..cards = [
          for (var i = 0; i < 2; i++)
            StudyCard(
              id: 'c$i',
              type: 'text',
              layer: 'main',
              rect: Rect.fromLTWH(300 + i * 340, 300, 280, 200),
            ),
        ]
        ..strokes = [
          StudyStroke(
            id: 'ink',
            layer: 'main',
            anchor: 'c0',
            points: stroke('sample').points,
            color: 0xff112233,
            width: 3,
          ),
        ]
        ..connections = [StudyConnection('edge', 'c0', 'c1', '')];
      addTearDown(d.dispose);
      final frame = createSection(d, {'c0', 'c1'}, 'Topic');
      final id = frame.id;
      expect(frame.rect.contains(d.cardById('c1')!.rect.bottomRight), isTrue);
      final doc = StudyDocument.fromJson(d.json());
      addTearDown(doc.dispose);
      final group = doc.cardById(id)!;
      expect(group.title, 'Topic');
      expect(sectionGraph(doc, {id}), {id, 'c0', 'c1'});
      doc.checkpoint();
      group.collapsed = true;
      doc.changed();
      expect(doc.cardById('c0')!.hiddenBySection, isTrue);
      expect(doc.connectionsIn(const Rect.fromLTWH(0, 0, 1500, 1500)), isEmpty);
      expect(doc.strokeVisible(doc.strokes.single), isFalse);
      await doc.undo();
      expect(doc.cardById('c0')!.hiddenBySection, isFalse);
      final move = StudyTransformSession(
        doc,
        {id},
        {},
        pivot: frame.rect.center,
      )..preview(translation: const Offset(200, 100));
      move.commit();
      move.dispose();
      expect(doc.cardById('c0')!.rect.left, 500);
      expect(doc.strokes.single.points.first.p, const Offset(500, 450));
      await doc.undo();
      expect(doc.cardById('c0')!.rect.left, 300);
      expect(doc.strokes.single.points.first.p, const Offset(300, 350));
      await d.undo();
      expect(d.cardById(id), isNull);
      expect(d.cards.first.sectionId, isEmpty);
    },
  );
}
