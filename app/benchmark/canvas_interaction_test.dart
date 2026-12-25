// Debug widget costs, including dispatch + one synthetic frame where noted.
// For display timings use canvas_frame_device.dart on a physical device.
import 'dart:math' as math;

import 'package:coursive/features/study_canvas/canvas_ink_pictures.dart';
import 'package:coursive/features/study_canvas/study_agent_ui.dart';
import 'package:coursive/features/study_canvas/study_canvas_paint.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_transform.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/support/dense_canvas.dart';
import '../test/support/study_canvas.dart' as fixture;

const _mouse = PointerDeviceKind.mouse;
const _center = Offset(760, 478);
const _frame = Duration(milliseconds: 8);

StudyDocument _scene(int count, {bool rotate = false}) {
  final d = StudyDocument()
    ..camera = Offset.zero
    ..zoom = 1;
  final random = math.Random(1947);
  for (var i = 0; i < count; i++) {
    d.cards.add(
      StudyCard(
        id: 'c$i',
        type: 'text',
        layer: 'main',
        text: '## Card $i\nRetained learning notes',
        source: 'fixture.md',
        rect: Rect.fromLTWH(140 + i % 3 * 455, 170 + i ~/ 3 * 360, 340, 245),
        positionLocked: rotate && i % 11 == 8,
        rotation: rotate ? random.nextDouble() * .8 : 0,
      ),
    );
  }
  return d;
}

class _Probe {
  int firstMicros = 0;
  int world = 0, cards = 0, readers = 0, pictures = 0, peak = 0, points = 0;
  void mount() {
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, built) {
      final w = element.widget;
      if (w is CanvasPinchWorldPreview) world++;
      if (w is KeyedSubtree &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('study-card/')) {
        cards++;
      }
      if (const {
        'SelectableText',
        'CanvasPDFBody',
        'CanvasPdf',
        '_SelectableMarkdownPassage',
        'StudyPaperReader',
        'StudyImageReader',
      }.contains(w.runtimeType.toString())) {
        readers++;
      }
      old?.call(element, built);
    };
    CanvasInkPictures.debugOnRecord = (n, p) {
      pictures++;
      peak = math.max(peak, n);
      points = math.max(points, p);
    };
    addTearDown(() {
      debugOnRebuildDirtyWidget = old;
      CanvasInkPictures.debugOnRecord = null;
    });
  }

  Future<void> run(
    String name,
    StudyDocument d,
    Future<void> Function(int) action, {
    int n = 32,
  }) async {
    final samples = <int>[];
    final before = d.debugUndoDepth;
    world = cards = readers = pictures = peak = points = 0;
    for (int i = 0; i < n + 5; i++) {
      final watch = Stopwatch()..start();
      await action(i);
      watch.stop();
      if (i == 0) firstMicros = watch.elapsedMicroseconds;
      if (i >= 5) samples.add(watch.elapsedMicroseconds);
    }
    if (const {
      'S1.pan',
      'S2.pan',
      'S1.drag',
      'S1.pen',
      'S2.pen',
      'S1.link',
    }.contains(name)) {
      expect((world, cards, readers), (0, 0, 0), reason: name);
    }
    if (name == 'S1.link' || name == 'S1.drag') expect(pictures, 0);
    if (name == 'S1.repeat') expect(d.debugUndoDepth, before + 1);
    if (name.startsWith('S6.')) expect(world, lessThanOrEqualTo(2));
    samples.sort();
    int p(double q) => samples[(n * q).ceil() - 1];
    debugPrint(
      'FEEL $name n=$n us=${p(.5)}/${p(.95)}/${p(.99)}/${samples.last} WCR=$world/$cards/$readers rec=$pictures peak=$peak/$points undo=$before->${d.debugUndoDepth}',
    );
  }
}

