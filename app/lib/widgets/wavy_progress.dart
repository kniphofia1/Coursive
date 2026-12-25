import 'dart:math' as math;

import 'package:flutter/material.dart';

/// M3 Expressive wavy linear progress: the active part is a sine wave that
/// crawls forward, then a gap, a flat track and a stop dot at the end. The
/// wave flattens as it starts and as it completes. Without [value] it is
/// indeterminate: wavy segments travel along the track. Flutter's
/// LinearProgressIndicator has no wavy form yet; geometry follows the M3
/// Expressive progress indicator spec (4 dp track, 3 dp amplitude, 40 dp
/// wavelength, 4 dp gap and stop).
class WavyProgress extends StatefulWidget {
  const WavyProgress({
    super.key,
    this.value,
    this.color,
    this.trackColor,
    this.strokeWidth = 4,
    this.amplitude = 3,
    this.wavelength = 40,
    this.semanticsLabel,
    this.semanticsValue,
  });

  /// 0 to 1, or null for indeterminate.
  final double? value;
  final Color? color, trackColor;
  final double strokeWidth, amplitude, wavelength;
  final String? semanticsLabel, semanticsValue;

  @override
  State<WavyProgress> createState() => _WavyProgressState();
}

class _WavyProgressState extends State<WavyProgress>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Reduced motion keeps the wave still; indeterminate still travels, slowly
    // being the only sign of work.
    if (!TickerMode.valuesOf(context).enabled ||
        (MediaQuery.disableAnimationsOf(context) && widget.value != null)) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final v = widget.value;
    return Semantics(
      label: widget.semanticsLabel,
      value:
          widget.semanticsValue ?? (v == null ? null : '${(v * 100).round()}%'),
      child: RepaintBoundary(
        child: SizedBox(
          height: widget.amplitude * 2 + widget.strokeWidth + 4,
          width: double.infinity,
          child: AnimatedBuilder(
            animation: _c,
            builder: (_, _) => CustomPaint(
              painter: _WavyPainter(
                value: v?.clamp(0.0, 1.0),
                t: _c.value,
                color: widget.color ?? cs.primary,
                track: widget.trackColor ?? cs.secondaryContainer,
                stroke: widget.strokeWidth,
                amplitude: widget.amplitude,
                wavelength: widget.wavelength,
                rtl: Directionality.of(context) == TextDirection.rtl,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WavyPainter extends CustomPainter {
  _WavyPainter({
    required this.value,
    required this.t,
    required this.color,
    required this.track,
    required this.stroke,
    required this.amplitude,
    required this.wavelength,
    required this.rtl,
  });
  final double? value;
  final double t, stroke, amplitude, wavelength;
  final Color color, track;
  final bool rtl;

  static const _gap = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    if (rtl) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    final mid = size.height / 2;
    final half = stroke / 2;
    final w = size.width;
    final line = Paint()
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true;
    final phase = t * math.pi * 2;

    Path wave(double from, double to, double amp) {
      final p = Path();
      for (var x = from; x <= to; x += 1) {
        final y = mid + amp * math.sin(x / wavelength * math.pi * 2 - phase);
        x == from ? p.moveTo(x, y) : p.lineTo(x, y);
      }
      return p;
    }

    final v = value;
    if (v == null) {
      // Two segments chase each other; the track fills what lies between.
      final segments = <(double, double)>[];
      for (final (offset, length) in const [(0.0, 0.42), (0.55, 0.22)]) {
        final head = ((t + offset) % 1.0) * (w + w * length);
        final from = math.max(half, head - w * length),
            to = math.min(w - half, head);
        if (to - from >= 1) segments.add((from, to));
      }
      segments.sort((a, b) => a.$1.compareTo(b.$1));
      var x = half;
      line.color = track;
      for (final (from, to) in segments) {
        final stop = from - _gap - stroke;
        if (stop > x) canvas.drawLine(Offset(x, mid), Offset(stop, mid), line);
        x = math.max(x, to + _gap + stroke);
      }
      if (x < w - half) {
        canvas.drawLine(Offset(x, mid), Offset(w - half, mid), line);
      }
      line.color = color;
      for (final (from, to) in segments) {
        canvas.drawPath(wave(from, to, amplitude), line);
      }
      return;
    }

    final end = half + (w - stroke) * v;
    // The wave grows in over the first tenth and settles flat at the end.
    final amp =
        amplitude *
        (v < .1
                ? v / .1
                : v > .95
                ? (1 - v) / .05
                : 1)
            .clamp(0.0, 1.0);
    final trackFrom = end + _gap + stroke;
    if (trackFrom < w - half) {
      canvas.drawLine(
        Offset(trackFrom, mid),
        Offset(w - half, mid),
        line..color = track,
      );
    }
    // The stop marks where the bar ends.
    if (v < 1) {
      canvas.drawCircle(Offset(w - half, mid), half, Paint()..color = color);
    }
    if (v > 0) canvas.drawPath(wave(half, end, amp), line..color = color);
  }

  @override
  bool shouldRepaint(_WavyPainter old) =>
      old.value != value ||
      old.t != t ||
      old.color != color ||
      old.track != track ||
      old.rtl != rtl;
}
