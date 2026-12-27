import 'dart:math' as math;
import 'dart:ui';

/// Shape metadata is local to this contact. Documents still store plain ink.
class StudyShape {
  const StudyShape(this.kind, this.points);
  final String kind;
  final List<Offset> points;

  String get label => switch (kind) {
    'line' => '直线',
    'arc' => '圆弧',
    'circle' => '圆',
    'ellipse' => '椭圆',
    'triangle' => '三角形',
    'rectangle' => '矩形',
    'arrow' => '箭头',
    'curvedArrow' => '弯箭头',
    'polygon' => '多边形',
    _ => '四边形',
  };

  bool get _arrow => kind == 'arrow' || kind == 'curvedArrow';
  bool get _curve => kind == 'arc' || kind == 'curvedArrow';
  bool get _ellipse => kind == 'circle' || kind == 'ellipse';
  bool get _open => kind == 'line' || _curve || _arrow;
  Offset get _tip => points[points.length - (_arrow ? 4 : 1)];

  List<Offset> get handles {
    if (_open) return [points.first, _tip, if (_curve) points[_arcSteps ~/ 2]];
    if (_ellipse) return [for (var i = 0; i < 96; i += 24) points[i]];
    return points.sublist(0, points.length - 1);
  }

  int? handleAt(Offset point, double zoom) {
    // The dot has a four-pixel radius. Leave room for the outline and a
    // little pen error without stealing the next stroke beside the dot.
    var nearest = 6 / zoom;
    int? index;
    for (final (i, p) in handles.indexed) {
      final distance = (point - p).distance;
      if (distance < nearest) {
        nearest = distance;
        index = i;
      }
    }
    return index;
  }

  StudyShape moveHandle(int index, Offset target) {
    final start = points.first;
    if (_open) {
      final a = index == 0 ? target : start;
      final b = index == 1 ? _axisSnap(a, target) : _tip;
      if ((a - b).distance < .001) return this;
      Offset? control;
      if (_curve) {
        final mid = points[_arcSteps ~/ 2];
        control = index == 2
            ? target * 2 - (a + b) / 2
            : (a + b) / 2 +
                  _rotate(
                        mid * 2 - (start + _tip),
                        (b - a).direction - (_tip - start).direction,
                      ) *
                      ((b - a).distance / (_tip - start).distance);
      }
      final shaft = _shaft(a, b, control);
      if (!_arrow) return StudyShape(kind, shaft);
      final base = (points.last + points[points.length - 3]) / 2;
      final back = (base - _tip).distance;
      final side = (points.last - base).distance;
      final limit = math.min(1.0, (b - a).distance * .45 / back);
      return _withHead(
        shaft,
        control,
        back * limit,
        side * limit,
        _cross(_tip - base, points[points.length - 3] - base).sign,
      );
    }
    if (_ellipse) {
      final c = _bounds(points).center;
      final v = handles[index] - c;
      if (v.distanceSquared < .000001) return this;
      final factor = (_dot(target - c, v) / v.distanceSquared).clamp(.1, 10.0);
      return StudyShape('ellipse', [
        for (final p in points)
          p + v * ((factor - 1) * _dot(p - c, v) / v.distanceSquared),
      ]);
    }
    final next = points.toList()..[index] = target;
    next.last = next.first;
    return StudyShape(kind, next);
  }

  List<Offset> adjust(Offset heldAt, Offset target) {
    if (_open) {
      // The stylus ends on the last wing, not the arrow's actual tip.
      return moveHandle(1, _arrow ? _tip + (target - heldAt) : target).points;
    }
    final center = _bounds(points).center;
    final from = heldAt - center, to = target - center;
    if (from.distance < 1) return points;
    final scale = (to.distance / from.distance).clamp(.2, 5.0);
    final angle = to.direction - from.direction;
    return [
      for (final p in points) center + _rotate(p - center, angle) * scale,
    ];
  }

