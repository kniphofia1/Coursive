import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/physics.dart';

/// The controller's value is elapsed seconds. All three axes therefore have
/// one clock, including when a target changes between two vsyncs.
class CameraFlight extends Simulation {
  CameraFlight({
    required this.origin,
    required this.target,
    required double zoom,
    required double targetZoom,
    required this.focus,
    this.frequency = 31,
    Offset velocity = Offset.zero,
    double logVelocity = 0,
  }) : _log = math.log(zoom),
       _targetLog = math.log(targetZoom) {
    // Preserve momentum toward a new goal, bounded by the no-overshoot
    // condition for a critically damped spring. A reversal brakes immediately.
    double limit(double speed, double delta) => speed * delta <= 0
        ? 0
        : delta.sign * math.min(speed.abs(), delta.abs() * frequency);
    final delta = target - origin;
    _velocity = Offset(
      limit(velocity.dx, delta.dx),
      limit(velocity.dy, delta.dy),
    );
    _logVelocity = limit(logVelocity, _targetLog - _log);
  }

  final Offset focus, origin, target;
  final double frequency, _log, _targetLog;
  late final Offset _velocity;
  late final double _logVelocity;

  double _decay(double t) => math.exp(-frequency * t);
  Offset get _slope => (origin - target) * frequency + _velocity;
  double get _logSlope => (_log - _targetLog) * frequency + _logVelocity;
  Offset world(double t) => target + (origin - target + _slope * t) * _decay(t);
  double zoom(double t) =>
      math.exp(_targetLog + (_log - _targetLog + _logSlope * t) * _decay(t));
  Offset velocity(double t) =>
      (_velocity - _slope * (t * frequency)) * _decay(t);
  double logVelocity(double t) =>
      (_logVelocity - _logSlope * t * frequency) * _decay(t);

  @override
  double x(double time) => time;
  @override
  double dx(double time) => 1;
  @override
  bool isDone(double time) =>
      (world(time) - target).distance * math.exp(_targetLog) < .05 &&
      ((_log - _targetLog + _logSlope * time) * _decay(time)).abs() < .000025;
}

/// Windows drivers can report logical pixels or notches. Only quantized
/// single-axis events take the notch curve. Fractional input stays 1:1.
double wheelSteps(Offset delta) {
  if (delta.dx != 0 || !delta.isFinite || delta.dy == 0) return 0;
  for (final unit in const [120, 100, 60, 48]) {
    if (delta.dy % unit == 0) return (delta.dy / unit).clamp(-6.0, 6.0);
  }
  return 0;
}

typedef CameraView = (Offset, double);

CameraView? centeredCardView(Rect bounds, Rect area) {
  if (bounds.isEmpty || area.isEmpty) return null;
  final zoom = math
      .min(area.width / bounds.width, area.height / bounds.height)
      .clamp(.05, 1.25);
  return (area.center - bounds.center * zoom, zoom);
}

/// Plain values only. Each controller keeps a separate trail per document.
class ViewTrail {
  final _back = <CameraView>[], _forward = <CameraView>[];
  Duration? _lastInput;
  void _push(List<CameraView> stack, CameraView view) {
    if (stack.lastOrNull == view) return;
    if (stack.length == 32) stack.removeAt(0);
    stack.add(view);
  }

  void remember(CameraView view, {Duration? continuous}) {
    final previous = _lastInput;
    _lastInput = continuous;
    if (continuous != null &&
        previous != null &&
        continuous - previous < const Duration(milliseconds: 300)) {
      return;
    }
    if (_back.lastOrNull == view) return;
    _push(_back, view);
    _forward.clear();
  }

  bool canVisit(CameraView current, bool forward) =>
      (forward ? _forward : _back).any((item) => item != current);

  CameraView? visit(CameraView current, {required bool forward}) {
    final from = forward ? _forward : _back;
    _lastInput = null;
    while (from.isNotEmpty) {
      final next = from.removeLast();
      if (next == current) continue;
      _push(forward ? _back : _forward, current);
      return next;
    }
    return null;
  }
}
