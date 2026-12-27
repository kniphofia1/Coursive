import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import '../../core/ink_curve.dart';
import '../../core/stylus_contact.dart';
import 'canvas_pen_motion.dart';
import 'study_document.dart';
import 'study_shape_hold.dart';

/// Fixed-length, read-only view. Prefixes live only for this gesture. The
/// optional prediction is display-only and never enters the committed points.
class _Samples extends ListBase<InkPoint> {
  _Samples(this.real, this.start, this.count, [this.forecast = const []]);
  final List<InkPoint> real, forecast;
  final int start, count;
  @override
  int get length => count + forecast.length;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  InkPoint operator [](int index) {
    RangeError.checkValidIndex(index, this);
    return index < count ? real[start + index] : forecast[index - count];
  }

  @override
  void operator []=(int index, InkPoint point) =>
      throw UnsupportedError('read only');
}

/// Owns the active samples and the pen settings captured at contact-down.
/// On commit the document receives this list and the next stroke gets a new one.
class CanvasInkGesture {
  List<InkPoint> points = [];
  final prefix = <StudyStroke>[];
  int _prefixEnd = 0;
  final prefixRevision = ValueNotifier(0);
  final press = PenPress();
  final hold = StudyShapeHold();
  final motion = PenMotion();
  final _curve = InkCurve();
  int _budget = 0;
  StudyBrush brush = const StudyBrush();
  StudyBrush get tailBrush => brush.section(_prefixEnd == 0, true);
  String anchor = '', tool = 'pen';
  double width = 3;
  int color = 0;
  Path? _marker;
  int _markerEnd = 0;

  void begin(
    StudyDocument d,
    InkPoint first, {
    required String surface,
    required StudyBrush preset,
    required double size,
    required int argb,
    required bool highlighter,
    Duration time = Duration.zero,
  }) {
    anchor = surface;
    brush = preset;
    width = size;
    color = argb;
    tool = highlighter ? 'highlighter' : 'pen';
    final remaining = 499900 - d.inkPointCount;
    _budget = highlighter
        ? remaining
        : math.min(remaining * 64 ~/ 65, (29999 - d.strokes.length) * 64);
    _curve.reset();
    motion.reset(first.p, time);
    points = [first];
    clearPrefix();
  }

  StudyStroke stroke(StudyDocument d, [List<InkPoint>? samples]) {
    // If the surface disappeared mid-contact, keep the real world samples
    // as free ink. A dangling anchor would invalidate the entire save.
    final target = anchor.isNotEmpty && d.cardById(anchor) == null
        ? ''
        : anchor;
    return StudyStroke(
      id: studyId(),
      layer: d.activeLayer,
      points: samples ?? points,
      color: color,
      width: width,
      brush: samples == null ? brush : brush.section(_prefixEnd == 0, false),
      tool: tool,
      anchor: target,
      page: d.inkPage(target),
    );
  }

  void append(
    StudyDocument d,
    Offset p,
    double pressure, {
    bool lift = false,
    Duration time = Duration.zero,
  }) {
    if (!p.isFinite || points.isEmpty) return;
    final previous = points.last;
    final response = lift
        ? 1.0
        : motion.response(p, time, d.zoom, brush.smoothing);
    final delta = (p - previous.p) * response;
    if (delta.distance < (lift ? .001 : .4) / d.zoom ||
        points.length >= _budget) {
      return;
    }
    if (tool == 'pen' && !lift) {
      pressure = motion.pressure(pressure, brush.velocityPressure);
    }
    _curve.append(
      previous.p,
      previous.p + delta,
      d.zoom,
      (position, t) {
        points.add(
          InkPoint(
            position,
            previous.pressure + (pressure - previous.pressure) * t,
          ),
        );
      },
      limit: _budget - points.length,
      maxStep: lift || tool == 'highlighter' ? double.infinity : 4,
    );
    if (lift || tool == 'highlighter') return;
    final old = _prefixEnd;
    while (points.length - _prefixEnd > 65) {
      prefix.add(stroke(d, _Samples(points, _prefixEnd, 65)));
      _prefixEnd += 64;
    }
    if (old != _prefixEnd) prefixRevision.value++;
  }

  List<InkPoint> tail(List<InkPoint> forecast) =>
      _Samples(points, _prefixEnd, points.length - _prefixEnd, forecast);

  /// Translucent ink must composite once. Extend only the real prefix, then
  /// append prediction to a temporary path so corrections leave no dark joins.
  Path? markerPath(List<InkPoint> forecast) {
    if (tool != 'highlighter' || points.isEmpty) return null;
    if (_marker == null) {
      final first = points.first.p;
      _marker = Path()..moveTo(first.dx, first.dy);
      _markerEnd = 1;
    }
    for (; _markerEnd < points.length; _markerEnd++) {
      final p = points[_markerEnd].p;
      _marker!.lineTo(p.dx, p.dy);
    }
    if (forecast.isEmpty) return _marker;
    final preview = Path.from(_marker!);
    for (final point in forecast) {
      preview.lineTo(point.p.dx, point.p.dy);
    }
    return preview;
  }

  void clearPrefix() {
    _marker = null;
    _markerEnd = _prefixEnd = 0;
    if (prefix.isEmpty) return;
    prefix.clear();
    prefixRevision.value++;
  }

  void clear() {
    press.reset();
    hold.reset();
    points = [];
    clearPrefix();
  }

  void dispose() {
    clear();
    prefixRevision.dispose();
  }
}
