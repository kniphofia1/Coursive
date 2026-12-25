import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../theme/tokens.dart';
import '../player/video_card_hold.dart';
import 'canvas_snap.dart';

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_selection_geometry.dart';

/// A source the quick composer will send.
ButtonStyle actionBarButtonStyle(BuildContext context, {Color? color}) =>
    canvasToolFeedback(context, color: color, alert: color != null).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size.zero),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    );

/// One action in the floating selection bar.
class CanvasBarAction extends StatelessWidget {
  const CanvasBarAction({
    super.key,
    this.label,
    this.color,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });
  final String? label;
  final Color? color;
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: TextButton(
      onPressed: onPressed,
      style: actionBarButtonStyle(
        context,
        color: color,
      ).copyWith(textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelSmall)),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16),
              if (label != null) ...[const SizedBox(width: 3), Text(label!)],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Keeps selection controls next to the visible selection and clear of other docks.
/// Based on tldraw's contextual toolbar (https://tldraw.dev/examples/contextual-toolbar)
/// and Material 3's floating toolbar (https://m3.material.io/components/toolbars/guidelines).
class CanvasFloatingLayout extends SingleChildLayoutDelegate {
  CanvasFloatingLayout(this.anchor, this.topInset, this.obstacles, {this.keepAbove = false});
  final Rect anchor;
  final double topInset;
  final bool keepAbove;

  /// Docks, the sidebar and other fixed controls it must not cover.
  final List<Rect> obstacles;
  static const gap = 8.0, edge = 12.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(
    Size(math.max(0, constraints.maxWidth - 2 * edge), math.max(0, constraints.maxHeight - 2 * edge)),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final viewport = Rect.fromLTRB(edge, topInset + edge, size.width - edge, size.height - edge);
    final free = studyFloatingPosition(
      anchor,
      keepAbove
          ? Rect.fromLTRB(
              viewport.left,
              viewport.top,
              viewport.right,
              math.min(viewport.bottom, anchor.top - gap),
            )
          : viewport,
      obstacles,
      childSize,
      gap: gap,
    );
    if (free != null) return free;
    final x = (anchor.center.dx - childSize.width / 2).clamp(
      edge,
      math.max(edge, size.width - childSize.width - edge),
    );
    final top = viewport.top, bottom = viewport.bottom;
    if (keepAbove) {
      // Near the window edge, keep the actions next to the top controls.
      final row = Rect.fromLTRB(viewport.left, top, viewport.right, math.min(bottom, top + childSize.height));
      return studyFloatingPosition(anchor, row, obstacles, childSize, gap: gap) ??
          Offset(x.toDouble(), math.min(top, math.max(0.0, size.height - childSize.height)));
    }
    var y = anchor.top - gap - childSize.height;
    if (y < top) y = anchor.bottom + gap;
    // Neither side has room: stay inside the window over the selection.
    if (y + childSize.height > bottom) {
      y = (anchor.top - gap - childSize.height).clamp(top, math.max(top, bottom - childSize.height));
    }
    return Offset(x.toDouble(), y);
  }

  @override
  bool shouldRelayout(CanvasFloatingLayout old) =>
      old.anchor != anchor ||
      old.topInset != topInset ||
      old.keepAbove != keepAbove ||
      !listEquals(old.obstacles, obstacles);
}

