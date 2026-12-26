import 'package:coursive/features/study_canvas/canvas_graph_actions.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart';

void main() {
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
