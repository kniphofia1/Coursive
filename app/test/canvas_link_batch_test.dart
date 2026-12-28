import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:coursive/features/study_canvas/study_agent_ui.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_ink.dart';

void main() {
  testWidgets(
    'disjoint links retain antialiasing and paint order around overlaps, labels and curves',
    (t) async {
      const stage = Rect.fromLTWH(-50.5, -60.25, 1100, 600);
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      final chrome = StudyChrome.of(t.element(find.byType(Scaffold)));
      final d = sheet();
      addTearDown(d.dispose);
      final zoom = ValueNotifier(1.0);
      addTearDown(zoom.dispose);

      void edge(
        String id,
        Offset start,
        Offset end, {
        String direction = 'forward',
        int color = 0,
        bool label = false,
      }) {
        final vertical = start.dx == end.dx;
        for (final p in [start, end].indexed) {
          final rect = Rect.fromCenter(
            center:
                p.$2 +
                (vertical ? const Offset(0, 10) : const Offset(10, 0)) *
                    (p.$1 == 0 ? -1 : 1),
            width: 20,
            height: 20,
          );
          d.cards.add(
            StudyCard(
              id: '$id-${p.$1}',
              layer: 'main',
              type: 'text',
              rect: rect,
            ),
          );
        }
        d.connections.add(
          StudyConnection(
            id,
            '$id-0',
            '$id-1',
            label ? 'label' : '',
            direction: direction,
            color: color,
            fromEdge: vertical ? StudyCardEdge.bottom : StudyCardEdge.right,
            toEdge: vertical ? StudyCardEdge.top : StudyCardEdge.left,
            showLabel: label,
          ),
        );
      }

      for (var i = 0; i < 5; i++) {
        final a = Offset(i * 190.25 + 10.375, 40.5);
        edge('row$i', a, a + const Offset(75.125, 0));
      }
      edge('overlap', const Offset(4, 40.5), const Offset(85, 40.5));
      edge(
        'none',
        const Offset(250.25, 180.75),
        const Offset(390.75, 180.75),
        direction: 'none',
      );
      edge('cross', const Offset(305, 40), const Offset(305, 240));
      edge('down', const Offset(665, 62), const Offset(665, 244));
      edge(
        'color',
        const Offset(360.25, 210),
        const Offset(489.5, 210),
        color: 0xb0808010,
      );
      edge(
        'short',
        const Offset(360.25, 299),
        const Offset(383, 299),
        direction: 'both',
      );
      edge('selected', const Offset(65, 235), const Offset(543, 235));
      edge(
        'label',
        const Offset(235, 234),
        const Offset(485, 234),
        label: true,
      );
      edge('curve', const Offset(375, 276), const Offset(817, 316));
      edge('hidden', const Offset(12, 364), const Offset(614, 364));
      // Left-going arrows use the same cached metric, including its orientation.
      for (var i = 0; i < 2; i++) {
        final y = 355.0 + 38 * i;
        d.cards.addAll([
          for (final x in [910.0, 770.0])
            StudyCard(
              id: 'r$i-$x',
              layer: 'main',
              type: 'text',
              rect: Rect.fromLTWH(x, y, 20, 20),
            ),
        ]);
        d.connections.add(
          StudyConnection(
            'r$i',
            'r$i-910.0',
            'r$i-770.0',
            '',
            fromEdge: StudyCardEdge.left,
            toEdge: StudyCardEdge.right,
          ),
        );
      }
      final group = CanvasConnectionPainter(
        d,
        stage,
        null,
        zoom,
        chrome,
        'selected',
        false,
        'hidden',
        passages: (d.connections.toList(), []),
      );
      final individual = [
        for (final edge in d.connections)
          CanvasConnectionPainter(
            d,
            stage,
            null,
            zoom,
            chrome,
            'selected',
            false,
            'hidden',
            passages: ([edge], []),
          ),
      ];
      Future<Uint8List> render(
        Iterable<CanvasConnectionPainter> painters,
      ) async {
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawColor(const Color(0xffece6e4), BlendMode.src);
        canvas.translate(1.375, 2.25);
        canvas.scale(d.zoom * 1.75);
        for (final p in painters) {
          p.paint(canvas, stage.size);
        }
        final picture = recorder.endRecording();
        final image = await picture.toImage(1660, 732);
        final bytes = (await image.toByteData())!.buffer.asUint8List();
        image.dispose();
        picture.dispose();
        return bytes;
      }

      final sample = TestRecordingCanvas();
      CanvasConnectionPainter(
        d,
        stage,
        null,
        zoom,
        chrome,
        null,
        false,
        null,
        passages: (d.connections.take(5).toList(), []),
      ).paint(sample, stage.size);
      final draws = sample.invocations.where(
        (call) =>
            const {#drawLine, #drawPath}.contains(call.invocation.memberName),
      );
      expect(draws.length, ui.ImageFilter.isShaderFilterSupported ? 2 : 10);
      await t.runAsync(() async {
        for (final z in [.11, .317, .955, 1.0]) {
          zoom.value = d.zoom = z;
          final expected = await render(individual);
          final actual = await render([group]);
          final pixels = actual.buffer.asUint32List();
          expect(pixels.any((p) => p != pixels.first), isTrue);
          expect(
            group.visibleRoutes.keys,
            d.connections.map((it) => it.id).where((id) => id != 'hidden'),
          );
          expect(group.labelRects, sameLabels(individual));
          for (final p in individual) {
            for (final route in p.visibleRoutes.entries) {
              expect(
                group.routeFor(route.key)?.geometry,
                same(route.value.geometry),
              );
            }
          }
          var changed = 0;
          for (int i = 0; i < expected.length; i++) {
            if (actual[i] != expected[i]) changed++;
          }
          expect(changed, 0, reason: 'different color bytes at zoom $z');
        }
      });
    },
  );
}

List<Rect> sameLabels(List<CanvasConnectionPainter> painters) => [
  for (final p in painters) ...p.labelRects,
];
