import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'organic_shapes.dart';

/// What a toast reports. It picks the icon, the colours and how long the
/// toast stays.
enum ToastKind { info, success, warning, error }

/// The colours of one kind of toast.
class ToastTone {
  const ToastTone(this.strong, this.container, this.onContainer);
  final Color strong, container, onContainer;

  static ToastTone of(ColorScheme cs, ToastKind kind) => switch (kind) {
    ToastKind.success => ToastTone(cs.primary, cs.primaryContainer, cs.onPrimaryContainer),
    ToastKind.warning => ToastTone(cs.tertiary, cs.tertiaryContainer, cs.onTertiaryContainer),
    ToastKind.error => ToastTone(cs.error, cs.errorContainer, cs.onErrorContainer),
    ToastKind.info => ToastTone(cs.secondary, cs.secondaryContainer, cs.onSecondaryContainer),
  };
}

/// Where [v] is between [a] and [b], from 0 to 1.
double _span(double v, double a, double b) => ((v - a) / (b - a)).clamp(0.0, 1.0);

/// The kind's mark, drawn rather than set from a font. Each kind has its own
/// M3 Expressive shape of glass, which morphs in from a circle and turns
/// into place while one ring pulses out. Then the glyph draws itself with a
/// gesture of its kind: the tick pops, the cross shakes, the exclamation
/// mark wobbles and the dot of the i hops. A custom icon pops in with a
/// wiggle instead.
class ToastBadge extends StatefulWidget {
  const ToastBadge({super.key, required this.kind, required this.tone, required this.still, this.icon});
  final ToastKind kind;
  final ToastTone tone;
  final bool still;
  final IconData? icon;

  static const size = 40.0;

  @override
  State<ToastBadge> createState() => _BadgeState();
}

class _BadgeState extends State<ToastBadge> with SingleTickerProviderStateMixin {
  late final _play = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void initState() {
    super.initState();
    if (widget.still) {
      _play.value = 1;
    } else {
      _play.forward();
    }
  }

  @override
  void dispose() {
    _play.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = widget.icon;
    return RepaintBoundary(
      child: SizedBox.square(
        dimension: ToastBadge.size,
        child: CustomPaint(
          painter: _BadgePainter(
            _play,
            kind: widget.kind,
            tone: widget.tone,
            dark: Theme.of(context).brightness == Brightness.dark,
            custom: icon != null,
          ),
          child: icon == null
              ? null
              : AnimatedBuilder(
                  animation: _play,
                  builder: (context, child) {
                    final v = _play.value;
                    final pop = Curves.easeOutBack.transform(_span(v, .2, .6));
                    final wiggle = _span(v, .55, 1);
                    return Opacity(
                      opacity: _span(v, .2, .3),
                      child: Transform.rotate(
                        angle: math.sin(wiggle * math.pi * 2) * .22 * (1 - wiggle),
                        child: Transform.scale(scale: math.max(pop, .01), child: child),
                      ),
                    );
                  },
                  child: Icon(icon, size: 19, color: widget.tone.onContainer),
                ),
        ),
      ),
    );
  }
}

class _BadgePainter extends CustomPainter {
  _BadgePainter(this.play, {required this.kind, required this.tone, required this.dark, required this.custom})
    : super(repaint: play);
  final Animation<double> play;
  final ToastKind kind;
  final ToastTone tone;
  final bool dark, custom;

  OrganicShape get _shape => custom
      ? OrganicShape.cookie9
      : switch (kind) {
          ToastKind.info => OrganicShape.cookie6,
          ToastKind.success => OrganicShape.sunny,
          ToastKind.warning => OrganicShape.softBurst,
          ToastKind.error => OrganicShape.cookie4,
        };

