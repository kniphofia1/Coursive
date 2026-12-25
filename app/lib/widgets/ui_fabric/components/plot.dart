import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../theme/tokens.dart';
import '../fabric_chrome.dart';
import '../math_eval.dart';

String formatScalar(double? n) {
  if (n == null || !n.isFinite) return '—';
  return double.parse(n.toStringAsPrecision(6))
      .toString()
      .replaceFirst(RegExp(r'\.0$'), '');
}

List<Color> fabricPlotPalette(ColorScheme cs) => [
  cs.primary,
  cs.tertiary,
  cs.secondary,
  cs.error,
];

/// Numeric plugin series only. No script, expression or URL is evaluated.
class FabricSeries extends StatelessWidget {
  const FabricSeries(this.values, {super.key});
  final List<double> values;
  @override
  Widget build(BuildContext context) => _PlotFrame(
    height: 180,
    painter: FabricPlotPainter(
      PlotSamples.series(values),
      Theme.of(context).colorScheme,
      null,
      Theme.of(context).textTheme.labelSmall!,
    ),
  );
}

class PlotSamples {
  PlotSamples.series(List<double> values) {
    left = 0;
    right = math.max(1, values.length - 1).toDouble();
    curves.add(values.length == 1 ? [values.first, values.first] : values);
    final lo = values.reduce(math.min), hi = values.reduce(math.max);
    final pad = lo == hi ? math.max(1.0, lo.abs() * .1) : (hi - lo) * .1;
    // Padding can overflow a finite extreme; keep the default range then.
    final lower = lo - pad, upper = hi + pad;
    if (upper > lower && (upper - lower).isFinite) {
      bottom = lower;
      top = upper;
    }
  }

  PlotSamples(
    List<MathExpression> functions,
    Map<String, double> values,
    String domain,
    List<String> marks,
  ) {
    final limits = domain
        .split('..')
        .map((s) => double.tryParse(s.trim()))
        .toList();
    if (limits case [final double a, final double b]
        when a < b && (b - a).isFinite) {
      left = a;
      right = b;
    }
    final env = Map<String, double>.of(values);
    final ys = <double>[];
    for (final fn in functions) {
      final points = <double?>[];
      for (var i = 0; i < 240; i++) {
        env['x'] = x(i);
        final y = fn.evaluate(env);
        points.add(y);
        if (y != null) ys.add(y);
      }
      curves.add(points);
    }
    for (final mark in marks) {
      final pair = mark
          .replaceAll(RegExp(r'[()]'), '')
          .trim()
          .split(RegExp(r'[\s,，]+'));
      final x = double.tryParse(pair.first);
      if (x == null || !x.isFinite) continue;
      env['x'] = x;
      final y =
          double.tryParse(pair.elementAtOrNull(1) ?? '') ??
          functions.firstOrNull?.evaluate(env);
      if (y != null && y.isFinite) markers.add(Offset(x, y));
    }
    if (ys.isEmpty) return;
    ys.sort();
    final lo = ys[((ys.length - 1) * .05).floor()],
        hi = ys[((ys.length - 1) * .95).ceil()];
    final spread = hi - lo;
    if (!spread.isFinite) return;
    final pad = spread == 0 ? math.max(1.0, lo.abs() * .1) : spread * .1;
    final lower = (lo - ys.first > spread * 2 ? lo : ys.first) - pad;
    final upper = (ys.last - hi > spread * 2 ? hi : ys.last) + pad;
    if (upper > lower && (upper - lower).isFinite) {
      bottom = lower;
      top = upper;
    }
  }
  double left = -5, right = 5, bottom = -1, top = 1;
  final curves = <List<double?>>[];
  final markers = <Offset>[];
  double x(int i) => left + (right - left) * (i / 239);
}