  /// Match path length and traversal direction before animating. A loop may
  /// start mid-edge, or on either side of a fitted ellipse's principal axis.
  List<Offset> transitionTarget(List<Offset> original) {
    if (_open) return _resample(points, original.length);
    final ring = _resample(points, original.length + 1)..removeLast();
    var first = 0;
    double distance(int i) => (ring[i] - original.first).distanceSquared;
    for (var i = 1; i < ring.length; i++) {
      if (distance(i) < distance(first)) first = i;
    }
    final direction = _area(original) * _area(ring) < 0 ? -1 : 1;
    return [
      for (var i = 0; i < ring.length; i++)
        ring[(first + i * direction) % ring.length],
    ];
  }

  static List<Offset> transitionSource(List<Offset> points) =>
      _resample(points, 96);
}

typedef _Fit = ({StudyShape shape, double cost});

/// Distances are in world units. Scores use the trace diameter and a small
/// screen-space noise floor, so zoom cannot promote a tiny mark into a shape.
StudyShape? recognizeStudyShape(List<Offset> input, {double zoom = 1}) {
  if (input.length < 3 ||
      input.length > 20000 ||
      !zoom.isFinite ||
      zoom <= 0 ||
      input.any((p) => !p.isFinite)) {
    return null;
  }
  final samples = _resample(_despike(input, zoom), 193);
  if (samples.length < 3) return null;
  final d = _bounds(samples).size.bottomRight(Offset.zero).distance;
  if (!d.isFinite || d * zoom < 28) return null;
  final length = _length(samples);
  if (length > d * 4.2) return null;
  final candidates = <_Fit>[
    ..._openFits(samples, zoom),
    ?_fitArrow(samples, d, zoom),
  ];
  if (length >= d * 1.65) {
    final loop = _close(samples, d, zoom);
    if (loop != null) {
      candidates.addAll(_polygons(loop, d, zoom));
      final oval = _fitEllipse(loop, d, zoom);
      if (oval != null) candidates.add(oval);
    }
  }
  _Fit? best;
  for (final candidate in candidates) {
    if (candidate.cost < (best?.cost ?? 1.0)) best = candidate;
  }
  return best?.shape;
}

// Remove isolated impulses before sampling by arc length, otherwise one bad
// observation becomes a long run of interpolated points.
List<Offset> _despike(List<Offset> input, double zoom) {
  if (input.length < 12) return input;
  final clean = [input.first];
  for (var i = 1; i < input.length - 1; i++) {
    final a = clean.last, b = input[i], c = input[i + 1];
    final radius = math.max(6 / zoom, 2.5 * (a - c).distance);
    if (i > 1 &&
        i + 2 < input.length &&
        (b - a).distance > radius &&
        (b - c).distance > radius &&
        (a - input[i - 2]).distance < radius &&
        (c - input[i + 2]).distance < radius) {
      continue;
    }
    clean.add(b);
  }
  return clean..add(input.last);
}

typedef _Line = ({Offset center, Offset axis});

/// Total least squares, then refit without the outer residual decile. This
/// treats vertical and horizontal lines identically.
_Line _line(List<Offset> points) {
  _Line regress(List<Offset> trace) {
    final mean = trace.reduce((a, b) => a + b) / trace.length.toDouble();
    var xx = 0.0, yy = 0.0, xy = 0.0;
    for (final p in trace) {
      final q = p - mean;
      xx += q.dx * q.dx;
      yy += q.dy * q.dy;
      xy += q.dx * q.dy;
    }
    final angle = .5 * math.atan2(2 * xy, xx - yy);
    final axis = Offset.fromDirection(angle);
    return (
      center: mean,
      axis: _dot(axis, trace.last - trace.first) < 0 ? -axis : axis,
    );
  }

  final initial = regress(points);
  if (points.length < 6) return initial;
  double error(Offset p) => _cross(initial.axis, p - initial.center).abs();
  final limit = _quantile(points.map(error), .9);
  return regress(points.where((p) => error(p) <= limit).toList());
}

double _quantile(Iterable<double> values, double q) {
  final sorted = values.toList()..sort();
  return sorted[((sorted.length - 1) * q).round()];
}

List<Offset> _resample(List<Offset> points, int count) {
  final length = _length(points);
  if (length < .001 || !length.isFinite) return [];
  final result = <Offset>[points.first];
  var edge = 1, passed = 0.0;
  for (var i = 1; i < count - 1; i++) {
    final target = length * i / (count - 1);
    while (edge < points.length - 1 &&
        passed + (points[edge] - points[edge - 1]).distance < target) {
      passed += (points[edge] - points[edge - 1]).distance;
      edge++;
    }
    final d = (points[edge] - points[edge - 1]).distance;
    result.add(
      Offset.lerp(
        points[edge - 1],
        points[edge],
        d < .001 ? 0 : ((target - passed) / d).clamp(0, 1),
      )!,
    );
  }
  return [...result, points.last];
}

