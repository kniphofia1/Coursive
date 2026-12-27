import 'dart:math' as math;
import 'dart:ui';

import 'study_document.dart';
import 'study_ink_alignment.dart';
import 'study_shape.dart';

/// Fit in projected units. An arrow's tip is a recorded extremum along its
/// shaft. Resampling and axis snapping would otherwise shift that extremum.
StudyStroke fitConnector(StudyStroke s, [String? expected]) {
  final path = s.points.map((v) => v.p).toList();
  if (path.length == 2) path.insert(1, (path.first + path.last) / 2);
  final shape = recognizeStudyShape(path);
  if (shape == null ||
      (expected != null &&
          shape.kind != expected &&
          !(expected == 'ellipse' && shape.kind == 'circle')) ||
      !const {
        'arrow',
        'rectangle',
        'ellipse',
        'circle',
        'line',
      }.contains(shape.kind)) {
    return smoothInk(s);
  }
  final points = shape.points.toList();
  if (shape.kind == 'arrow') {
    final axis = points[1] - path.first;
    double along(Offset p) => p.dx * axis.dx + p.dy * axis.dy;
    final tip = path.reduce((a, b) => along(a) >= along(b) ? a : b);
    points[0] = path.first;
    points[1] = points[3] = tip;
  } else if (shape.kind == 'line') {
    points[0] = path.first;
    points[1] = path.last;
  }
  return s.withPoints([
    for (final (i, p) in points.indexed)
      InkPoint(
        p,
        s
            .points[(i * (s.points.length - 1) / (points.length - 1)).round()]
            .pressure,
      ),
  ]);
}

Rect pathBounds(Iterable<Offset> points) {
  final first = points.first;
  return points.fold(
    Rect.fromPoints(first, first),
    (r, p) => r.expandToInclude(Rect.fromPoints(p, p)),
  );
}

Rect sampleBounds(List<StudyStroke> strokes) =>
    pathBounds(strokes.expand((s) => s.points.map((v) => v.p)));

/// Compare a normalized occupancy grid in both directions, including the
/// segments between recorded samples. Reject a missing radical or a candidate
/// whose contours disagree even if the reader reports high confidence.
bool resembles(List<StudyStroke> source, List<List<Offset>> paths, bool han) {
  if (paths.isEmpty ||
      paths.any((p) => p.isEmpty) ||
      paths.length != source.length) {
    return false;
  }
  final raw = [
    for (final s in source) [for (final v in s.points) v.p],
  ];
  final a = pathBounds(raw.expand((p) => p)),
      b = pathBounds(paths.expand((p) => p));
  if (a.longestSide < source.first.width * 1.5 || b.longestSide == 0) {
    return false;
  }
  double aspect(Rect r) => math.atan2(r.height, r.width);
  if ((aspect(a) - aspect(b)).abs() > .32) return false;
  const size = 16;
  Set<int> trace(List<List<Offset>> lines, Rect box) {
    final scale = (size - 1) / box.longestSide;
    final result = <int>{};
    for (final line in lines) {
      var start = (line.first - box.topLeft) * scale;
      for (final point in line) {
        final end = (point - box.topLeft) * scale;
        final steps = math.max(1, (end - start).distance.ceil());
        for (var i = 0; i <= steps; i++) {
          final v = Offset.lerp(start, end, i / steps)!;
          result.add(32 * v.dy.round() + v.dx.round());
        }
        start = end;
      }
    }
    return result;
  }

  bool matches(Set<int> left, Set<int> right) {
    var matches = 0;
    for (final p in left) {
      if (const [
        -33,
        -32,
        -31,
        -1,
        0,
        1,
        31,
        32,
        33,
      ].any((v) => right.contains(p + v))) {
        matches++;
      }
    }
    return matches >= left.length * (han ? .82 : .68);
  }

  final ink = trace(raw, a), glyph = trace(paths, b);
  if (!matches(ink, glyph) || !matches(glyph, ink)) return false;
  // Close pairs such as 未/末 or 土/士 share almost every occupied cell.
  // Compare the pen-down and lift positions of each individual stroke.
  Offset relative(Offset p, Rect r) => (p - r.topLeft) / r.longestSide;
  for (final (i, line) in paths.indexed) {
    final observed = raw[i];
    final start = relative(observed.first, a);
    final end = relative(observed.last, a);
    final u = relative(line.first, b);
    final v = relative(line.last, b);
    final tolerance = !han
        ? .14
        : paths.length <= 4
        ? .075
        : .115;
    if ((start - u).distance > tolerance || (end - v).distance > tolerance) {
      return false;
    }
    final chord = (end - start).distance, template = (v - u).distance;
    if ((chord - template).abs() > math.max(.085, template * .22)) return false;
    final dx = v - u, dy = end - start;
    if (chord > .1 &&
        template > .1 &&
        dx.dx * dy.dx + dx.dy * dy.dy < .6 * chord * template) {
      return false;
    }
  }
  return true;
}