/// Round tick positions for a range, about [count] of them.
({List<double> values, int digits}) plotTicks(
  double lo,
  double hi, [
  int count = 5,
]) {
  final range = hi - lo;
  if (!range.isFinite || range <= 0) return (values: [lo], digits: 0);
  final raw = range / count;
  final power = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
  final step = [
    1,
    2,
    2.5,
    5,
    10,
  ].map((m) => m * power).firstWhere((s) => s >= raw);
  final digits = math.max(
    0,
    -(math.log(step) / math.ln10).floor() + (step / power == 2.5 ? 1 : 0),
  );
  final values = <double>[];
  for (var v = (lo / step).ceil() * step; v <= hi + step * 1e-9; v += step) {
    values.add(v);
    if (values.length > 24) break;
  }
  return (values: values, digits: math.min(digits, 8));
}

String _tick(double v, int digits) {
  final s = v.abs() >= 1e6 || (v != 0 && v.abs() < 1e-4)
      ? v.toStringAsExponential(1)
      : v.toStringAsFixed(digits);
  return s == '-0' || RegExp(r'^-0\.0*$').hasMatch(s) ? s.substring(1) : s;
}

class _PlotFrame extends StatelessWidget {
  const _PlotFrame({required this.height, required this.painter});
  final double height;
  final CustomPainter painter;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(Space.xs, Space.md, Space.md, Space.sm),
    decoration: fabricInset(context),
    child: SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: painter),
    ),
  );
}

class FabricPlot extends StatefulWidget {
  const FabricPlot({
    super.key,
    required this.expressions,
    required this.values,
    required this.domain,
    required this.marks,
  });
  final List<MathExpression> expressions;
  final Map<String, double> values;
  final String domain;
  final List<String> marks;
  @override
  State<FabricPlot> createState() => _PlotState();
}

class _PlotState extends State<FabricPlot> {
  final _probe = ValueNotifier<double?>(null);
  @override
  void dispose() {
    _probe.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final samples = PlotSamples(
      widget.expressions,
      widget.values,
      widget.domain,
      widget.marks,
    );
    return RepaintBoundary(
      child: MouseRegion(
        onHover: (e) => _probe.value = e.localPosition.dx,
        onExit: (_) => _probe.value = null,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (e) => _probe.value = e.localPosition.dx,
          onHorizontalDragUpdate: (e) => _probe.value = e.localPosition.dx,
          child: _PlotFrame(
            height: 208,
            painter: FabricPlotPainter(
              samples,
              Theme.of(context).colorScheme,
              _probe,
              Theme.of(context).textTheme.labelSmall!,
              // The probe is measured on the frame; the canvas is inset.
              inset: Space.xs,
            ),
          ),
        ),
      ),
    );
  }
}

class FabricPlotPainter extends CustomPainter {
  FabricPlotPainter(
    this.data,
    this.colors,
    this.probe,
    this.labelStyle, {
    this.inset = 0,
  }) : super(repaint: probe);
  final TextStyle labelStyle;
  final PlotSamples data;
  final ColorScheme colors;
  final ValueNotifier<double?>? probe;
  final double inset;