double _segmentDistance(Offset p, Offset a, Offset b) {
  final d = b - a;
  if (d.distanceSquared < .000001) return (p - a).distance;
  return (p - a - d * (_dot(p - a, d) / d.distanceSquared).clamp(0, 1))
      .distance;
}

double _length(List<Offset> points) {
  var result = 0.0;
  for (var i = 1; i < points.length; i++) {
    result += (points[i] - points[i - 1]).distance;
  }
  return result;
}

double _area(List<Offset> ring) {
  var sum = 0.0;
  for (var i = 0; i < ring.length; i++) {
    sum += _cross(ring[i], ring[(i + 1) % ring.length]);
  }
  return sum / 2;
}

Rect _bounds(List<Offset> points) => points
    .skip(1)
    .fold(
      Rect.fromPoints(points.first, points.first),
      (r, p) => r.expandToInclude(Rect.fromPoints(p, p)),
    );
double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
double _cross(Offset a, Offset b) => a.dx * b.dy - a.dy * b.dx;
Offset _rotate(Offset p, double angle) => Offset(
  p.dx * math.cos(angle) - p.dy * math.sin(angle),
  p.dx * math.sin(angle) + p.dy * math.cos(angle),
);
double _angleDelta(double value) =>
    math.atan2(math.sin(value), math.cos(value));
Offset _axisSnap(Offset start, Offset end) {
  final d = end - start;
  if (d.dy.abs() < d.dx.abs() * .07) return Offset(end.dx, start.dy);
  if (d.dx.abs() < d.dy.abs() * .07) return Offset(start.dx, end.dy);
  return end;
}

const _arcSteps = 48;

Offset _quadratic(Offset a, Offset c, Offset b, double t) =>
    a * ((1 - t) * (1 - t)) + c * (2 * t * (1 - t)) + b * (t * t);

List<Offset> _shaft(Offset a, Offset b, Offset? c) => [
  a,
  if (c != null)
    for (var i = 1; i < _arcSteps; i++) _quadratic(a, c, b, i / _arcSteps),
  b,
];

StudyShape _withHead(
  List<Offset> shaft,
  Offset? control,
  double back,
  double side,
  double sign,
) {
  final tip = shaft.last;
  final tangent = tip - (control ?? shaft.first);
  final axis = Offset.fromDirection(tangent.direction);
  final base = tip - axis * back;
  final wing = Offset(-axis.dy, axis.dx) * (sign * side);
  return StudyShape(control == null ? 'arrow' : 'curvedArrow', [
    ...shaft,
    base + wing,
    tip,
    base - wing,
  ]);
}

List<_Fit> _openFits(List<Offset> points, double zoom) {
  final start = points.first, end = points.last;
  final chord = end - start, size = chord.distance;
  if (size * zoom < 27) return [];
  final ratio = _length(points) / size;
  if (ratio > 1.68) return [];
  final line = _line(points);
  final result = <_Fit>[];
  if (ratio < 1.15) {
    final residual = _quantile(
      points.map((p) => _cross(p - line.center, line.axis).abs()),
      .9,
    );
    // A long shaft with a small head has nearly zero line residual, but
    // the tip reverses twice. Penalize sustained backward travel explicitly.
    var reverse = 0.0;
    for (var i = 1; i < points.length; i++) {
      reverse += math.max(0, -_dot(points[i] - points[i - 1], line.axis));
    }
    final target = start + line.axis * _dot(chord, line.axis);
    final scale = math.max(1.8 / zoom, size * .026);
    final cost =
        residual / scale +
        (ratio - 1) * .9 +
        (end - target).distance / size +
        reverse / math.max(5 / zoom, size * .025);
    if (cost < 1 && (target - end).distance <= 2.5 * scale) {
      result.add((
        shape: StudyShape('line', [start, _axisSnap(start, target)]),
        cost: cost,
      ));
    }
  }
  final arc = _arc(points, size, zoom);
  if (arc != null) result.add(arc);
  return result;
}

