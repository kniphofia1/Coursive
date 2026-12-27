import 'dart:async';
import 'dart:ui';

import 'package:flutter/scheduler.dart';

import 'study_shape.dart';

typedef _Sample = ({Offset point, int us, int count});

/// One screen-space dwell detector shared by canvas and page ink. Lengths
/// are indices into the actual trajectory, independent of the input rate.
class StudyShapeHold {
  static const dwell = Duration(milliseconds: 400);
  static const _radius = 9.0;
  final _window = <_Sample>[];
  Timer? _timer;
  Offset? _origin;
  int? _frozenCount;
  bool _outside = false, _retry = false;
  Offset? get settledTip => frozen ? _median(_window) : null;

  // The second attempt can use a better estimate of the final sample after
  // another 100 ms of sensor observations. Never mutate the freehand points.
  Offset? get retryTip => _retry ? settledTip : null;
  bool get frozen => _frozenCount != null;
  int fitCount(int count) => _frozenCount ?? count;

  /// Once stationary, wait for two outside observations before admitting
  /// motion again. The first may be a single spurious stylus report.
  bool suppress(Offset p) =>
      frozen && (!_outside || (p - _origin!).distance <= _radius);

  void observe(Offset point, Duration time, int count, bool Function() tryFit) {
    final previous = _window.lastOrNull;
    var now = time.inMicroseconds;
    if (previous != null && previous.us >= now) now = previous.us + 8333;
    final sample = (point: point, us: now, count: count);
    final far = _origin != null && (point - _origin!).distance > _radius;
    if (_origin == null || far && _outside) {
      _window.clear();
      _origin = point;
      _frozenCount = null;
      _outside = false;
      _arm(tryFit);
    } else {
      _outside = far;
    }
    _window.add(sample);
    while (_window.length > 32 || now - _window.first.us > 80000) {
      _window.removeAt(0);
    }
    if (frozen || _window.length < 6 || now - _window.first.us < 48000) return;
    // Sort only the bounded dwell window, never the entire stroke.
    final center = _median(_window);
    final radii = [for (final s in _window) (s.point - center).distance]
      ..sort();
    final n = _window.length ~/ 2;
    final delta = _median(_window.skip(n)) - _median(_window.take(n));
    final speed = delta.distance * 1e6 / (_window[n].us - _window.first.us);
    if (radii[(radii.length * .85).floor()] <= _radius && speed <= 90) {
      _origin = center;
      // Do not trim an intentional short hook entering the dwell window.
      // Keep everything up to the first sample in the settled inner cluster.
      _frozenCount = _window
          .firstWhere(
            (s) => (s.point - center).distance <= 2,
            orElse: () => _window.last,
          )
          .count;
    } else if (!far && speed > 90) {
      // A slow deliberate stroke can remain within the radius. Its filtered
      // direction still advances, unlike an isolated outlier or hand tremor.
      _origin = point;
      _arm(tryFit);
    }
  }

  Offset _median(Iterable<_Sample> points) {
    final x = [for (final s in points) s.point.dx]..sort();
    final y = [for (final s in points) s.point.dy]..sort();
    return Offset(x[x.length ~/ 2], y[y.length ~/ 2]);
  }

  void _arm(bool Function() tryFit) {
    _timer?.cancel();
    _retry = false;
    _timer = Timer(dwell, () {
      if (!tryFit()) {
        _timer = Timer(const Duration(milliseconds: 100), () {
          _retry = true;
          tryFit();
        });
      }
    });
  }

  void reset() {
    _timer?.cancel();
    _timer = null;
    _retry = false;
    _window.clear();
    _origin = null;
    _outside = false;
    _frozenCount = null;
  }
}

/// Presentation-only interpolation. Lifting during the animation always
/// commits the final geometry and never an intermediate frame.
class ShapeSnap {
  int? _frame;
  void cancel() {
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
  }

  void start(
    StudyShape shape,
    List<Offset> raw,
    void Function(List<Offset>) draw,
  ) {
    cancel();
    final from = StudyShape.transitionSource(raw);
    final to = shape.transitionTarget(from);
    Duration? start;
    void tick(Duration stamp) {
      _frame = null;
      final fraction = (stamp - (start ??= stamp)).inMicroseconds / 90000;
      if (fraction >= 1) {
        draw(shape.points);
        return;
      }
      final value = 1 - (1 - fraction) * (1 - fraction);
      draw([
        for (var i = 0; i < from.length; i++)
          Offset.lerp(from[i], to[i], value)!,
      ]);
      _frame = SchedulerBinding.instance.scheduleFrameCallback(tick);
    }

    draw(from);
    _frame = SchedulerBinding.instance.scheduleFrameCallback(tick);
  }
}

/// Require three quick direction reversals on the same axis. Ordinary
/// endpoint adjustments and small involuntary jitter should not cancel.
class ShapeWiggle {
  Offset? _extreme, _axis;
  Duration? _start;
  int _reversals = 0;

  void reset(Offset first) {
    _extreme = first;
    _axis = null;
    _start = null;
    _reversals = 0;
  }

  bool add(Offset p, Duration stamp) {
    if (_extreme == null ||
        _start != null && (stamp - _start!).inMilliseconds > 450) {
      reset(p);
      return false;
    }
    final delta = p - _extreme!;
    if (delta.distance > 55) {
      reset(p);
      return false;
    }
    if (_axis == null) {
      if (delta.distance >= 9) {
        _axis = delta / delta.distance;
        _start = stamp;
        _extreme = p;
      }
      return false;
    }
    final axis = _axis!;
    final along = axis.dx * delta.dx + axis.dy * delta.dy;
    final across = (axis.dx * delta.dy - axis.dy * delta.dx).abs();
    if (across > 16) {
      reset(p);
    } else if (along > 0) {
      _extreme = p;
    } else if (along <= -10) {
      _axis = -axis;
      _extreme = p;
      _reversals++;
    }
    return _reversals >= 3;
  }
}
