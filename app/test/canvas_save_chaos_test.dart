import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:coursive/features/study_canvas/canvas_arrangement.dart';
import 'package:coursive/features/study_canvas/study_arrangement.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart' show sheet;

StudyStroke _line(
  String id,
  double width, {
  int count = 2,
  String anchor = '',
}) => StudyStroke(
  id: id,
  layer: 'main',
  color: 0xff35698a,
  anchor: anchor,
  width: width,
  points: [
    for (var i = 0; i < count; i++)
      InkPoint(Offset(160 + 200.0 * i / (count - 1), 210), .6),
  ],
);

void main() {
  test('a color edit leaves scaled nib sizes and samples intact', () async {
    final d = sheet()..strokes.addAll([_line('fine', .1), _line('wide', 200)]);
    addTearDown(d.dispose);
    final before = d.strokes.toList();
    d.checkpointTransform([], before);
    const bounds = Rect.fromLTWH(0, 0, 600, 500);
    d.transformInk({'fine', 'wide'}, bounds, bounds, color: 0xff008877);
    for (final (i, s) in d.strokes.indexed) {
      expect(s.color, 0xff008877);
      expect(s.points, same(before[i].points));
      expect(s.width, before[i].width);
    }
    await d.undo();
    expect(d.strokes, before);
    d.redo();
    expect(d.strokes.map((s) => s.width), [.1, 200.0]);
  });

  test(
    'legacy pen chunks never claim another object ID or exceed its byte limit',
    () {
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'page-0',
            type: 'text',
            layer: 'main',
            rect: const Rect.fromLTWH(0, 0, 360, 300),
          ),
        )
        ..strokes.addAll([
          _line('ink', 3, count: 131),
          _line('ink-64', 2),
          _line('page', 1, count: 70),
          _line('笔' * 33, 2, count: 72),
        ]);
      addTearDown(d.dispose);
      final copy = StudyDocument.fromJson(d.json());
      addTearDown(copy.dispose);
      final ids = [
        ...copy.cards.map((c) => c.id),
        ...copy.strokes.map((s) => s.id),
      ];
      expect(ids.toSet(), hasLength(ids.length));
      expect(ids.every((id) => utf8.encode(id).length <= 100), isTrue);
      for (final s in copy.strokes) {
        expect(copy.strokeById(s.id), same(s));
      }
      final again = StudyDocument.fromJson(copy.json());
      addTearDown(again.dispose);
      expect(again.strokes.map((s) => s.id), copy.strokes.map((s) => s.id));
    },
  );

  test('at the stroke limit a partial cut cannot strand a document above the limit', () {
    final d = sheet()..strokes.add(_line('to-cut', 3));
    addTearDown(d.dispose);
    const sample = InkPoint(Offset(850, 850), .8);
    d.strokes.addAll([
      for (var i = 1; i < 30000; i++)
        StudyStroke(
          id: 'dot$i',
          layer: 'main',
          points: const [sample],
          color: 0xff123456,
          width: 1,
        ),
    ]);
    d.beginErase();
    final cut = d.erase(const Offset(250, 200), const Offset(250, 220), 4);
    d.finishErase(cancel: false);
    expect(cut, isFalse);
    expect(d.cutLimited, isTrue);
    expect(d.strokes, hasLength(30000));
    expect(d.debugUndoDepth, 0);
    d.beginErase();
    expect(d.cutLimited, isFalse);
    expect(
      d.eraseWhole(const Offset(250, 200), const Offset(250, 220), 4),
      isTrue,
    );
    d.finishErase(cancel: false);
    expect(d.strokes, hasLength(29999));
  });

  test(
    'interpolated endpoints are counted even with very few physical strokes',
    () {
      final d = sheet()..strokes.add(_line('to-cut', 3));
      addTearDown(d.dispose);
      const sample = InkPoint(Offset(800, 800), .9);
      d.strokes.add(
        StudyStroke(
          id: 'dense',
          layer: 'main',
          tool: 'highlighter',
          points: List.filled(499998, sample),
          color: 0xff445566,
          width: 12,
        ),
      );
      d.beginErase();
      expect(
        d.erase(const Offset(250, 200), const Offset(250, 220), 4),
        isFalse,
      );
      d.finishErase(cancel: false);
      expect(d.cutLimited, isTrue);
      expect(d.inkPointCount, 500000);
      expect(d.debugUndoDepth, 0);
    },
  );

  test(
    'mixed edits and repeated recovery produce valid standalone snapshots',
    () async {
      const seed = int.fromEnvironment('CANVAS_SEED', defaultValue: 190612);
      final random = Random(seed);
      // Optional cross-check with the daemon. Never replace an existing file.
      final path = Platform.environment['COURSIVE_CANVAS_CASES'];
      final cases = path == null
          ? null
          : (File(
              path,
            )..createSync(exclusive: true)).openSync(mode: FileMode.append);
      if (cases != null) addTearDown(cases.closeSync);
      for (var batch = 0; batch < 24; batch++) {
        var d = sheet()
          ..cards.addAll([
            for (final id in ['a', 'b'])
              StudyCard(
                id: id,
                type: 'text',
                layer: 'main',
                title: '👨‍👩‍👧‍👦' * 3,
                rect: Rect.fromLTWH(id == 'a' ? 100 : 660, 120, 410, 271),
                rotation: random.nextDouble(),
              ),
          ])
          ..connections.add(
            StudyConnection('ink-64', 'a', 'b', '👨‍👩‍👧‍👦' * 38),
          )
          ..strokes.addAll([
            _line(
              'ink',
              .2 + random.nextDouble() * 140,
              anchor: 'a',
              count: batch == 0 ? 66 : 2,
            ),
            _line('free', 22),
          ]);
        for (var step = 0; step < 16; step++) {
          final why = 'seed=$seed batch=$batch step=$step';
          final target = random.nextBool() ? 'a' : 'b';
          final pivot = d.cardById(target)!.rect.center;
          switch (random.nextInt(8)) {
            case 0:
              d.rotateSelection({target}, {}, pivot);
            case 1:
              arrangeSelection(
                d,
                {'a', 'b'},
                Arrangement.values[random.nextInt(Arrangement.values.length)],
                strokeIds: {'free'},
              );
            case 2:
              await d.undo();
            case 3:
              d.redo();
            case 4:
              final s = StudyTransformSession(d, {target}, {}, pivot: pivot);
              s.previewCorner(
                random.nextInt(4),
                Offset(
                  random.nextDouble() * 600 - 300,
                  random.nextDouble() * 600 - 300,
                ),
              );
              s.commit();
              s.dispose();
            default:
              final s = StudyTransformSession(
                d,
                {target},
                {'free'},
                pivot: pivot,
              );
              s.preview(
                scale: pow(10, random.nextDouble() * 6 - 3).toDouble(),
                angle: random.nextDouble() * pi,
                translation: Offset(
                  random.nextDouble() * 320 - 160,
                  random.nextDouble() * 360 - 180,
                ),
              );
              if (random.nextInt(6) == 0) s.cancel();
              s.commit();
              s.dispose();
          }
          final data = jsonEncode(d.saveSnapshot());
          final snapshot = jsonDecode(data) as Map;
          for (final card in snapshot['objects']) {
            for (final axis in ['w', 'h']) {
              expect(card[axis], inInclusiveRange(24, 100000), reason: why);
            }
            expect(
              card['content_scale'] ?? 1,
              inInclusiveRange(.05, 20),
              reason: why,
            );
          }
          for (final stroke in snapshot['strokes']) {
            expect(stroke['width'], inInclusiveRange(.1, 200), reason: why);
          }
          expect(
            d.cardById(d.strokeById('ink')!.anchor),
            isNotNull,
            reason: why,
          );
          expect(d.connections.single.from, 'a', reason: why);
          cases?.writeStringSync('$data\n');
          if (step % 5 == 4) {
            d.dispose();
            d = StudyDocument.fromJson(snapshot);
          }
        }
        d.dispose();
      }
    },
  );
}