void main() {
  for (final heavy in [false, true]) {
    testWidgets('fixed pan, pinch and pen dense=$heavy', (t) async {
      final probe = _Probe()..mount();
      final source = heavy ? dense() : _scene(24);
      final key = await fixture.open(t, fixture.FixtureApi(source.json()));
      final d = key.currentState!.document!;
      await t.tap(find.byKey(const ValueKey('study-tool-pan')));
      await t.pumpAndSettle();
      Future<void> pad(
        String name,
        double Function(int) scale,
        double dx,
      ) async {
        final g = await t.createGesture(kind: PointerDeviceKind.trackpad);
        await g.panZoomStart(_center);
        await probe.run(name, d, (i) async {
          await g.panZoomUpdate(
            _center,
            pan: Offset(dx * i, -i * 0.25),
            scale: scale(i),
          );
          await t.pump(_frame);
        });
        final release = Stopwatch()..start();
        await g.panZoomEnd();
        await t.pumpAndSettle();
        release.stop();
        debugPrint(
          'MOTION $name firstUs=${probe.firstMicros} releaseThroughSettleUs=${release.elapsedMicroseconds}',
        );
      }

      await pad(heavy ? 'S2.pan' : 'S1.pan', (_) => 1, -1);
      if (!heavy) await pad('S1.pinch', (i) => 1 + .004 * i, 1.5);
      await t.tap(find.byKey(const ValueKey('study-tool-pen')));
      await t.pumpAndSettle();
      final count = d.strokes.length;
      await probe.run(heavy ? 'S2.pen' : 'S1.pen', d, (i) async {
        final g = await t.startGesture(
          Offset(660, 440 + i * 2.0),
          kind: PointerDeviceKind.stylus,
        );
        await g.moveBy(const Offset(36, 2));
        await g.up();
        await t.pump(_frame);
      });
      expect(d.strokes.length, count + 37);
      if (heavy) {
        await t.tap(find.byKey(const ValueKey('study-tool-pan')));
        await t.pumpAndSettle();
        await pad('S2.traverse', (_) => 1, -480);
        await pad('S6.threshold', (i) => [.29, .32, .35, .37][i % 4], 0);
        final start = d.zoom;
        await pad(
          'S6.extremes',
          (i) => [.05, .24, 1.0, 4.0, 8.0, 1.0][i % 6] / start,
          0,
        );
      }
      await fixture.close(t);
      source.dispose();
    });
  }
  testWidgets('card, connector and repeated key', (t) async {
    final source = _scene(24)
      ..strokes.add(
        StudyStroke(
          id: 'static',
          layer: 'main',
          width: 2,
          color: 0xff223344,
          points: const [
            InkPoint(Offset(600, 450), .5),
            InkPoint(Offset(612, 468), .6),
          ],
        ),
      );
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final probe = _Probe()..mount();
    final a = find.byKey(const ValueKey('study-card/c0'));
    Offset handle() => t.getTopLeft(a) + const Offset(84, 16);
    await t.tapAt(handle(), kind: _mouse);
    await t.pumpAndSettle();
    final g = await t.startGesture(handle(), kind: _mouse);
    await g.moveBy(const Offset(10, 7));
    await t.pump(_frame);
    await probe.run('S1.drag', d, (i) async {
      await g.moveBy(const Offset(1, 1));
      await t.pump(_frame);
    });
    await g.up();
    await t.pumpAndSettle();
    final link = await t.startGesture(
      t.getCenter(find.byKey(const ValueKey('study-card-link-right'))),
      kind: _mouse,
    );
    await probe.run('S1.link', d, (i) async {
      await link.moveBy(const Offset(2, 1));
      await t.pump(_frame);
    });
    await link.cancel();
    await t.pumpAndSettle();
    await probe.run('S1.repeat', d, (i) async {
      final event = KeyRepeatEvent(
        physicalKey: PhysicalKeyboardKey.arrowRight,
        logicalKey: LogicalKeyboardKey.arrowRight,
        timeStamp: _frame * i,
      );
      expect(key.currentState!.handleKey(event), isTrue);
      await t.pump(_frame);
    }, n: 45);
    await fixture.close(t);
    source.dispose();
  });
  test('crossing links', () async {
    final d = _scene(0);
    final rng = math.Random(1947);
    for (var i = 0; i < 64; i++) {
      d.cards.add(
        StudyCard(
          id: 'n$i',
          type: 'text',
          layer: 'main',
          rect: Rect.fromLTWH(i < 32 ? 0 : 1520, i % 32 * 32, 80, 24),
        ),
      );
    }
    for (var i = 0; i < 960; i++) {
      d.connections.add(
        StudyConnection(
          'l$i',
          'n${rng.nextInt(32)}',
          'n${32 + rng.nextInt(32)}',
          '',
        ),
      );
    }
    final probe = _Probe();
    var hits = 0;
    await probe.run('S3.hit', d, (i) async {
      if (connectionAt(d, Offset(790 + i % 15, 495 + i % 32)) != null) hits++;
    }, n: 64);
    expect(hits, 69);
    debugPrint('MOTION S3.hit firstUs=${probe.firstMicros}');
    await probe.run('S3.cold', d, (i) async {
      d.linkGeometry.clear();
      expect(connectionAt(d, Offset(790 + i % 15, 495 + i % 32)), isNotNull);
      expect(d.linkGeometry.length, lessThanOrEqualTo(d.linkGeometry.capacity));
    });
    await probe.run('S3.miss', d, (i) async {
      expect(connectionAt(d, Offset(800, -250 - i * 1.0)), isNull);
    });
    d.dispose();
  });
  test('rotated selection with locked exclusions', () async {
    for (final size in [1, 10, 50, 100]) {
      final d = _scene(size, rotate: true);
      final ids = {
        for (final c in d.cards)
          if (d.canTransformCard(c)) c.id,
      };
      await _Probe().run('S4.x$size', d, (i) async {
        final session = StudyTransformSession(d, ids, {}, pivot: Offset.zero)
          ..preview(translation: const Offset(1, 2));
        expect(session.commit(), true);
        session.dispose();
      });
      d.dispose();
    }
  });
  test('handwriting, continuous cuts', () async {
    final d = dense()..cards.clear();
    for (final stroke in d.strokes) {
      stroke.bounds;
    }
    d.beginErase();
    await _Probe().run('S5.cut', d, (i) async {
      final p = Offset(66 + i % 8 * 40, 140 + i ~/ 8 * 12);
      expect(d.erase(p, p + const Offset(1, 0), 2), true);
    }, n: 72);
    d.finishErase(cancel: false);
    expect(d.debugUndoDepth, 1);
    d.dispose();
  });
  testWidgets('dense continuous erase, four packets per frame', (t) async {
    final source = dense()
      ..cards.clear()
      ..camera = const Offset(420, 220);
    final key = await fixture.open(t, fixture.FixtureApi(source.json()));
    final d = key.currentState!.document!;
    final origin =
        t.getTopLeft(find.byKey(const ValueKey('study-input'))) + d.camera;
    final pen = await t.startGesture(
      origin + const Offset(65, 140),
      kind: PointerDeviceKind.invertedStylus,
    );
    await (_Probe()..mount()).run('S5.erase', d, (i) async {
      for (int j = 0; j < 4; j++) {
        final n = i * 4 + j, row = n ~/ 16;
        await pen.moveTo(
          origin +
              Offset(
                65 + 20.0 * (row.isEven ? n % 16 : 15 - n % 16),
                140 + row * 12.0,
              ),
        );
      }
      await t.pump(_frame);
    });
    await pen.up();
    await t.pump();
    expect(d.debugUndoDepth, 1);
    expect(d.strokeById('s0'), isNull);
    await fixture.close(t);
    source.dispose();
  });
  testWidgets('ink only', (t) async {
    final key = await fixture.open(t, fixture.FixtureApi(_scene(0).json()));
    final d = key.currentState!.document!;
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final pen = await t.startGesture(_center, kind: PointerDeviceKind.stylus);
    await (_Probe()..mount()).run('S5.ink', d, (i) async {
      await pen.moveBy(
        Offset(1, math.sin(i / 8) * 3),
        timeStamp: _frame * (i + 1),
      );
      await t.pump(_frame);
    }, n: 128);
    await pen.up();
    await t.pump();
    expect(d.strokes, isNotEmpty);
    await fixture.close(t);
  });
}
