import 'dart:math' as math;
import 'dart:ui';

/// Translation of the paper in logical pixels per second. The quadratic
/// ramp starts at zero and remains bounded while a pointer is outside.
Offset edgeVelocity(Offset point, Size viewport) {
  if (!point.isFinite || viewport.isEmpty) return Offset.zero;
  double axis(double p, double extent) {
    final band = math.min(64.0, extent / 4);
    final depth = (1 - math.min(p, extent - p) / band).clamp(0.0, 1.0);
    return (p < extent / 2 ? 1 : -1) * depth * depth * 900;
  }

  return Offset(
    axis(point.dx, viewport.width),
    axis(point.dy, viewport.height),
  );
}
