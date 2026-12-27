import 'dart:math' as math;
import 'dart:ui';

import 'package:coursive/features/study_canvas/spatial_list.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_geometry.dart' show rotatedFrameBounds;
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('seeded card queries agree with paint bounds after moves and rotations', () {
    const seed = int.fromEnvironment('CANVAS_SEED', defaultValue: 3817);
    final random = math.Random(seed);
    final d = StudyDocument();
    addTearDown(d.dispose);
    for (var i = 0; i < 75; i++) {
      d.cards.add(StudyCard(
        id: 'r$i', type: 'text', layer: 'main',
        rect: Rect.fromLTWH((i%9-5)*512, (i~/9-4)*512, i%13==0?9100:350, i%13==0?11000:248),
        rotation: i*.17,
      ));
    }
    for (var step=0;step<1000;step++) {
      final card=d.cards[random.nextInt(d.cards.length)];
      final delta=step%13==0?2048.0:step%3==0?-2.5:1.0;
      card.rect=card.rect.shift(Offset(delta, -delta));
      if(step%7==0) card.rotation=(random.nextDouble()*2-1)*math.pi;
      final r = card.visualBounds;
      expect(rotatedFrameBounds(card.rect, card.rotation), r, reason: 'seed=$seed step=$step');
      final query=Rect.fromCircle(
        center: (step.isEven?r.topLeft:r.bottomRight)+Offset(random.nextDouble()*4-2,random.nextDouble()*4-2),
        radius:1,
      );
      expect(d.cardsIn(query),orderedEquals(d.cards.where((c)=>c.visualBounds.overlaps(query))),
        reason:'seed=$seed step=$step');
    }
  });

  test('a shift within the same grid cells refreshes hits and notifies attached edges', () {
    var rect=const Rect.fromLTWH(-500,-500,44,33);
    final grid=SpatialList<int>((value)=>'item',(_)=>rect)..add(1);
    final changed=<String>[];
    grid.boundsChanged=changed.add;
    rect=rect.shift(const Offset(15,0));
    grid.refresh('item');
    expect(changed,['item']);
    expect(grid.within(const Rect.fromLTWH(-499,-490,4,4)),isEmpty);
    expect(grid.within(const Rect.fromLTWH(-448,-490,4,4)),[1]);
  });

  test('a translation preserves the original frame edges and rotation exactly', () async {
    final d = StudyDocument();
    addTearDown(d.dispose);
    final cards = <String>{};
    for (var i = 1; i <= 40; i++) {
      cards.add('r$i');
      d.cards.add(StudyCard(
        id: 'r$i', layer: 'main', type: 'text', rotation: i * .017,
        rect: Rect.fromLTWH(853 + i / 3, 420 + i / 7, 380, 112),
      ));
    }
    final frames = [for (final c in d.cards) (c.rect, c.rotation)];
    const delta = Offset(50, 10);
    final s = StudyTransformSession(d, cards, {}, pivot: const Offset(810, 530))
      ..preview(translation: delta);
    addTearDown(s.dispose);
    expect(s.commit(), true);
    for (final (i, c) in d.cards.indexed) {
      expect(c.rotation, frames[i].$2);
      expect(c.rect, frames[i].$1.shift(delta));
    }
    await d.undo();
    expect([for (final c in d.cards) (c.rect, c.rotation)], frames);
  });

  test(
    'grid duplicates and explicit inclusions keep order across slot blocks',
    () {
      const area = Rect.fromLTWH(0, 0, 16, 16);
      Rect bounds(int i) => i % 5 == 0
          ? const Rect.fromLTWH(200, 200, 30, 30)
          : const Rect.fromLTWH(-7, -8, 24, 27);
      final index = SpatialList<int>((i) => 's$i', bounds, cellSize: 8)
        ..addAll(List.generate(161, (i) => i));
      const extra = ['s160', 's31', 's95', 's31', 's0', 'missing'];
      void check() {
        final slots = [
          for (var i = 0; i < index.length; i++)
            if (bounds(index[i]).overlaps(area) ||
                extra.contains('s${index[i]}'))
              i,
        ];
        expect(index.intersecting(area, include: extra), orderedEquals(slots));
        expect(
          index.within(area, include: extra),
          orderedEquals(slots.map((i) => index[i])),
        );
      }

      check();
      index.removeRange(1, 32);
      check();
      index.insertAll(31, List.generate(31, (i) => i + 1));
      check();
      index.setRange(0, index.length, index.reversed.toList());
      check();
      index.clear();
      check();
    },
  );

  test('sparse overview windows include negative seams and oversize geometry in paint order', () {
    final bounds = [
      const Rect.fromLTWH(-1000000, -1000000, 30, 30),
      const Rect.fromLTWH(-256, -129, 2, 2),
      const Rect.fromLTWH(-128, -128, 128, 128),
      const Rect.fromLTWH(-100000, -4, 200000, 8),
      const Rect.fromLTWH(128, 0, 128, 128),
      const Rect.fromLTWH(1000000, 1000000, 30, 30),
    ];
    final index = SpatialList<int>(
      (i) => 's$i',
      (i) => bounds[i],
      cellSize: 128,
    )..addAll(List.generate(bounds.length, (i) => i));
    for (final x in [-256.0, -255.9, -128.0, 0.0, 128.0, 256.0]) {
      final window = Rect.fromLTWH(x, -128, 8000, 5200);
      final expected = index.where((i) => bounds[i].overlaps(window)).toList();
      expect(index.within(window), orderedEquals(expected));
      expect(
        index.within(window, include: const ['s0', 's5']),
        orderedEquals([0, ...expected, 5]),
      );
    }
  });
  test('corner-only contact crosses a grid seam, a real gap stays empty', () {
    final d = StudyDocument();
    addTearDown(d.dispose);
    d.cards.add(
      StudyCard(
        id: 'at-seam',
        type: 'image',
        layer: 'main',
        rect: const Rect.fromLTWH(512, 512, 200, 200),
      ),
    );
    final r = const Rect.fromLTRB(400, 400, 512, 512);
    Iterable<StudyCard> hit(Rect box) => d.cardsInLasso([
      box.topLeft,
      box.topRight,
      box.bottomRight,
      box.bottomLeft,
    ], box);
    expect(hit(r).single.id, 'at-seam');
    expect(hit(r.shift(const Offset(-.01, 0))), isEmpty);
    d.cards.first.rect = d.cards.first.rect.shift(const Offset(-512, -512));
    expect(hit(r), isEmpty);
  });

  StudyCard card(int i) => StudyCard(
    id: 'c$i',
    type: 'text',
    layer: 'main',
    rect: Rect.fromLTWH((i % 35 - 10) * 520.0, (i ~/ 35 - 5) * 440.0, 460, 280),
  );
  StudyStroke stroke(int i) => StudyStroke(
    id: 's$i',
    layer: 'main',
    anchor: 'c${i % 1000}',
    color: 0xff000000,
    width: 3,
    points: [
      for (var j = 0; j < 16; j++)
        InkPoint(Offset(i % 35 * 501.0 + j, (i ~/ 35 % 30) * 440.0 + j), .5),
    ],
  );
  test(
    'bulk reordering rebinds geometry, anchors and adjacency across pages',
    () {
      final d = StudyDocument();
      addTearDown(d.dispose);
      d.cards.addAll(List.generate(129, card));
      d.strokes.addAll(List.generate(129, stroke));
      d.connections.addAll(
        List.generate(129, (i) => StudyConnection('e$i', 'c$i', 'c0', '')),
      );
      final before = d.cards[12].rect;
      d.cards.setRange(0, 129, d.cards.reversed.toList());
      d.strokes.setAll(0, d.strokes.reversed.toList());
      d.connections.setRange(0, 129, d.connections.reversed.toList());
      expect(d.cards[116].id, 'c12');
      expect(d.inkOnCard('c116').single.id, 's116');
      expect(d.connectionsFor(['c116']).single.id, 'e116');
      final moved = d.cardById('c116')!;
      moved.rect = before.shift(const Offset(0, 100000));
      expect(d.cardAt(moved.rect.center), same(moved));
      expect(d.connectionsIn(moved.rect).map((e) => e.id), contains('e116'));
      expect(d.inkPointCount, 129 * 16);
      expect(() => d.cards.setRange(0, 3, [card(500)]), throwsStateError);
      expect(d.cardById('c116'), same(moved));
    },
  );

  test('quarter turns undo just the mapped selection, preserving unrelated identity', () async {
    final d = StudyDocument();
    addTearDown(d.dispose);
    final untouched = card(2), neighbor = stroke(2), original = stroke(1);
    d.cards.addAll([card(1), untouched]);
    d.strokes.addAll([original, neighbor]);
    d.rotateSelection({'c1'}, {'s1'}, Offset.zero);
    expect(
      d.inkOnCard('c1').single.points.first.p,
      Offset(-original.points.first.p.dy, original.points.first.p.dx),
    );
    await d.undo();
    expect(d.inkOnCard('c1').single, same(original));
    expect(d.cards.first.quarterTurns, 0);
    expect(d.cardById('c2'), same(untouched));
    d.redo();
    expect(d.cards.first.quarterTurns, 1);
    expect(d.cardById('c2'), same(untouched));
    expect(d.strokeById('s2'), same(neighbor));
  });

  test(
    'ink tail and document history interleave across the 40-step limit',
    () async {
      final d = StudyDocument();
      addTearDown(d.dispose);
      d.cards.add(card(1));
      final states = [d.json()];
      for (int i = 0; i < 45; i++) {
        if (i % 5 == 0) {
          d.checkpoint();
          d.cards.first.title = 'v$i';
          d.changed();
        } else {
          d.addStroke(stroke(i));
        }
        states.add(d.json());
      }
      for (int i = 44; i >= 5; i--) {
        await d.undo();
        expect(d.json(), states[i]);
      }
      expect(d.canUndo, isFalse);
      for (int i = 6; i <= 45; i++) {
        d.redo();
        expect(d.json(), states[i]);
      }
      await d.undo();
      d.addStroke(stroke(70));
      expect(d.canRedo, isFalse);
      expect(d.strokeById('s70'), same(d.strokes.last));
    },
  );

  for (final count in [0, 60, 1000]) {
    test(
      'ordered canvas queries and adjacency match exhaustive results for $count cards',
      () async {
        final d = StudyDocument();
        addTearDown(d.dispose);
        d.cards.addAll(List.generate(count, card));
        d.strokes.addAll(List.generate(count * 10, stroke));
        for (var i = 0; i < count * 3; i++) {
          d.connections.add(
            StudyConnection(
              'e$i',
              'c${i % count}',
              'c${(i + 1 + i ~/ count) % count}',
              '',
            ),
          );
        }
        void verify() {
          for (final area in [
            const Rect.fromLTWH(-5400, -2400, 840, 900),
            const Rect.fromLTWH(0, 0, 1200, 760),
            const Rect.fromLTWH(3000, 1200, 960, 680),
            const Rect.fromLTWH(-1e9, -1e9, 2e9, 2e9),
          ]) {
            expect(
              d.cardsIn(area),
              d.cards.where((c) => c.visualBounds.overlaps(area)),
            );
            expect(
              d.inkIn(area),
              d.strokes.where((s) => s.bounds.overlaps(area)),
            );
            expect(
              d.connectionsIn(area),
              d.connections.where((link) {
                final a = d.cardById(link.from), b = d.cardById(link.to);
                return a != null &&
                    b != null &&
                    a.visualBounds
                        .expandToInclude(b.visualBounds)
                        // The fixed Bézier control reach is in world units.
                        // Only the painted stroke allowance scales with zoom.
                        .overlaps(area.inflate(math.max(120, 12 / d.zoom)));
              }),
            );
          }
          final ids = {'c0', 'c4', 'c8'};
          expect(
            d.connectionsFor(ids),
            d.connections.where(
              (c) => ids.contains(c.from) || ids.contains(c.to),
            ),
          );
          expect(
            d.selectedInk(ids, {'s1'}),
            d.strokes.where((s) => ids.contains(s.anchor) || s.id == 's1'),
          );
          expect(d.inkPointCount, d.strokes.length * 16);
        }

        verify();
        if (count == 0) return;
        d.checkpoint();
        d.cards.first
          ..rect = const Rect.fromLTWH(-50000, -200, 100000, 1000)
          ..rotation = .013;
        d.cards.insert(1, card(5000)..rect = d.cards.first.rect);
        expect(d.cardAt(const Offset(-12000, 0))?.id, 'c5000');
        expect(
          d.cardAt(Offset.zero),
          d.cards.lastWhere((c) => c.containsWorld(Offset.zero)),
        );
        d.connections[0] = d.connections[0].copy(from: 'c4', to: 'c8');
        d.connections.removeRange(2, 8);
        d.strokes.replaceRange(60, 145, [stroke(40000), stroke(40001)]);
        d.cards.removeAt(3);
        d.changed();
        verify();
        StudyTransformSession(d, {'c4', 'c8'}, {'s1'}, pivot: Offset.zero)
          ..preview(
            scale: 1.2,
            angle: math.pi / 3,
            translation: const Offset(44, 50),
          )
          ..commit();
        verify();
        await d.undo();
        verify();
        await d.undo();
        verify();
        d.redo();
        d.redo();
        verify();
      },
    );
  }
  test('random local mutations preserve slots, including changes across page seams', () {
    final random = math.Random(51), d = StudyDocument();
    addTearDown(d.dispose);
    final reference = List.generate(200, stroke);
    d.strokes = reference;
    for (var n = 0; n < 250; n++) {
      final start = random.nextInt(reference.length + 1);
      final end = math.min(start + random.nextInt(5), reference.length);
      final patch = List.generate(
        random.nextInt(6),
        (j) => stroke(300 + n * 6 + j),
      );
      reference.replaceRange(start, end, patch);
      d.strokes.replaceRange(start, end, patch);
      expect(d.strokes, reference);
      for (var i = 0; i < reference.length; i++) {
        if (d.strokeSlot(reference[i].id) != i) {
          fail('stale slot at iteration $n, index $i');
        }
      }
    }
  });
}
