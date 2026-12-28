import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/canvas_card_textures.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final count in [20, 150]) {
    test(
      'small projections leave native readers intact and reuse the same image in $count cards',
      () {
        final cards = List.generate(
          count,
          (i) => StudyCard(
            id: 'paper$i',
            layer: 'main',
            type: 'text',
            format: 'markdown',
            rect: Rect.fromLTWH(i * 500.0, 0, 440, 320),
            text: '## Title\n\nParagraph',
          ),
        );
        final pool = CanvasCardTextures()..begin(count);
        addTearDown(pool.clear);
        final initial = cards.take(count == 20 ? 12 : 16).toList();
        void show(
          Iterable<StudyCard> visible,
          double z, [
          Set<String> active = const {},
        ]) {
          pool.layout(visible, active, pixelRatio: 2.5, zoom: z);
          expect(pool.bytes, inInclusiveRange(0, CanvasCardTextures.byteLimit));
        }

        show(initial, 1);
        final target = initial.last;
        final original = pool.allocation(target);
        expect(original, isNotNull);
        expect(pool.cached(target), isFalse);
        expect(pool.image(target), isNull);
        final changes = ValueNotifier(0);
        addTearDown(changes.dispose);
        var redraws = 0;
        pool.watch(target, changes, () => redraws++);
        show(cards, .11);
        expect(pool.frozen(target), isTrue);
        expect(pool.samples(target) - 1, greaterThanOrEqualTo(.11 * 496 * 2.5));
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(const Color(0xff124677), BlendMode.src);
        final picture = recorder.endRecording();
        final image = picture.toImageSync(160, 120);
        pool.store(target, image);
        image.dispose();
        picture.dispose();
        final retained = pool.image(target);
        expect(retained, isNotNull);
        for (var i = 0; i < 10; i++) {
          show(initial, 1);
          expect(pool.frozen(target), isFalse);
          expect(pool.cached(target), isFalse);
          show(cards, .11);
          expect(pool.frozen(target), isTrue);
          expect(pool.image(target), same(retained));
          expect(pool.allocation(target), same(original));
        }
        show(initial, 1);
        changes.value++;
        expect(redraws, 1);
        show(cards, .11);
        expect(pool.cached(target), isFalse);
        expect(pool.image(target), isNull);
        expect(pool.allocation(target), isNull);
        changes.value++;
        expect(redraws, 1);
        pool.clear();
        expect(pool.bytes, 0);
        show(initial, 1);
        show(initial, .11, {target.id});
        expect(pool.allocation(target), isNull);
        expect(pool.cached(target), isFalse);
      },
    );
  }
  for (final count in [20, 150]) {
    test('projecting $count cards preserves resolution for later arrivals', () {
      final cards = List.generate(
        count,
        (i) => StudyCard(
          id: 'reader$i',
          layer: 'main',
          type: 'text',
          format: 'markdown',
          rect: Rect.fromLTWH(i * 500.0, 0, 440, 320),
          text: '## Notes',
        ),
      );
      final initial = cards.take(count == 20 ? 12 : 16).toList();
      final pool = CanvasCardTextures()..begin(count);
      final reference = CanvasCardTextures()..begin(count);
      addTearDown(pool.clear);
      addTearDown(reference.clear);
      pool.layout(initial, {}, pixelRatio: 2.5);
      // Keep the same overflow readers live to compare the space that
      // would be available without any projections for those readers.
      final live = {
        for (final c in initial)
          if (!pool.cached(c)) c.id,
      };
      expect(live, isNotEmpty);
      reference.layout(initial, live, pixelRatio: 2.5);
      for (final zoom in [.85, .65, .27, .11]) {
        final n = zoom > .8 ? initial.length + 1 : count;
        reference.layout(cards.take(n), live, pixelRatio: 2.5, zoom: zoom);
        pool.layout(cards.take(n), {}, pixelRatio: 2.5, zoom: zoom);
        for (final c in cards.take(n).skip(initial.length)) {
          if (!reference.cached(c)) continue;
          expect(pool.cached(c), isTrue, reason: c.id);
          expect(
            pool.samples(c),
            greaterThanOrEqualTo(reference.samples(c)),
            reason: c.id,
          );
        }
        expect(pool.bytes, inInclusiveRange(0, CanvasCardTextures.byteLimit));
      }
    });
  }
  for (final dpr in [2.0, 2.5]) {
    test('reopened low-zoom cards retain a native reader at $dpr DPR', () {
      final cards = List.generate(
        150,
        (i) => StudyCard(
          id: 'paper$i',
          type: 'text',
          layer: 'main',
          format: 'markdown',
          rect: Rect.fromLTWH(i * 500.0, 0, 440, 320),
          text: '## Notes',
        ),
      );
      final pool = CanvasCardTextures()..begin(cards.length);
      addTearDown(pool.clear);
      void show(int n, double zoom) {
        pool.layout(cards.take(n), {}, pixelRatio: dpr, zoom: zoom);
        expect(pool.bytes, inInclusiveRange(0, CanvasCardTextures.byteLimit));
      }

      show(150, .11);
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xff124677), BlendMode.src);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(1, 1);
      for (final card in cards) {
        pool.store(card, image);
      }
      image.dispose();
      picture.dispose();
      show(16, 1);
      show(36, .646);
      final resident = cards.take(36).map(pool.samples).toList();
      show(90, .417);
      expect(cards.take(36).map(pool.samples), resident);
      final returning = cards.skip(36).take(54);
      for (final card in returning) {
        expect(pool.allocation(card), isNotNull);
        expect(pool.frozen(card), isFalse);
      }
      show(150, .11);
      expect(returning.every(pool.frozen), isTrue);
      show(90, .417);
      expect(returning.any(pool.frozen), isFalse);
    });
  }
}
