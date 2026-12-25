import 'dart:math' as math;

import 'package:coursive/features/study_canvas/canvas_guides.dart';
import 'package:coursive/features/study_canvas/canvas_snap.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  for (final z in [.05, 1.0, 8.0]) {
    test('extend equal spacing past either end of a wide row at $z', () {
      Rect box(double x) => Rect.fromLTWH(x / z, 0, 500 / z, 130 / z);
      final targets = [box(0), box(540)];
      final snap = CanvasSnap(box(1800));
      var lookups = 0;
      Iterable<Rect> query(Rect area) {
        lookups++;
        if (area.width < 100 / z) expect(area.width * z, closeTo(20.02, .0001));
        return targets.where((r) => r.overlaps(area));
      }

      double at(double x) =>
          1800 +
          z * snap.update(Offset((x - 1800) / z, 0), z, query, shift: false).dx;
      expect(at(1075), closeTo(1080, .00001));
      expect(lookups, 2);
      expect(snap.marks.where((m) => m.length == 40 / z), hasLength(2));
      expect(at(1089), closeTo(1080, .00001));
      expect(at(1091), closeTo(1091, .00001));
      expect(at(-544), closeTo(-540, .00001));
      targets.removeLast();
      expect(at(-544), closeTo(-544, .00001));
    });
  }

  test('a flick weakens acquisition, slow correction restores it, bypass clears both locks', () {
    final snap = CanvasSnap(const Rect.fromLTWH(0, 0, 100, 80));
    const target = Rect.fromLTWH(300, 0, 100, 80);
    Offset move({bool enabled = true}) => snap.update(
      const Offset(196, 2),
      1,
      (_) => [target],
      shift: false,
      enabled: enabled,
    );
    snap.speed.sample(Offset.zero, Duration.zero);
    snap.speed.sample(const Offset(196, 2), const Duration(milliseconds: 12));
    expect(move().dx, 196);
    snap.speed.sample(const Offset(197, 2), const Duration(milliseconds: 32));
    expect(move(), const Offset(200, 0));
    expect(snap.marks.where((m) => m.length == 100), hasLength(2));
    expect(move(enabled: false), const Offset(196, 2));
    expect(snap.guides, isEmpty);
    expect(snap.marks, isEmpty);
  });
  test('two gaps stay equal in screen space and competing targets cannot steal a lock', () {
    final snap = CanvasSnap(const Rect.fromLTWH(0, 0, 100, 80));
    final targets = [
      const Rect.fromLTWH(0, 0, 100, 80),
      const Rect.fromLTWH(300, 0, 100, 80),
    ];
    expect(
      snap.update(const Offset(147, 0), 1, (_) => targets, shift: false).dx,
      150,
    );
    expect(snap.marks.where((m) => m.length == 50), hasLength(2));
    targets.add(const Rect.fromLTWH(158, 100, 100, 80));
    expect(
      snap
          .update(
            const Offset(158, 0),
            1,
            (_) => targets.reversed,
            shift: false,
          )
          .dx,
      150,
    );
  });
  test(
    'grip resolves both dimensions with hysteresis, fixed center and aspect',
    () {
      final snap = GripSnap();
      Size resize(
        Size raw, {
        bool proportional = false,
        bool centered = false,
        bool enabled = true,
      }) => snap.resolve(
        original: const Size(300, 200),
        raw: raw,
        minimum: const Size(240, 120),
        center: const Offset(150, 100),
        corner: 2,
        angle: 0,
        centered: centered,
        proportional: proportional,
        zoom: 1,
        enabled: enabled,
        neighbors: (_) => [const Rect.fromLTWH(455, 335, 360, 240)],
      );
      expect(resize(const Size(356, 236)), const Size(360, 240));
      expect(resize(const Size(369, 247)), const Size(360, 240));
      expect(snap.marks, hasLength(4));
      expect(resize(const Size(371, 253)), const Size(371, 253));
      expect(
        resize(const Size(362, 241), centered: true),
        const Size(360, 240),
      );
      final uniform = resize(const Size(353, 247), proportional: true);
      expect(uniform.aspectRatio, closeTo(1.5, 1e-6));
      expect(
        resize(const Size(362, 241), enabled: false),
        const Size(362, 241),
      );
    },
  );
  test('a rotated visual edge snaps without moving the opposite corner', () {
    const angle = .41;
    final d = sheet()
      ..cards.add(
        StudyCard(
          id: 'r',
          type: 'text',
          layer: 'main',
          rotation: angle,
          rect: const Rect.fromLTWH(200, 200, 320, 230),
        ),
      );
    addTearDown(d.dispose);
    final c = d.cards.single, snap = GripSnap();
    final s = StudyTransformSession(d, {'r'}, {}, pivot: c.corners.first);
    addTearDown(s.dispose);
    final right = c.visualBounds.right + 60 * math.cos(angle);
    s.previewCorner(
      2,
      Offset(math.cos(angle), math.sin(angle)) * 56,
      resolve: (raw, min) => snap.resolve(
        original: c.rect.size,
        raw: raw,
        minimum: min,
        center: c.rect.center,
        corner: 2,
        angle: angle,
        centered: false,
        proportional: false,
        zoom: 1,
        neighbors: (_) => [Rect.fromLTWH(right, 240, 220, 155)],
      ),
    );
    final moved = s.projectedCard(c);
    expect(moved.visualBounds.right, closeTo(right, 1e-6));
    expect((moved.corners.first - c.corners.first).distance, lessThan(1e-6));
  });
  testWidgets(
    'corner drag snaps, Alt and Shift keep center and aspect, Ctrl bypasses',
    (t) async {
      final source = sheet()
        ..cards.addAll([
          for (final (id, r) in [
            ('a', const Rect.fromLTWH(200, 220, 300, 200)),
            ('b', const Rect.fromLTWH(650, 220, 360, 240)),
          ])
            StudyCard(id: id, layer: 'main', type: 'text', rect: r),
        ]);
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      final d = key.currentState!.document!;
      await t.tapAt(
        t.getTopLeft(find.byKey(const ValueKey('study-card/a'))) +
            const Offset(80, 15),
        kind: PointerDeviceKind.mouse,
      );
      await t.pumpAndSettle();
      Future<void> resize(List<LogicalKeyboardKey> keys, Offset move) async {
        for (final k in keys) {
          await t.sendKeyDownEvent(k);
        }
        final grip = find.byKey(const ValueKey('study-resize-handle-2'));
        final g = await t.startGesture(
          t.getCenter(grip),
          kind: PointerDeviceKind.mouse,
        );
        await g.moveBy(move);
        await t.pump();
        await g.up();
        for (final k in keys.reversed) {
          await t.sendKeyUpEvent(k);
        }
        await t.pumpAndSettle();
      }

      await resize([], const Offset(56, 37));
      expect(d.cards.first.rect.size, const Size(360, 240));
      final center = d.cards.first.rect.center;
      await resize([
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.shiftLeft,
      ], const Offset(25, 12));
      expect(d.cards.first.rect.center, center);
      expect(d.cards.first.rect.size.aspectRatio, closeTo(1.5, 1e-6));
      await resize(
        [LogicalKeyboardKey.controlLeft],
        const Offset(359, 237) -
            (d.cards.first.rect.bottomRight - d.cards.first.rect.topLeft),
      );
      expect(d.cards.first.rect.width, closeTo(359, 1e-6));
      await fixture.close(t);
      source.dispose();
    },
  );
}