/// A short scale-and-fade as a floating control appears or changes mode.
class CanvasAppear extends StatelessWidget {
  const CanvasAppear({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    key: ValueKey(child.key),
    tween: Tween(begin: 0, end: 1),
    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : Motion.short4,
    curve: Motion.emphasizedDecelerate,
    builder: (_, t, child) => Opacity(
      opacity: t,
      child: Transform.scale(scale: .96 + .04 * t, alignment: Alignment.bottomRight, child: child),
    ),
    child: child,
  );
}

class CanvasInteractionFeedback extends CustomPainter {
  CanvasInteractionFeedback(this.state, Listenable repaint)
      : badgeStyle = Theme.of(state.context).textTheme.labelMedium!,
        super(repaint: repaint);
  final TextStyle badgeStyle;
  final CanvasScope state;
  @override
  void paint(Canvas canvas, Size size) {
    final s = state, d = s.document!;
    Offset screen(Offset p) => p * d.zoom + d.camera;
    final accent = state.chrome.accent;
    final line = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    void dash(Path path) {
      for (final metric in path.computeMetrics()) {
        for (var start = 0.0; start < metric.length; start += 10) {
          canvas.drawPath(metric.extractPath(start, math.min(start + 6, metric.length)), line);
        }
      }
    }

    void badge(String text, Offset at) {
      final label = TextPainter(
        text: TextSpan(text: text, style: badgeStyle.copyWith(color: state.chrome.paper,
          fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
        textDirection: TextDirection.ltr,
      )..layout();
      const padding = EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs);
      final width = label.width + padding.horizontal, height = label.height + padding.vertical;
      final start = Offset((at.dx - width / 2).clamp(0.0, math.max(0.0, size.width - width)),
          at.dy.clamp(0.0, math.max(0.0, size.height - height)));
      canvas.drawRRect(RRect.fromRectAndRadius(start & Size(width, height), const Radius.circular(Corners.sm)),
          Paint()..color = accent);
      label.paint(canvas, start + padding.topLeft);
      label.dispose();
    }

    final preview = s.edits.selectionTransform.boxPreview;
    if (preview != null && s.input.marquee != null) {
      final r = s.input.marquee!;
      final wash = Paint()..color = accent.withValues(alpha: .08);
      canvas.drawRect(Rect.fromPoints(screen(r.topLeft), screen(r.bottomRight)), wash);
      final visible = s.viewport.visibleWorld;
      for (final c in d.cardsById(preview.cards)) {
        if (!c.visualBounds.overlaps(visible)) continue;
        final outline = Path()..addPolygon(c.corners.map(screen).toList(), true);
        canvas.drawPath(outline, wash);
        canvas.drawPath(outline, line);
      }
      final gestures = <String>{};
      for (final id in preview.ink) {
        final stroke = d.strokeById(id);
        if (stroke == null) continue;
        gestures.add(stroke.gesture);
        final b = stroke.bounds;
        if (b.overlaps(visible)) {
          canvas.drawRect(Rect.fromPoints(screen(b.topLeft), screen(b.bottomRight)), wash);
        }
      }
      badge('${preview.cards.length + gestures.length}', screen(r.bottomRight) + const Offset(18, 8));
    }
    final drag = s.edits.selectionTransform.drag;
    if (drag != null) {
      if (drag.operation == DragOperation.copy) {
        dash(Path()..addRect(Rect.fromPoints(screen(drag.frame.topLeft), screen(drag.frame.bottomRight))));
      }
    }
    final guides = s.edits.selectionTransform;
    final alpha = guides.opacity;
    if (alpha > 0 && guides.guides.isNotEmpty) {
      final pen = Paint()..color = accent.withValues(alpha: alpha)..strokeWidth = 1.2;
      for (final guide in guides.guides) {
        final a = screen(guide.from), b = screen(guide.to);
        canvas.drawLine(a, b, pen);
        if (guide.length case final distance? when alpha >= .4) {
          final cap = a.dy == b.dy ? const Offset(0, 4) : const Offset(4, 0);
          canvas.drawLine(a - cap, a + cap, pen);
          canvas.drawLine(b - cap, b + cap, pen);
          final at = (a + b) / 2;
          if ((Offset.zero & size).contains(at)) badge('${distance.round()}', at + const Offset(0, -11));
        }
      }
    }
    final loop = s.input.erasing ? s.input.eraserLasso : s.input.lasso;
    if (loop.length > 1 && !(s.edits.lassoRectangle && !s.input.erasing)) {
      final path = Path()..addPolygon(loop.map(screen).toList(), s.input.erasing);
      if (s.input.erasing) {
        canvas.drawPath(path, Paint()..color = state.chrome.accentWash);
      }
      dash(path);
    } else {
      final r = s.input.marquee ?? (s.edits.selectionReady ? null : s.edits.sourceHighlight);
      if (r != null) {
        dash(Path()..addRect(Rect.fromPoints(screen(r.topLeft), screen(r.bottomRight))));
      }
    }
    if (s.edits.groupSelected && !s.edits.groupTransform && !s.transfer.snapshotting) {
      final points = s.edits.selectionPolygon.isEmpty
          ? s.edits.rectCorners(s.edits.selectionBounds!)
          : s.edits.selectionPolygon;
      final session = s.edits.selectionTransform.transformSession;
      dash(Path()..addPolygon([for (final point in points) screen(session?.project(point) ?? point)], true));
    }
    final cursor = s.input.eraserCursor;
    if (cursor != null &&
        (s.tools.activeTool == StudyTool.eraser || s.input.usingTemporaryEraser) &&
        s.tools.eraserMode != 'lasso') {
      canvas.drawCircle(
        cursor,
        s.input.cursorRadius,
        Paint()..color = state.chrome.paper.withValues(alpha: .24),
      );
      canvas.drawCircle(
        cursor,
        s.input.cursorRadius,
        Paint()
          ..color = state.chrome.paper
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      canvas.drawCircle(
        cursor,
        s.input.cursorRadius,
        Paint()
          ..color = state.chrome.inkSoft
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      if (s.input.usingTemporaryEraser) {
        canvas.drawCircle(cursor, 2, Paint()..color = accent);
      }
    }
  }

  @override
  bool shouldRepaint(CanvasInteractionFeedback old) => old.state != state || old.badgeStyle != badgeStyle;
}

/// A ring that fills under a finger resting on a card, so the hold that
/// lifts the card reads as deliberate rather than as a stall. It stays
/// hidden through the first moments, when most contacts become pans.
class CanvasHoldCue extends StatelessWidget {
  const CanvasHoldCue({super.key, required this.at});
  final ValueListenable<Offset?> at;

  static const double _size = 44;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Offset?>(
    valueListenable: at,
    builder: (context, p, _) => p == null
        ? const SizedBox.shrink()
        : Positioned(
            left: p.dx - _size / 2,
            top: p.dy - _size / 2,
            width: _size,
            height: _size,
            child: IgnorePointer(
              // A new hold starts a new fill.
              child: _HoldRing(key: ValueKey(p)),
            ),
          ),
  );
}

class _HoldRing extends StatefulWidget {
  const _HoldRing({super.key});
  @override
  State<_HoldRing> createState() => _HoldRingState();
}

class _HoldRingState extends State<_HoldRing> with SingleTickerProviderStateMixin {
  // Silent for the first quarter of the hold.
  static const _quiet = .25;
  late final _fill = AnimationController(vsync: this, duration: canvasCardHoldDelay)..forward();

  @override
  void dispose() {
    _fill.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return const SizedBox();
    final cs = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: _fill,
      builder: (context, _) {
        final t = ((_fill.value - _quiet) / (1 - _quiet)).clamp(0.0, 1.0);
        return Opacity(
          opacity: Motion.emphasizedDecelerate.transform((t * 4).clamp(0.0, 1.0)),
          child: CustomPaint(painter: _RingPainter(Motion.emphasized.transform(t), cs.primary, cs.surface)),
        );
      },
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t, this.ink, this.halo);
  final double t;
  final Color ink, halo;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2 - 3;
    final c = size.center(Offset.zero);
    // A soft disc keeps the ring legible over any material.
    canvas.drawCircle(c, r + 2, Paint()..color = halo.withValues(alpha: .55));
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = ink.withValues(alpha: .18),
    );
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r),
      -math.pi / 2,
      2 * math.pi * t,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..color = ink,
    );
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.t != t || o.ink != ink || o.halo != halo;
}
