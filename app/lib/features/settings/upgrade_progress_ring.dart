import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/organic_shapes.dart';

/// A slowly turning organic shape that changes form with each step, ringed
/// by the overall progress.
class UpgradeProgressRing extends StatefulWidget {
  const UpgradeProgressRing({super.key, required this.shape, required this.fraction});
  final OrganicShape shape;
  final double fraction;

  @override
  State<UpgradeProgressRing> createState() => _HeroState();
}

class _HeroState extends State<UpgradeProgressRing> with TickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 28),
  );
  late final AnimationController _morph = AnimationController(vsync: this, duration: Motion.long4, value: 1);
  late OrganicShape _from = widget.shape, _to = widget.shape;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _spin.stop() : _spin.repeat();
  }

  @override
  void didUpdateWidget(UpgradeProgressRing old) {
    super.didUpdateWidget(old);
    if (widget.shape != _to) {
      _from = _to;
      _to = widget.shape;
      _morph.duration = Motion.durationOf(context, Motion.long4);
      _morph.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    _morph.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: widget.fraction),
      duration: Motion.durationOf(context, const Duration(milliseconds: 900)),
      curve: Motion.emphasized,
      builder: (context, value, _) {
        final percent = (value * 100).floor();
        return Semantics(
          label: l10n.upgradeProgress,
          value: '$percent%',
          excludeSemantics: true,
          child: SizedBox.square(
            dimension: 136,
            child: CustomPaint(
              painter: _HeroPainter(
                repaint: Listenable.merge([_spin, _morph]),
                spin: _spin,
                morph: _morph,
                from: _from,
                to: _to,
                progress: value,
                fill: cs.primaryContainer,
                ring: cs.primary,
                track: cs.secondaryContainer,
              ),
              child: Center(
                child: Text.rich(
                  TextSpan(
                    text: '$percent',
                    children: [
                      TextSpan(
                        text: '%',
                        style: theme.textTheme.titleSmall?.copyWith(color: cs.onPrimaryContainer),
                      ),
                    ],
                  ),
                  style: theme.textTheme.headlineMedium?.copyWith(
                    color: cs.onPrimaryContainer,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _HeroPainter extends CustomPainter {
  _HeroPainter({
    required Listenable repaint,
    required this.spin,
    required this.morph,
    required this.from,
    required this.to,
    required this.progress,
    required this.fill,
    required this.ring,
    required this.track,
  }) : super(repaint: repaint);
  final Animation<double> spin, morph;
  final OrganicShape from, to;
  final double progress;
  final Color fill, ring, track;

  static const _stroke = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.shortestSide / 2 - _stroke / 2;
    final arc = Rect.fromCircle(center: c, radius: r);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    // M3 indicator: the track stops short of the active arc on both sides.
    const start = -math.pi / 2;
    final sweep = 2 * math.pi * progress;
    final gap = (_stroke * 2) / r;
    if (sweep + 2 * gap < 2 * math.pi) {
      final from = progress > 0 ? start + sweep + gap : start;
      final to = start + 2 * math.pi - (progress > 0 ? gap : 0);
      canvas.drawArc(arc, from, to - from, false, paint..color = track);
    }
    if (progress > 0) canvas.drawArc(arc, start, sweep, false, paint..color = ring);

    final t = Curves.easeInOutCubicEmphasized.transform(morph.value);
    final body = Rect.fromCircle(center: c, radius: r - _stroke - 8);
    canvas.drawPath(
      shapePath(morphRadii(from, to, t), body, rotation: spin.value * 2 * math.pi),
      Paint()..color = fill,
    );
  }

  @override
  bool shouldRepaint(_HeroPainter o) =>
      o.progress != progress ||
      o.from != from ||
      o.to != to ||
      o.fill != fill ||
      o.ring != ring ||
      o.track != track;
}