/// Alternate least-squares control fitting with closest-point updates. A
/// quadratic parameter generally does not advance uniformly in arc length.
_Fit? _arc(List<Offset> points, double size, double zoom) {
  final a = points.first, b = points.last;
  final axis = (b - a) / size;
  final offsets = points.map((p) => _cross(axis, p - a));
  final bend = _quantile(offsets.map((v) => v.abs()), .86);
  if (bend < math.max(6 / zoom, size * .052) || size * zoom < 44) return null;
  if (_quantile(offsets, .1) < -.15 * bend &&
      _quantile(offsets, .9) > .15 * bend) {
    return null;
  }

  final ts = [for (var i = 0; i < points.length; i++) i / (points.length - 1)];
  Offset control = Offset.zero;
  for (var k = 0; k < 5; k++) {
    var sum = Offset.zero, weight = 0.0;
    for (var i = 1; i < ts.length - 1; i++) {
      final t = ts[i], s = 1 - t, w = 2 * t * s;
      sum += (points[i] - a * (s * s) - b * (t * t)) * w;
      weight += w * w;
    }
    control = sum / weight;
    for (var i = 1; i < ts.length - 1; i++) {
      final t = ts[i];
      final tangent = (control - a) * (2 * (1 - t)) + (b - control) * (2 * t);
      if (tangent.distance < .001) return null;
      final delta =
          _dot(points[i] - _quadratic(a, control, b, t), tangent) /
          tangent.distanceSquared;
      ts[i] = (t + delta).clamp(0, 1);
    }
  }
  // Single-turn, smooth arcs only. In particular a V is not an arc.
  final controlPosition = _dot(control - a, axis) / size;
  if (controlPosition < -.08 || controlPosition > 1.08) return null;
  final residuals = <double>[];
  var reverse = 0.0;
  final window = math.max(2, points.length ~/ 14);
  for (var i = 0; i < points.length; i++) {
    residuals.add((_quadratic(a, control, b, ts[i]) - points[i]).distance);
    if (i > 0) reverse += math.max(0, ts[i - 1] - ts[i]);
    if (i >= window && i + window < points.length) {
      final before = points[i] - points[i - window],
          after = points[i + window] - points[i];
      if (_dot(before, after) < .65 * before.distance * after.distance) {
        return null;
      }
    }
  }
  if (reverse > .06) return null;
  final cost =
      _quantile(residuals, .9) / math.max(2 / zoom, size * .026) +
      reverse +
      .09;
  return cost < 1
      ? (shape: StudyShape('arc', _shaft(a, b, control)), cost: cost)
      : null;
}

