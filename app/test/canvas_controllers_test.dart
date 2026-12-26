import 'package:coursive/features/study_canvas/canvas_camera_motion.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  test('camera matrix and pointer coordinates agree for offset stages', () {
    for (final zoom in [.06, .75, 1.0, 4.0]) {
      final t = ViewportTransform(const Offset(-140, 46), zoom);
      const origin = Offset(621, -320), local = Offset(120, 3);
      final screen = MatrixUtils.transformPoint(t.matrix(origin), local);
      expect((t.world(screen) - origin - local).distance, lessThan(1e-8));
      expect(
        t.visible(const Size(800, 630)).contains(t.world(const Offset(5, 5))),
        isTrue,
      );
    }
  });
  testWidgets(
    'ink arbitration rejects a palm during a pen stroke and accepts a later pinch',
    (t) async {
      final api = fixture.FixtureApi(sheet().json());
      final key = await fixture.open(t, api);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      final base = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final pen = await t.startGesture(
        base + const Offset(350, 420),
        pointer: 91,
        kind: PointerDeviceKind.stylus,
      );
      await pen.moveBy(const Offset(7, 0));
      final hand = await t.startGesture(
        base + const Offset(735, 550),
        pointer: 92,
      );
      final before = d.camera;
      final bar = find.byIcon(Icons.undo).first;
      await t.pump();
      final controls = t.widget(bar);
      for (int i = 0; i < 60; i++) {
        await pen.moveBy(Offset(3, i.isEven ? 1 : -1));
        await hand.moveBy(const Offset(1, 1));
        await t.pump(const Duration(milliseconds: 16));
        expect(t.widget(bar), same(controls));
        expect(d.strokes, isEmpty);
      }
      await pen.up();
      await hand.up();
      await t.pumpAndSettle();
      expect(d.camera, before);
      expect(d.strokes.map((s) => s.gesture).toSet(), hasLength(1));
      await t.pump(const Duration(seconds: 2));
      final a = await t.startGesture(
        base + const Offset(920, 450),
        pointer: 93,
      );
      final b = await t.startGesture(
        base + const Offset(1100, 450),
        pointer: 94,
      );
      await b.moveBy(const Offset(45, 0));
      await t.pump();
      expect(d.zoom, closeTo(1.25, .0001));
      await b.up();
      await a.up();
      await t.pumpAndSettle();
      await d.undo();
      expect(d.strokes, isEmpty);
      expect(d.canUndo, isFalse);
      d.redo();
      expect(d.strokes, isNotEmpty);
      await fixture.close(t);
    },
  );

  testWidgets(
    'canvas edit transaction restores a single saved stroke after erase undo and reopen',
    (t) async {
      final api = fixture.FixtureApi(sheet().json());
      final key = await fixture.open(t, api);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final d = key.currentState!.document!;
      final base = t.getTopLeft(find.byKey(const ValueKey('study-input')));
      final pen = await t.startGesture(
        base + const Offset(350, 400),
        pointer: 101,
        kind: PointerDeviceKind.stylus,
      );
      for (int i = 0; i < 10; i++) {
        await pen.moveBy(const Offset(10, 0));
      }
      await pen.up();
      await t.pumpAndSettle();
      final id = d.strokes.single.id;
      d.beginErase();
      expect(
        d.eraseWhole(const Offset(400, 390), const Offset(400, 410), 5),
        isTrue,
      );
      d.finishErase(cancel: false);
      expect(d.strokes, isEmpty);
      await d.undo();
      expect(d.strokes.single.id, id);
      d.redo();
      expect(d.strokes, isEmpty);
      await d.undo();
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      expect(api.doc['revision'], greaterThan(0));
      await fixture.close(t);
      final reopened = await fixture.open(t, api, resetPreferences: false);
      final DocumentModel restored = reopened.currentState!.document!;
      expect(restored.strokes.single.id, id);
      expect(restored.canUndo, isFalse);
      await fixture.close(t);
    },
  );
}