  @override
  void paint(Canvas canvas, Size size) {
    final v = play.value;
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2;
    final shape = _shape;
    final grow = Curves.easeOutBack.transform(_span(v, 0, .45));
    final morph = Curves.easeInOutCubic.transform(_span(v, .05, .55));
    final turn = -.9 * (1 - Curves.easeOutCubic.transform(_span(v, 0, .7)));
    final shake = kind == ToastKind.error && !custom ? _span(v, .6, 1) : 0.0;
    final dx = math.sin(shake * math.pi * 5) * 2.4 * (1 - shake);

    // One ring pulses out as the badge lands.
    final ring = _span(v, .15, .8);
    if (ring > 0 && ring < 1) {
      final e = Curves.easeOutCubic.transform(ring);
      canvas.drawPath(
        shapePath(
          shapeRadii(shape),
          Rect.fromCircle(center: c, radius: r * (.86 + .5 * e)),
          rotation: turn * .5,
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .5 + 1.5 * (1 - e)
          ..color = tone.strong.withValues(alpha: .45 * (1 - e)),
      );
    }

    canvas.save();
    canvas.translate(c.dx + dx, c.dy);
    canvas.scale(math.max(grow, .01));
    canvas.translate(-c.dx, -c.dy);
    final rect = Rect.fromCircle(center: c, radius: r * .86);
    final body = shapePath(morphRadii(OrganicShape.circle, shape, morph), rect, rotation: turn);
    // A soft shadow in the kind's colour lifts the badge off the glass.
    canvas.drawPath(
      body.shift(const Offset(0, 1.5)),
      Paint()
        ..color = tone.strong.withValues(alpha: dark ? .45 : .28)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3.5),
    );
    canvas.drawPath(
      body,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color.lerp(tone.container, Colors.white, dark ? .1 : .3)!,
            Color.lerp(tone.container, tone.strong, dark ? .28 : .22)!,
          ],
        ).createShader(rect),
    );
    // A sheen across the top, like the glass around it, and a lit rim.
    canvas.save();
    canvas.clipPath(body);
    canvas.drawOval(
      Rect.fromCenter(center: rect.topCenter + Offset(-r * .2, r * .3), width: r * 1.4, height: r * .8),
      Paint()
        ..color = Colors.white.withValues(alpha: dark ? .12 : .4)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.restore();
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: dark ? .25 : .7),
            tone.strong.withValues(alpha: .22),
          ],
        ).createShader(rect),
    );
    if (!custom) _glyph(canvas, c, r * .46, v);
    canvas.restore();
  }

  /// The kind's glyph in a box of ±[u] around [c], [v] into the animation.
  void _glyph(Canvas canvas, Offset c, double u, double v) {
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = u * .26
      ..color = tone.onContainer;
    final ink = Paint()..color = tone.onContainer;
    Offset at(double x, double y) => c + Offset(x, y) * u;
    void stroke(List<Offset> points, double progress) {
      if (progress <= 0) return;
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (final p in points.skip(1)) {
        path.lineTo(p.dx, p.dy);
      }
      for (final m in path.computeMetrics()) {
        canvas.drawPath(m.extractPath(0, m.length * progress), pen);
      }
    }

    void dot(Offset at, double scale) {
      if (scale > 0) canvas.drawCircle(at, u * .2 * scale, ink);
    }

    void around(Offset pivot, double angle, double scale, void Function() draw) {
      canvas.save();
      canvas.translate(pivot.dx, pivot.dy);
      canvas.rotate(angle);
      canvas.scale(scale);
      canvas.translate(-pivot.dx, -pivot.dy);
      draw();
      canvas.restore();
    }

    switch (kind) {
      case ToastKind.success:
        // The tick draws itself, then pops.
        final pop = math.sin(math.pi * _span(v, .7, .92));
        around(c, 0, 1 + .16 * pop, () {
          stroke([
            at(-.8, .05),
            at(-.25, .6),
            at(.85, -.55),
          ], Curves.easeInOutCubic.transform(_span(v, .3, .7)));
        });
      case ToastKind.error:
        // The cross strikes twice; the badge shakes after it.
        stroke([at(-.6, -.6), at(.6, .6)], Curves.easeOutCubic.transform(_span(v, .3, .5)));
        stroke([at(.6, -.6), at(-.6, .6)], Curves.easeOutCubic.transform(_span(v, .42, .62)));
      case ToastKind.warning:
        // The mark grows, its dot lands, and it wobbles for attention.
        final w = _span(v, .68, 1);
        around(at(0, .8), math.sin(w * math.pi * 3) * .24 * (1 - w), 1, () {
          stroke([at(0, -.85), at(0, .25)], Curves.easeOutCubic.transform(_span(v, .3, .56)));
          dot(at(0, .78), Curves.easeOutBack.transform(_span(v, .5, .68)));
        });
      case ToastKind.info:
        // The dot pops in, the stem grows under it, and the dot hops.
        final hop = math.sin(math.pi * _span(v, .7, .92));
        dot(at(0, -.72 - .35 * hop), Curves.easeOutBack.transform(_span(v, .3, .48)));
        stroke([at(0, -.15), at(0, .8)], Curves.easeOutCubic.transform(_span(v, .42, .68)));
    }
  }

  @override
  bool shouldRepaint(_BadgePainter old) =>
      old.kind != kind ||
      old.custom != custom ||
      old.dark != dark ||
      old.tone.strong != tone.strong ||
      old.tone.container != tone.container ||
      old.tone.onContainer != tone.onContainer;
}