/// Detect the three head turns separately from the shaft. The first turn
/// folds away from the shaft, the next retraces a wing, and the last starts
/// the opposite wing. Search at two scales so small heads on long arrows
/// survive resampling and rounded heads still produce a strong reversal.
_Fit? _fitArrow(List<Offset> points, double d, double zoom) {
  if ((points.first - points.last).distance < d * .38 || d * zoom < 42) {
    return null;
  }
  final n = points.length - 1;
  _Fit? best;
  for (final radius in [2, 5]) {
    final turns = <int>[];
    final strength = List.filled(n, 0.0);
    for (var i = n ~/ 3; i <= n - radius; i++) {
      final a = points[i] - points[i - radius],
          b = points[i + radius] - points[i];
      strength[i] = _angleDelta(a.direction - b.direction).abs();
    }
    for (var i = n ~/ 3; i <= n - radius; i++) {
      if (strength[i] > 1.15 &&
          strength[i] >= strength[i - 1] &&
          strength[i] > strength[i + 1]) {
        turns.add(i);
      }
    }
    if (turns.length < 3 || turns.length > 10) continue;
    for (var k = 2; k < turns.length; k++) {
      final i = turns[k - 2], j = turns[k - 1], l = turns[k];
      if (strength[j] < 2.1 || strength[i] < 1.65) continue;
      final tip = (points[i] + points[l]) / 2;
      final wing1 = points[j] - tip, wing2 = points.last - tip;
      final span = (wing1.distance + wing2.distance) / 2;
      final gap = (points[i] - points[l]).distance;
      if (span * zoom < 5 ||
          span > d * .53 ||
          gap > span * .52 ||
          (tip - points.first).distance < .68 * d ||
          wing1.distance < .55 * span ||
          wing2.distance < .55 * span) {
        continue;
      }
      final headLength = _length(points.sublist(i));
      if (headLength > span * 3.95 || headLength < span * 2.1) continue;
      for (final fit in _openFits([...points.take(i), tip], zoom)) {
        final shaft = fit.shape.points;
        final control = fit.shape.kind == 'arc'
            ? shaft[_arcSteps ~/ 2] * 2 - (shaft.first + shaft.last) / 2
            : null;
        final axis = Offset.fromDirection(
          (shaft.last - (control ?? shaft.first)).direction,
        );
        final sideA = _cross(axis, wing1), sideB = _cross(axis, wing2);
        final backA = -_dot(axis, wing1), backB = -_dot(axis, wing2);
        if (sideA * sideB >= 0 ||
            math.min(sideA.abs(), sideB.abs()) < span * .15 ||
            math.min(backA, backB) < span * .25) {
          continue;
        }
        final side = (sideA.abs() + sideB.abs()) / 2;
        final back = (backA + backB) / 2;
        final cost =
            fit.cost * .56 +
            gap / span * .35 +
            ((sideA + sideB).abs() + (backA - backB).abs()) / span * .22 +
            .08;
        if (cost < (best?.cost ?? 1)) {
          best = (
            shape: _withHead(shaft, control, back, side, sideA.sign),
            cost: cost,
          );
        }
      }
    }
  }
  return best;
}

/// Match the end of the loop to its beginning before inventing a closing
/// segment. Only trim an actual crossing or a close return, never a long gap.
List<Offset>? _close(List<Offset> p, double d, double zoom) {
  final last = p.length - 1, limit = last ~/ 5;
  var from = 0, to = last;
  var best = (p.first - p.last).distance;
  Offset? crossing;
  for (var i = 0; i < limit; i++) {
    for (var j = last; j >= last - limit + 1; j--) {
      final u = p[i + 1] - p[i], v = p[j] - p[j - 1], w = p[j - 1] - p[i];
      final det = _cross(u, v);
      if (det.abs() > 1e-8) {
        final a = _cross(w, v) / det, b = _cross(w, u) / det;
        if (a >= 0 && a <= 1 && b >= 0 && b <= 1) {
          from = i + 1;
          to = j - 1;
          crossing = p[i] + u * a;
          break;
        }
      }
      final error = (p[i] - p[j]).distance + (i + last - j) * d * .00035;
      if (error < best && error < math.max(4 / zoom, d * .055)) {
        best = error;
        from = i;
        to = j;
      }
    }
    if (crossing != null) break;
  }
  final loop = [?crossing, ...p.getRange(from, to + 1), ?crossing];
  final gap = (loop.first - loop.last).distance;
  if (gap > math.max(16 / zoom, .35 * d) ||
      _area(loop).abs() < .025 * d * d ||
      _length(loop) + gap < d * 1.78) {
    return null;
  }
  return loop;
}

/// At several baselines find local peaks in turning angle. Reconstruct
/// corners by intersecting adjacent sides fitted away from their rounded
/// ends. Keep competing side counts until geometric scoring is complete.
Iterable<_Fit> _polygons(List<Offset> loop, double d, double zoom) sync* {
  const n = 192;
  final ring = _resample([...loop, loop.first], n + 1)..removeLast();
  final tried = <String>{};
  for (final radius in [3, 6, 10]) {
    final turns = [
      for (var i = 0; i < n; i++)
        _angleDelta(
          (ring[(i + radius) % n] - ring[i]).direction -
              (ring[i] - ring[(i - radius) % n]).direction,
        ).abs(),
    ];
    final peaks = [
      for (var i = 0; i < n; i++)
        if (turns[i] > .28 &&
            turns[i] >= turns[(i - 1) % n] &&
            turns[i] > turns[(i + 1) % n])
          i,
    ]..sort((a, b) => turns[b].compareTo(turns[a]));
    final corners = <int>[];
    for (final peak in peaks) {
      if (corners.any(
        (i) => math.min((i - peak).abs(), n - (i - peak).abs()) < radius,
      )) {
        continue;
      }
      corners.add(peak);
      if (corners.length < 3) continue;
      final ordered = corners.toList()..sort();
      if (tried.add(ordered.join(','))) {
        final candidate = _fitPolygon(ordered, ring, d, zoom);
        if (candidate != null) yield candidate;
      }
      if (corners.length == 6) break;
    }
  }
}

