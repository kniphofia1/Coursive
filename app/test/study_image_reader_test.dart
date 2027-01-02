import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/model/study_document.dart';
import 'package:coursive/l10n/l10n.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets('writes through a zoomed reader to a freely rotated and quarter-turned image', (t) async {
    final image = (await t.runAsync(() => createTestImage(width: 200, height: 100, cache: false)))!;
    final api = fixture.FixtureApi({});
    final provider = NetworkImage(api.fileUrl(''));
    PaintingBinding.instance.imageCache.putIfAbsent(
      provider,
      () => OneFrameImageStreamCompleter(SynchronousFuture(ImageInfo(image: image))),
    );
    final card = StudyCard(
      id: 'rotated',
      type: 'image',
      layer: 'main',
      rect: const Rect.fromLTWH(300, 420, 260, 420),
      quarterTurns: 1,
      rotation: .4,
    );
    api.doc = (sheet()..cards.add(card)).json();
    final doc = (await fixture.open(t, api)).currentState!.document!;
    await t.tap(find.byTooltip(l10n.studyOpenMaterial));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('study-image-annotate')), findsNothing);
    expect(find.byKey(const ValueKey('dock-pens')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('study-tool-pen')));
    await t.pumpAndSettle();
    final surface = find.byKey(const ValueKey('study-image-surface'));
    final before = t.getRect(surface);
    final left = await t.startGesture(before.center - const Offset(60, 0));
    final right = await t.startGesture(before.center + const Offset(60, 0));
    await left.moveBy(const Offset(-40, 0));
    await right.moveBy(const Offset(40, 0));
    await t.pump();
    await left.up();
    await right.up();
    await t.pumpAndSettle();
    final area = t.getRect(surface);
    expect(area.width, greaterThan(before.width));
    final start = area.center, end = start + Offset(area.width * .04, 0);
    const pointer = 52, kind = ui.PointerDeviceKind.stylus;
    await t.sendEventToBinding(
      PointerDownEvent(pointer: pointer, kind: kind, position: start, pressureMin: 0, pressure: .32),
    );
    await t.sendEventToBinding(
      PointerMoveEvent(pointer: pointer, kind: kind, position: end, delta: end - start, pressureMin: 0, pressure: .81),
    );
    await t.sendEventToBinding(PointerUpEvent(pointer: pointer, kind: kind, position: end));
    await t.pump();
    final stroke = doc.strokes.single;
    expect(stroke.anchor, card.id);
    expect(stroke.points.map((p) => p.pressure), [.32, .81]);
    final angle = card.rotation + math.pi / 2;
    final first = card.mapWorld(card.rect.center + const Offset(0, 18), angle);
    final last = first + Offset(math.cos(angle), math.sin(angle)) * (420 * .04);
    expect((stroke.points.first.p - first).distance, lessThan(.001));
    expect((stroke.points.last.p - last).distance, lessThan(.001));
    expect(doc.camera, Offset.zero);
    await t.tap(find.byKey(const ValueKey('study-tool-eraser')));
    await t.pumpAndSettle();
    await t.dragFrom(start, end - start, kind: ui.PointerDeviceKind.mouse);
    await t.pumpAndSettle();
    expect(doc.strokes, isEmpty);
    await t.tap(find.byTooltip('撤销'));
    await t.pump();
    expect(doc.strokes.single.id, stroke.id);
    await t.tap(find.byTooltip(l10n.studyRedo));
    await t.pumpAndSettle();
    expect(doc.strokes, isEmpty);
    await doc.undo();
    await t.tap(find.byKey(const ValueKey('study-tool-select')));
    await t.pumpAndSettle();
    await t.dragFrom(start, end - start, kind: ui.PointerDeviceKind.invertedStylus);
    expect(doc.strokes, isEmpty);
    await t.pumpWidget(const SizedBox());
    PaintingBinding.instance.imageCache.evict(provider);
  });
}
