import 'dart:math' as math;
import 'dart:ui';

/// Filters only real samples. Extrapolation consumes the direction and speed
/// estimates but has no way to feed forecast coordinates back into the filter.
class PenMotion {
  Offset _last = Offset.zero, _direction = Offset.zero;
  Duration _time = Duration.zero;
  double _reach = 0;
  double _velocity = 0;
  double pressure(double raw, double weight) {
    if (weight <= 0) return raw;
    // Blend the device signal with a low-pass velocity estimate. The value
    // recorded in InkPoint is the final sample, never recomputed on replay.
    final simulated = .25 + .7 / (1 + _velocity / 580);
    return (raw + (simulated - raw) * weight).clamp(0, 1);
  }

  void reset(Offset first, Duration time) {
    _last = first;
    _time = time;
    _velocity = 0;
    _direction = Offset.zero;
    _reach = 0;
  }

  double response(Offset actual, Duration time, double zoom, double smoothing) {
    final step = (actual - _last) * zoom;
    final micros = (time - _time).inMicroseconds;
    final speed =
        step.distance * 1e6 / (micros > 0 ? micros.clamp(1000, 64000) : 8333);
    _velocity += (speed.clamp(0, 4500) - _velocity) * .42;
    _last = actual;
    _time = time;
    if (step.distance < .18) {
      _reach = 0;
      return 1 - smoothing * .8;
    }
    final direction = step / step.distance;
    final turn = _direction == Offset.zero ? 1.0 : _dot(_direction, direction);
    _direction = direction;
    // Drop predictions at reversals and on slow stops. A shallow turn
    // shortens the horizon, as does a low instantaneous speed.
    _reach = speed < 65
        ? 0
        : math.min(48.0, speed * .013) * ((turn - .45) / .5).clamp(0.0, 1.0);
    final follow = ((speed - 90) / 1200).clamp(0.0, 1.0);
    return turn < .45 ? 1 : 1 - smoothing * (.84 - .82 * follow);
  }

  static double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;

  /// Coordinates here are screen pixels relative to the real tip.
  bool accepts(Offset offset, Offset previous) {
    if (_reach == 0 || !offset.isFinite || offset.distance > _reach) {
      return false;
    }
    final along = _dot(offset, _direction);
    return along > _dot(previous, _direction) && along >= offset.distance * .8;
  }
}
