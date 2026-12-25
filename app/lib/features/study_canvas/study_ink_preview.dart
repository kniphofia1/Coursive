import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'canvas_ports.dart';
import 'study_ink_cluster.dart';

/// Mounted inside the drawer's overlay; only the four handles take hits.
class InkPreview extends StatelessWidget {
  const InkPreview(this.owner, this.ink, this.onChange, {super.key});
  final CanvasScope owner;
  final InkCluster ink;
  final ValueChanged<InkCluster> onChange;
  @override
  Widget build(BuildContext context) {
    final viewport = owner.viewport;
    final color = Theme.of(context).colorScheme.primary;
    return Positioned.fill(
      child: ListenableBuilder(
        listenable: Listenable.merge([viewport.cameraRevision, owner.document]),
        builder: (context, _) {
          final d = owner.document;
          if (d == null || ink.live(d).isEmpty) return const SizedBox.shrink();
          final r = Rect.fromPoints(
            viewport.toScreen(ink.bounds.topLeft),
            viewport.toScreen(ink.bounds.bottomRight),
          );
          final corners = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
          return Stack(
            children: [
              Positioned.fill(
                child: IgnorePointer(
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: .26, end: .09),
                    duration: const Duration(milliseconds: 420),
                    builder: (_, alpha, _) =>
                        CustomPaint(painter: _InkFrame(r, color, alpha)),
                  ),
                ),
              ),
              for (final (i, p) in corners.indexed)
                Positioned(
                  left: p.dx - 14,
                  top: p.dy - 14,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerMove: (event) {
                      final moving = p + event.delta;
                      final other = corners[(i + 2) % 4];
                      final next = Rect.fromPoints(
                        viewport.toWorld(moving),
                        viewport.toWorld(other),
                      );
                      if (next.shortestSide * d.zoom >= 12) {
                        onChange(ink.crop(next));
                      }
                    },
                    child: SizedBox.square(
                      dimension: 28,
                      child: Icon(Icons.circle, color: color, size: 14),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _InkFrame extends CustomPainter {
  _InkFrame(this.rect, this.color, this.alpha);
  final Rect rect;
  final Color color;
  final double alpha;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(rect, Paint()..color = color.withValues(alpha: alpha));
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6;
    final path = Path()..addRect(rect);
    for (final metric in path.computeMetrics()) {
      final stride = math.max(10.0, metric.length / 3000);
      for (double pos = 0; pos < metric.length; pos += stride) {
        canvas.drawPath(metric.extractPath(pos, pos + stride * .6), pen);
      }
    }
  }

  @override
  bool shouldRepaint(_InkFrame old) =>
      rect != old.rect || old.alpha != alpha || old.color != color;
}