  TextPainter _text(String text, Color color, {double? max}) => TextPainter(
    text: TextSpan(
      text: text,
      style: fabricFigures(labelStyle.copyWith(color: color)),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 1,
    ellipsis: '…',
  )..layout(maxWidth: max ?? double.infinity);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 40 || size.height < 40) return;
    final muted = colors.onSurfaceVariant;
    final ys = plotTicks(data.bottom, data.top, 4);
    final xs = plotTicks(data.left, data.right, size.width < 320 ? 4 : 6);
    final yLabels = [
      for (final v in ys.values) (v, _text(_tick(v, ys.digits), muted)),
    ];
    final gutter =
        yLabels.map((l) => l.$2.width).fold<double>(0, math.max) + Space.sm;
    final plot = Rect.fromLTRB(gutter, 0, size.width, size.height - 18);
    double sx(double x) =>
        plot.left + (x - data.left) / (data.right - data.left) * plot.width;
    double sy(double y) =>
        plot.top + (data.top - y) / (data.top - data.bottom) * plot.height;
    final grid = Paint()
      ..color = colors.outlineVariant.withValues(alpha: .55)
      ..strokeWidth = 1;
    for (final (v, label) in yLabels) {
      final y = sy(v);
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
      label.paint(
        canvas,
        Offset(gutter - Space.sm - label.width, y - label.height / 2),
      );
      label.dispose();
    }
    for (final v in xs.values) {
      final x = sx(v);
      canvas.drawLine(Offset(x, plot.top), Offset(x, plot.bottom), grid);
      final label = _text(_tick(v, xs.digits), muted);
      label.paint(
        canvas,
        Offset(
          (x - label.width / 2).clamp(0, size.width - label.width),
          plot.bottom + Space.xs,
        ),
      );
      label.dispose();
    }
    final axis = Paint()
      ..color = colors.outline
      ..strokeWidth = 1;
    if (data.left <= 0 && data.right >= 0) {
      canvas.drawLine(
        Offset(sx(0), plot.top),
        Offset(sx(0), plot.bottom),
        axis,
      );
    }
    if (data.bottom <= 0 && data.top >= 0) {
      canvas.drawLine(
        Offset(plot.left, sy(0)),
        Offset(plot.right, sy(0)),
        axis,
      );
    }
    final palette = fabricPlotPalette(colors);
    final yScale = data.top - data.bottom;
    canvas.save();
    canvas.clipRect(plot.inflate(1));
    for (final (n, curve) in data.curves.indexed) {
      final path = Path();
      double? last;
      for (final (i, y) in curve.indexed) {
        if (y == null || y < data.bottom - yScale || y > data.top + yScale) {
          last = null;
          continue;
        }
        final px = plot.left + i * plot.width / (curve.length - 1);
        final py = sy(y);
        if (!py.isFinite) {
          last = null;
          continue;
        }
        if (last == null || (last - py).abs() > plot.height) {
          path.moveTo(px, py);
        } else {
          path.lineTo(px, py);
        }
        last = py;
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = palette[n % palette.length]
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.25
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }
    void dot(Offset at, Color color) {
      canvas.drawCircle(at, 5.5, Paint()..color = colors.surface);
      canvas.drawCircle(at, 3.75, Paint()..color = color);
    }

    for (final p in data.markers) {
      final at = Offset(sx(p.dx), sy(p.dy));
      if (plot.contains(at)) dot(at, colors.tertiary);
    }
    canvas.restore();
    final cursor = probe?.value;
    if (cursor == null) return;
    final local = cursor - inset;
    final i = ((local - plot.left) / plot.width * 239).round().clamp(0, 239);
    final x = plot.left + i * plot.width / 239;
    canvas.drawLine(
      Offset(x, plot.top),
      Offset(x, plot.bottom),
      Paint()
        ..color = muted.withValues(alpha: .7)
        ..strokeWidth = 1,
    );
    final values = [for (final curve in data.curves) curve[i]];
    for (final (n, y) in values.indexed) {
      if (y != null && y >= data.bottom && y <= data.top) {
        dot(Offset(x, sy(y)), palette[n % palette.length]);
      }
    }
    final ink = colors.onInverseSurface;
    final lines = [
      _text('x = ${formatScalar(data.x(i))}', ink),
      for (final y in values) _text('y = ${formatScalar(y)}', ink),
    ];
    const pad = Space.sm, swatch = 8.0;
    final width =
        lines.map((l) => l.width).fold<double>(0, math.max) +
        pad * 2 +
        swatch +
        Space.xs;
    final height = lines.fold<double>(0, (a, l) => a + l.height) + pad * 2;
    var left = x + Space.md;
    if (left + width > size.width) left = x - Space.md - width;
    final box = Rect.fromLTWH(
      left.clamp(0, math.max(0, size.width - width)),
      plot.top + Space.xs,
      width,
      height,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(Corners.sm)),
      Paint()..color = colors.inverseSurface,
    );
    var top = box.top + pad;
    for (final (n, line) in lines.indexed) {
      if (n > 0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              box.left + pad,
              top + (line.height - swatch) / 2,
              swatch,
              swatch,
            ),
            const Radius.circular(2),
          ),
          Paint()..color = palette[(n - 1) % palette.length],
        );
      }
      line.paint(canvas, Offset(box.left + pad + swatch + Space.xs, top));
      top += line.height;
      line.dispose();
    }
  }

  @override
  bool shouldRepaint(FabricPlotPainter old) =>
      old.data != data ||
      old.colors != colors ||
      old.probe != probe ||
      old.labelStyle != labelStyle ||
      old.inset != inset;
}
