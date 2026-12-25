import 'canvas_ports.dart';
import '../../theme/tokens.dart';

import 'dart:math' as math;


import 'package:flutter/material.dart';


class CanvasEvidencePainter extends CustomPainter {
  CanvasEvidencePainter(this.s)
    : super(
        repaint: Listenable.merge([
          s.viewport.cameraRevision,
          s.scene.revision,
          s.evidence.evidenceFocus,
          s.evidence.evidenceSweep,
          s.evidence.evidenceLanding,
        ]),
      );
  final CanvasScope s;

  @override
  void paint(Canvas canvas, Size size) {
    final evidence = s.evidence.evidenceFocus.value, d = s.document;
    if (evidence == null || d == null) return;
    final view = s.evidence.evidenceView(evidence);
    if (view.problem != null || view.bounds == null) return;
    final landing = s.evidence.evidenceLanding;
    // A followed citation stays lit while the eye settles, then fades.
    final fade = landing.value == 0
        ? 1.0
        : 1 - Curves.easeIn.transform(((landing.value - .65) / .35).clamp(0, 1));
    if (fade <= 0) return;
    final sweep = Motion.emphasizedDecelerate.transform(s.evidence.evidenceSweep.value);
    final accent = s.chrome.accent;
    Rect screen(Rect r) =>
        Rect.fromPoints(s.viewport.toScreen(r.topLeft), s.viewport.toScreen(r.bottomRight));
    final bounds = screen(view.bounds!);
    final visible = (Offset.zero & size).deflate(Space.sm);
    if (!visible.overlaps(bounds)) {
      _edge(canvas, visible, bounds, s.evidence.evidenceLocator(evidence), accent, fade);
      return;
    }
    if (view.rects.isEmpty) {
      // A whole card, or a page the card is not showing yet.
      final card = RRect.fromRectAndRadius(bounds.inflate(4), const Radius.circular(Corners.md));
      canvas.drawRRect(
        card,
        Paint()
          ..color = accent.withValues(alpha: .18 * fade)
          ..maskFilter = const MaskFilter.blur(BlurStyle.outer, 10),
      );
      canvas.drawRRect(
        card,
        Paint()
          ..color = accent.withValues(alpha: .8 * fade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
      if (view.page > 0) {
        _label(
          canvas,
          bounds.topRight + const Offset(-Space.sm, Space.sm),
          s.evidence.evidenceLocator(evidence),
          accent,
          fade,
          alignEnd: true,
        );
      }
      return;
    }
    final region = evidence['kind'] != 'exact_text';
    for (final r in view.rects.map(screen)) {
      final lit = Rect.fromLTWH(r.left - 2, r.top - 1, (r.width + 4) * sweep, r.height + 2);
      canvas.drawRRect(
        RRect.fromRectAndRadius(lit, const Radius.circular(3)),
        Paint()..color = accent.withValues(alpha: (region ? .1 : .24) * fade),
      );
      if (region) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(r.inflate(2), const Radius.circular(Corners.xs)),
          Paint()
            ..color = accent.withValues(alpha: .85 * fade)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  void _edge(Canvas canvas, Rect visible, Rect target, String text, Color accent, double fade) {
    final c = visible.center, t = target.center;
    final v = t - c;
    // Where the ray from the centre to the target leaves the visible area.
    final kx = v.dx == 0 ? double.infinity : (visible.width / 2 - 28) / v.dx.abs();
    final ky = v.dy == 0 ? double.infinity : (visible.height / 2 - 20) / v.dy.abs();
    final at = c + v * math.min(kx, ky);
    final angle = math.atan2(v.dy, v.dx);
    canvas.drawCircle(at, 14, Paint()..color = accent.withValues(alpha: .92 * fade));
    canvas.save();
    canvas.translate(at.dx, at.dy);
    canvas.rotate(angle);
    canvas.drawPath(
      Path()
        ..moveTo(5, 0)
        ..lineTo(-3, -4.5)
        ..lineTo(-3, 4.5)
        ..close(),
      Paint()..color = s.chrome.paper.withValues(alpha: fade),
    );
    canvas.restore();
    final end = v.dx > 0;
    _label(canvas, at + Offset(end ? -20 : 20, 0), text, accent, fade, alignEnd: end, middle: true);
  }

  void _label(
    Canvas canvas,
    Offset at,
    String text,
    Color accent,
    double fade, {
    bool alignEnd = false,
    bool middle = false,
  }) {
    if (text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: s.chrome.paper.withValues(alpha: fade),
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: 180);
    final box = Rect.fromLTWH(
      alignEnd ? at.dx - painter.width - 16 : at.dx,
      middle ? at.dy - (painter.height + 6) / 2 : at.dy,
      painter.width + 16,
      painter.height + 6,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(Corners.full)),
      Paint()..color = accent.withValues(alpha: .92 * fade),
    );
    painter.paint(canvas, box.topLeft + const Offset(8, 3));
    painter.dispose();
  }

  @override
  bool shouldRepaint(CanvasEvidencePainter old) => old.s != s;
}
