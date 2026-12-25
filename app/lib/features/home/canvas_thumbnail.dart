import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/organic_shapes.dart';

class CanvasDeskThumbPainter extends CustomPainter {
  CanvasDeskThumbPainter({
    required this.scheme,
    required this.cardCount,
    required this.seed,
    required this.lecture,
    required this.lift,
  });
  final ColorScheme scheme;
  final int cardCount, seed;
  final bool lecture;
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    final s = scheme;
    final r = Offset.zero & size;
    canvas.drawRect(r, Paint()..color = s.surfaceContainerHigh);
    // A faint grid of dots, like the canvas itself.
    final dot = Paint()..color = s.outlineVariant.withValues(alpha: 0.55);
    for (var x = 9.0; x < size.width; x += 13) {
      for (var y = 9.0; y < size.height; y += 13) {
        canvas.drawCircle(Offset(x, y), 0.9, dot);
      }
    }
    // A soft organic wash in one corner.
    final rnd = math.Random(seed);
    final wash = size.height * 1.1;
    canvas.save();
    canvas.translate(
      rnd.nextBool() ? size.width - wash * 0.55 : -wash * 0.45,
      size.height - wash * 0.5,
    );
    canvas.drawPath(
      shapePath(
        shapeRadii(OrganicShape.cookie7),
        Offset.zero & Size.square(wash),
        rotation: rnd.nextDouble(),
      ),
      Paint()..color = s.primaryContainer.withValues(alpha: 0.7),
    );
    canvas.restore();

    final n = cardCount <= 0 ? 1 : math.min(cardCount, 4);
    final fills = [
      s.surfaceContainerLowest,
      s.secondaryContainer,
      s.tertiaryContainer,
      s.primaryContainer,
    ];
    final rects = <RRect>[];
    for (var i = 0; i < n; i++) {
      final w = size.width * (0.3 + rnd.nextDouble() * 0.16);
      final h = size.height * (0.28 + rnd.nextDouble() * 0.16);
      final x =
          size.width * 0.08 +
          (size.width * 0.84 - w) * ((i + rnd.nextDouble() * 0.6) / n);
      final y =
          size.height * 0.12 + (size.height * 0.68 - h) * rnd.nextDouble();
      final depth = 0.5 + i * 0.35;
      final rr = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, y - lift * 4 * depth, w, h),
        const Radius.circular(7),
      );
      rects.add(rr);
      // Shadow grows as the card rises.
      canvas.drawRRect(
        rr.shift(Offset(0, 1.5 + lift * 3 * depth)),
        Paint()
          ..color = s.shadow.withValues(alpha: 0.10 + lift * 0.08)
          ..maskFilter = MaskFilter.blur(
            BlurStyle.normal,
            2 + lift * 3 * depth,
          ),
      );
      canvas.drawRRect(rr, Paint()..color = fills[i % fills.length]);
      // A heading bar and a line of text on each card.
      final bar = i == 0 && lecture ? s.tertiary : s.primary;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rr.left + 7, rr.top + 7, rr.width * 0.5, 4.5),
          const Radius.circular(2.25),
        ),
        Paint()..color = bar.withValues(alpha: 0.8),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rr.left + 7, rr.top + 16, rr.width * 0.68, 3.5),
          const Radius.circular(1.75),
        ),
        Paint()..color = s.outline.withValues(alpha: 0.35),
      );
    }
    // A hand-drawn thread through the cards.
    if (rects.length > 1) {
      final ink = Paint()
        ..color = s.primary.withValues(alpha: 0.55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      final path = Path()
        ..moveTo(rects.first.center.dx, rects.first.bottom - 4);
      for (final rr in rects.skip(1)) {
        final p = path.getBounds().bottomRight;
        path.cubicTo(
          p.dx + 16,
          p.dy + 18,
          rr.left - 14,
          rr.bottom + 10,
          rr.center.dx,
          rr.bottom - 4,
        );
      }
      canvas.drawPath(path, ink);
    }
  }

  @override
  bool shouldRepaint(CanvasDeskThumbPainter o) =>
      o.scheme != scheme ||
      o.cardCount != cardCount ||
      o.seed != seed ||
      o.lift != lift ||
      o.lecture != lecture;
}
