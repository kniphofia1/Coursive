import 'package:coursive/features/study_canvas/canvas_card_textures.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets(
    'a projected reader can use its card header on the first tap after re-entry',
    (t) async {
      final source = sheet();
      addTearDown(source.dispose);
      for (var i = 0; i < 20; i++) {
        source.cards.add(
          StudyCard(
            id: 'md$i',
            type: 'text',
            layer: 'main',
            format: 'markdown',
            title: 'Lecture $i',
            rect: Rect.fromLTWH(i < 12 ? 180 : 20000, 85, 1184, 884),
            text: '## Chapter $i\n\nNotes',
          ),
        );
      }
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      final doc = key.currentState!.document!;
      final target = doc.cards[11];
      final reader = find.byKey(PageStorageKey('study-reader/${target.id}'));
      final snapshot = find.byWidgetPredicate(
        (w) => w is CanvasCardSnapshot && w.card == target,
      );
      final pool = t.widget<CanvasCardSnapshot>(snapshot).pool;
      expect(pool.cached(target), isFalse);
      expect(pool.allocation(target), isNotNull);
      const center = Offset(800, 550);
      final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
      await pad.panZoomStart(center);
      await pad.panZoomUpdate(center, scale: .75, pan: const Offset(-140, 0));
      await t.pump();
      expect(doc.zoom, closeTo(.75, .001));
      final kept = pool.image(target);
      expect(kept, isNotNull);
      expect(reader, findsOneWidget);
      await pad.panZoomUpdate(center, scale: .75, pan: const Offset(-3000, 0));
      await t.pump();
      expect(reader, findsNothing);
      await pad.panZoomUpdate(center, scale: .75, pan: const Offset(-140, 0));
      await t.pump();
      expect(pool.image(target), same(kept));
      await pad.panZoomEnd();
      await t.pumpAndSettle();
      expect(reader, findsOneWidget);
      final card = find.byKey(ValueKey('study-card/${target.id}'));
      final more = find.descendant(
        of: card,
        matching: find.byIcon(Icons.more_horiz_rounded),
      );
      expect(more, findsOneWidget);
      await t.tap(more);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is PopupMenuItem<String> && w.value == 'canvas/delete',
        ),
        findsOneWidget,
      );
      await t.tapAt(const Offset(100, 120));
      await t.pumpAndSettle();
      await fixture.close(t);
    },
  );
}