_Fit? _fitPolygon(List<int> indices, List<Offset> ring, double d, double zoom) {
  final n = indices.length;
  final lines = <_Line>[];
  for (var i = 0; i < n; i++) {
    final first = indices[i],
        last = i + 1 == n ? indices.first + ring.length : indices[i + 1];
    final trim = ((last - first) * .18).floor();
    if (last - first < 3) return null;
    lines.add(
      _line([
        for (var j = first + trim; j <= last - trim; j++) ring[j % ring.length],
      ]),
    );
  }
  var winding = 0.0;
  final vertices = <Offset>[];
  for (var i = 0; i < n; i++) {
    final a = lines[(i - 1) % n], b = lines[i];
    final det = _cross(a.axis, b.axis);
    if (winding * det < 0 || det.abs() < .26) return null;
    winding = det;
    final corner =
        a.center + a.axis * (_cross(b.center - a.center, b.axis) / det);
    if ((corner - ring[indices[i]]).distance > .14 * d) return null;
    vertices.add(corner);
  }
  final area = _area(vertices).abs();
  if (area < .028 * d * d || (_area(ring).abs() / area - 1).abs() > .24) {
    return null;
  }
  final sides = [
    for (var i = 0; i < n; i++) vertices[(i + 1) % n] - vertices[i],
  ];
  if (sides.any((side) => side.distance < math.max(5 / zoom, d * .031))) {
    return null;
  }
  final perimeter = sides.fold<double>(0, (s, p) => s + p.distance);
  final coverage = (_length([...ring, ring.first]) / perimeter - 1).abs();
  if (coverage > .14) return null;
  final errors = <double>[];
  for (final p in ring) {
    var error = double.infinity;
    for (var i = 0; i < n; i++) {
      error = math.min(
        error,
        _segmentDistance(p, vertices[i], vertices[(i + 1) % n]),
      );
    }
    errors.add(error);
  }
  final tolerance = math.max(1.5 / zoom, d * (n <= 4 ? .036 : .025));
  final cost =
      (.65 * _quantile(errors, .86) + .35 * _quantile(errors, .6)) / tolerance +
      .05 * (n - 3) +
      coverage;
  if (cost > 1 || _quantile(errors, .98) > tolerance * 2.1) return null;

  if (n == 4 &&
      lines.indexed.every(
        (entry) =>
            _dot(entry.$2.axis, lines[(entry.$1 + 1) % 4].axis).abs() < .29,
      )) {
    // Average all four directions, weighted by edge length. A long
    // highlighter frame should be oriented by its two long sides.
    final axis = sides.indexed
        .map((e) => _rotate(e.$2, -winding.sign * e.$1 * math.pi / 2))
        .reduce((a, b) => a + b);
    final angle = axis.direction;
    final projected = vertices.map((p) => _rotate(p, -angle)).toList();
    final center = projected.reduce((a, b) => a + b) / 4;
    final rx = (sides[0].distance + sides[2].distance) / 4;
    final ry = (sides[1].distance + sides[3].distance) / 4;
    final corners = [
      for (final p in projected)
        _rotate(
          center +
              Offset(
                (p.dx - center.dx).sign * rx,
                (p.dy - center.dy).sign * ry,
              ),
          angle,
        ),
    ];
    return (
      shape: StudyShape('rectangle', [...corners, corners.first]),
      cost: cost,
    );
  }
  final kind = n == 3
      ? 'triangle'
      : n == 4
      ? 'quadrilateral'
      : 'polygon';
  return (shape: StudyShape(kind, [...vertices, vertices.first]), cost: cost);
}

