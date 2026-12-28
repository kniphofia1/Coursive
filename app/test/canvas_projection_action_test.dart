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

  for (final (zoom, spread) in [(.75, false), (.60, false), (.60, true)]) {
    testWidgets(
      'first header tap after leaving at $zoom and returning to 75% (spread: $spread)',
      (t) async {
        final source = sheet()..zoom = zoom;
        addTearDown(source.dispose);
        if (spread) {
          // The far card leaves the buffer before normal controls are usable.
          source.cards.add(
            StudyCard(
              id: 'edge',
              type: 'text',
              layer: 'main',
              rect: const Rect.fromLTWH(3050, 240, 440, 320),
              text: 'edge',
            ),
          );
        }
        for (var i = 0; i < 5; i++) {
          source.cards.add(
            StudyCard(
              id: 'md$i',
              type: 'text',
              layer: 'main',
              format: 'markdown',
              title: 'Lecture $i',
              rect: Rect.fromLTWH(spread ? -1020 : 180, 240, 1184, 884),
              text: '## Chapter $i\n\nNotes',
            ),
          );
        }
        final key = await fixture.open(t, fixture.FixtureApi(source.json()));
        final doc = key.currentState!.document!;
        final target = doc.cards.last;
        final card = find.byKey(ValueKey('study-card/${target.id}'));
        final more = find.descendant(
          of: card,
          matching: find.byIcon(Icons.more_horiz_rounded),
        );
        final point = t.getCenter(more);
        final snapshot = find.descendant(
          of: card,
          matching: find.byType(CanvasCardSnapshot),
        );
        final pool = t.widget<CanvasCardSnapshot>(snapshot).pool;
        final kept = pool.image(target);
        expect(kept, isNotNull);
        final pad = await t.createGesture(kind: PointerDeviceKind.trackpad);
        await pad.panZoomStart(point);
        await pad.panZoomUpdate(point, pan: const Offset(-3000, 0));
        await t.pump();
        expect(card, findsNothing);
        await pad.panZoomUpdate(point, pan: Offset.zero);
        await t.pump();
        expect(card, findsOneWidget);
        final reader = find.byKey(PageStorageKey('study-reader/${target.id}'));
        expect(reader, findsNothing);
        if (spread) expect(more, findsNothing);
        if (zoom < .75) {
          await pad.panZoomUpdate(point, scale: .75 / zoom);
          await t.pump();
          final button = t.element(more);
          for (final z in [zoom, .75]) {
            await pad.panZoomUpdate(point, scale: z / zoom);
            await t.pump();
            expect(t.element(more), same(button));
          }
        }
        await pad.panZoomEnd();
        await t.pumpAndSettle();
        expect(doc.zoom, closeTo(.75, .001));
        expect(pool.image(target), same(kept));
        expect(reader, findsNothing);
        await t.tapAt(point);
        await t.pumpAndSettle();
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
}