/// One native pen contact per verified centerline.
List<StudyStroke> sampleGlyph(
  List<List<Offset>> paths,
  Rect target,
  List<StudyStroke> ink,
) {
  final bounds = pathBounds(paths.expand((p) => p));
  Offset map(Offset p) => Offset(
    bounds.width == 0
        ? target.center.dx
        : target.left + (p.dx - bounds.left) * target.width / bounds.width,
    bounds.height == 0
        ? target.center.dy
        : target.top + (p.dy - bounds.top) * target.height / bounds.height,
  );
  final result = <StudyStroke>[];
  for (final (i, path) in paths.indexed) {
    final pen = ink[i];
    final samples = <Offset>[map(path.first)];
    for (final p in path.skip(1)) {
      final from = samples.last, to = map(p);
      final count = ((to - from).distance / math.max(1, pen.width * 1.3))
          .ceil()
          .clamp(2, 24);
      for (var n = 1; n <= count; n++) {
        samples.add(Offset.lerp(from, to, n / count)!);
      }
    }
    final mean =
        pen.points.fold<double>(0, (sum, p) => sum + p.pressure) /
        pen.points.length;
    final points = <InkPoint>[];
    for (final (j, p) in samples.indexed) {
      final t = j / math.max(1, samples.length - 1);
      final envelope =
          .48 + .65 * math.pow(math.sin(t * math.pi).abs(), .55) - .15 * t;
      points.add(InkPoint(p, (mean * envelope).clamp(.08, 1.0)));
    }
    result.add(pen.withPoints(points));
  }
  return result;
}

/// The world index tiles long pen contacts into overlapping 65-point chunks.
/// Match the whole gesture, then return each segment under its original ID.
class InkContact {
  InkContact(StudyStroke first) : chunks = [first];
  final List<StudyStroke> chunks;

  static List<InkContact> collect(List<StudyStroke> ink) {
    final result = <InkContact>[];
    for (final s in ink) {
      final prev = result.lastOrNull?.chunks.last;
      if (prev != null &&
          prev.gesture == s.gesture &&
          prev.points.last.p == s.points.first.p) {
        result.last.chunks.add(s);
      } else {
        result.add(InkContact(s));
      }
    }
    return result;
  }

  late final stroke = chunks.length == 1
      ? chunks.first
      : chunks.first.withPoints([
          ...chunks.first.points,
          for (final s in chunks.skip(1)) ...s.points.skip(1),
        ]);

  Iterable<StudyStroke> split(StudyStroke line) sync* {
    final pts = line.points;
    final n = chunks.length;
    // Retain joins and sharp corners even when a long line was simplified
    // to just two endpoints. Insert additional collinear samples as needed.
    if (pts.length < 2) {
      yield* chunks;
      return;
    }
    final samples = pts.toList();
    while (samples.length <= n) {
      final prev = samples.toList();
      samples.clear();
      for (var j = 1; j < prev.length; j++) {
        final a = prev[j - 1], b = prev[j];
        samples
          ..add(a)
          ..add(InkPoint((a.p + b.p) / 2, (a.pressure + b.pressure) / 2));
      }
      samples.add(prev.last);
    }
    for (final (i, chunk) in chunks.indexed) {
      final from = i * (samples.length - 1) ~/ n,
          to = (i + 1) * (samples.length - 1) ~/ n;
      yield chunk.withPoints(samples.sublist(from, to + 1));
    }
  }
}