/// Least squares in coordinates translated and scaled to unit diameter.
/// Normalizing A+C=1 leaves five unknowns and rules out the zero conic.
List<double>? _conic(List<Offset> points, List<double> weights) {
  final m = List.generate(5, (_) => List.filled(6, 0.0));
  for (var i = 0; i < points.length; i++) {
    final x = points[i].dx, y = points[i].dy;
    final row = [x * x - y * y, x * y, x, y, 1.0, -y * y];
    for (var r = 0; r < 5; r++) {
      for (var c = 0; c < 6; c++) {
        m[r][c] += weights[i] * row[r] * row[c];
      }
    }
  }
  for (var j = 0; j < 5; j++) {
    var pivot = j;
    for (var r = j + 1; r < 5; r++) {
      if (m[r][j].abs() > m[pivot][j].abs()) pivot = r;
    }
    final row = m[pivot];
    m[pivot] = m[j];
    m[j] = row;
    final scale = row[j];
    if (scale.abs() < 1e-10) return null;
    for (var c = j; c <= 5; c++) {
      row[c] /= scale;
    }
    for (var r = 0; r < 5; r++) {
      if (r == j) continue;
      final k = m[r][j];
      for (var c = j; c <= 5; c++) {
        m[r][c] -= k * row[c];
      }
    }
  }
  return [for (final r in m) r[5]];
}

_Fit? _fitEllipse(List<Offset> loop, double d, double zoom) {
  final origin = _bounds(loop).center;
  final trace = loop.map((p) => (p - origin) / d).toList();
  final weights = List.filled(trace.length, 1.0);
  late Offset center;
  late double rx, ry, angle;
  for (var pass = 0; pass < 3; pass++) {
    final params = _conic(trace, weights);
    if (params == null) return null;
    final [a, b, u, v, w] = params;
    final c = 1 - a, det = 4 * a * c - b * b;
    if (det <= 1e-8) return null;
    center = Offset(b * v - 2 * c * u, b * u - 2 * a * v) / det;
    final f = -w - (u * center.dx + v * center.dy) / 2;
    if (f <= 0) return null;
    final spread = math.sqrt((a - c) * (a - c) + b * b);
    angle = .5 * math.atan2(b, a - c);
    rx = math.sqrt(2 * f / (1 + spread));
    ry = math.sqrt(2 * f / (1 - spread));
    if (ry > .8 || rx * d * zoom < 4 || rx / ry < .04) return null;
    if (pass == 2) break;
    // Trim distant samples and divide the algebraic residual by the
    // gradient magnitude to approximate orthogonal distance.
    final errors = <double>[];
    for (final (i, p) in trace.indexed) {
      final x = p.dx, y = p.dy;
      final grad = Offset(2 * a * x + b * y + u, b * x + 2 * c * y + v);
      final g = math.max(grad.distanceSquared, 1e-8);
      errors.add(
        (a * x * x + b * x * y + c * y * y + u * x + v * y + w).abs() /
            math.sqrt(g),
      );
      weights[i] = 1 / g;
    }
    final limit = _quantile(errors, .91);
    for (var i = 0; i < trace.length; i++) {
      if (errors[i] > limit) weights[i] = 0;
    }
  }

  final deviations = <double>[];
  double? previous;
  var turn = 0.0, travel = 0.0;
  for (final p in trace) {
    final q = _rotate(p - center, -angle);
    final unit = Offset(q.dx / rx, q.dy / ry);
    deviations.add((unit.distance - 1).abs());
    if (previous != null) {
      final delta = _angleDelta(unit.direction - previous);
      turn += delta;
      travel += delta.abs();
    }
    previous = unit.direction;
  }
  if (turn.abs() < 4.75 ||
      turn.abs() > 6.85 ||
      travel - turn.abs() > .95 ||
      _quantile(deviations, .96) > .21) {
    return null;
  }
  final circle = rx / ry > .91;
  if (circle) rx = ry = (rx + ry) / 2;
  final pts = [
    for (var i = 0; i < 96; i++)
      origin +
          (center +
                  _rotate(
                    Offset(
                      rx * math.cos(i * math.pi / 48),
                      ry * math.sin(i * math.pi / 48),
                    ),
                    angle,
                  )) *
              d,
  ];
  final cost =
      _quantile(deviations, .85) / .145 +
      .05 +
      .12 * (turn.abs() / (2 * math.pi) - 1).abs();
  return (
    shape: StudyShape(circle ? 'circle' : 'ellipse', [...pts, pts.first]),
    cost: cost,
  );
}
