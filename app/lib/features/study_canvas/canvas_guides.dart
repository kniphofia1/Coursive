import 'dart:math' as math;
import 'dart:ui';

typedef Measure = ({Offset from, Offset to, double? length});
typedef Neighbors = Iterable<Rect> Function(Rect area);

/// Screen speed changes only acquisition, never the ten-pixel release band.
class SnapSpeed {
  Duration? _time;
  Offset? _last;
  double radius = 6;

  void sample(Offset position, Duration time) {
    final previous = _time;
    _time = time;
    if (previous != null && time > previous) {
      final speed =
          (position - _last!).distance * 1e6 / (time - previous).inMicroseconds;
      radius = 6 - 5.5 * ((speed - 240) / 1350).clamp(0.0, 1.0);
    }
    _last = position;
  }
}

double _dot(Offset a, Offset b) => a.dx * b.dx + a.dy * b.dy;
typedef _Match = ({
  Offset normal,
  double error,
  double score,
  Rect other,
  int kind,
  double value,
});

/// A rotated visual edge is a linear function of local width and height.
/// Solve up to two independent constraints. With Shift there is just one
/// degree of freedom. Near-parallel constraints never amplify pointer motion.
class GripSnap {
  final speed = SnapSpeed();
  final marks = <Measure>[];
  final _locks = <(int, double)>{};
  bool get locked => _locks.isNotEmpty;
  Size? dimensions;

  Size resolve({
    required Size original,
    required Size raw,
    required Size minimum,
    required Offset center,
    required int corner,
    required double angle,
    required bool centered,
    required bool proportional,
    required double zoom,
    required Neighbors neighbors,
    bool enabled = true,
  }) {
    final cos = math.cos(angle), sin = math.sin(angle);
    final x = corner == 0 || corner == 3 ? -1.0 : 1.0,
        y = corner < 2 ? -1.0 : 1.0;
    final base = Offset(original.width, original.height);
    final w = Offset(cos.abs(), sin.abs()), h = Offset(sin.abs(), cos.abs());
    final cx = centered ? Offset.zero : Offset(cos * x, -sin * y) / 2;
    final cy = centered ? Offset.zero : Offset(sin * x, cos * y) / 2;
    Rect frame(Offset size) => Rect.fromCenter(
      center: center + Offset(_dot(cx, size - base), _dot(cy, size - base)),
      width: _dot(w, size),
      height: _dot(h, size),
    );
    var size = Offset(raw.width, raw.height);
    final axis = base / base.distance;
    if (proportional) {
      final ratio = (_dot(axis, size) / base.distance).clamp(
        math.max(minimum.width / base.dx, minimum.height / base.dy),
        100000 / math.max(base.dx, base.dy),
      );
      size = base * ratio.toDouble();
    }
    final bounds = frame(size);
    final old = _locks.toSet();
    marks.clear();
    _locks.clear();
    final normals = [cx - w / 2, cx + w / 2, cy - h / 2, cy + h / 2, w, h];
    final values = [
      bounds.left,
      bounds.right,
      bounds.top,
      bounds.bottom,
      bounds.width,
      bounds.height,
    ];
    _Match? horizontal, vertical;
    void offer(int kind, double target, Rect other) {
      final normal = normals[kind];
      final leverage = proportional
          ? _dot(normal, axis).abs()
          : normal.distance;
      if (leverage < .15) return;
      final error = target - values[kind];
      final held = old.contains((kind, target));
      final distance = error.abs() * zoom;
      if (distance > (held ? 10 : speed.radius) || distance / leverage > 20) {
        return;
      }
      final score = (held ? -24.0 : 0) + distance / leverage;
      final isX = kind == 0 || kind == 1 || kind == 4;
      final best = isX ? horizontal : vertical;
      if (best != null &&
          (score > best.score ||
              (score == best.score &&
                  (kind < best.kind ||
                      kind == best.kind && target >= best.value)))) {
        return;
      }
      final choice = (
        normal: normal,
        error: error,
        score: score,
        other: other,
        kind: kind,
        value: target,
      );
      if (isX) {
        horizontal = choice;
      } else {
        vertical = choice;
      }
    }

    if (enabled) {
      for (final r in neighbors(bounds.inflate(240 / zoom))) {
        for (final target in [r.left, r.right]) {
          offer(0, target, r);
          offer(1, target, r);
        }
        for (final target in [r.top, r.bottom]) {
          offer(2, target, r);
          offer(3, target, r);
        }
        offer(4, r.width, r);
        offer(5, r.height, r);
      }
    }
    final candidates = <_Match>[?horizontal, ?vertical]
      ..sort((a, b) => a.score.compareTo(b.score));
    final accepted = <_Match>[];
    var correction = Offset.zero;
    for (final c in candidates) {
      if (proportional && accepted.isNotEmpty) break;
      var direction = proportional ? axis : c.normal;
      if (accepted.isNotEmpty) {
        final n = accepted.first.normal;
        direction = Offset(-n.dy, n.dx) / n.distance;
      }
      final dot = _dot(c.normal, direction);
      if (dot.abs() < .02) continue;
      final next =
          correction +
          direction * ((c.error - _dot(c.normal, correction)) / dot);
      final fixed = size + next;
      if (next.distance * zoom > 22 ||
          fixed.dx < minimum.width ||
          fixed.dy < minimum.height ||
          fixed.dx > 100000 ||
          fixed.dy > 100000) {
        continue;
      }
      correction = next;
      accepted.add(c);
      _locks.add((c.kind, c.value));
    }
    size += correction;
    final result = frame(size);
    for (final c in accepted) {
      final span = result.expandToInclude(c.other);
      if (c.kind >= 4) {
        final width = c.kind == 4;
        for (final r in [result, c.other]) {
          marks.add((
            from: r.topLeft,
            to: width ? r.topRight : r.bottomLeft,
            length: c.value,
          ));
        }
      } else if (c.kind < 2) {
        marks.add((
          from: Offset(c.value, span.top),
          to: Offset(c.value, span.bottom),
          length: null,
        ));
      } else {
        marks.add((
          from: Offset(span.left, c.value),
          to: Offset(span.right, c.value),
          length: null,
        ));
      }
    }
    return dimensions = Size(size.dx, size.dy);
  }
}
