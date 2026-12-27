import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'study_document.dart';
import 'study_ink_cluster.dart';

class _Glyph {
  _Glyph(StudyStroke s) : box = s.bounds, ink = [s];
  Rect box;
  final List<StudyStroke> ink;
  void add(StudyStroke s) {
    box = box.expandToInclude(s.bounds);
    ink.add(s);
  }
}

double _median(List<double> values) {
  values.sort();
  return values[values.length ~/ 2];
}

/// A conservative, single-line fit. Reject ambiguous 2D layouts instead of
/// moving a numerator, exponent, radical or matrix row independently.
List<StudyStroke>? alignedInk(StudyDocument d, Set<String> ids) {
  if (ids.isEmpty || ids.length > 1500 || d.inkPointCount > 500000) return null;
  final ink = d.strokes.where((s) => ids.contains(s.id)).toList();
  if (ink.length != ids.length ||
      ink.any(
        (s) =>
            s.tool != 'pen' ||
            !isLiveInk(d, s) ||
            !d.editable(s.layer) ||
            s.anchor != ink.first.anchor ||
            s.page != ink.first.page ||
            s.layer != ink.first.layer,
      )) {
    return null;
  }
  final gestures = ink.map((s) => s.gesture).toSet();
  if (d.strokes.any((s) => gestures.contains(s.gesture) && !ids.contains(s.id))) {
    return null;
  }
  return alignedInkSamples(ink);
}

List<StudyStroke>? alignedInkSamples(List<StudyStroke> ink) {
  final h = inkLineHeight(ink);
  final glyphs = <_Glyph>[];
  ink.sort((a, b) => a.bounds.left.compareTo(b.bounds.left));
  for (final s in ink) {
    final b = s.bounds;
    if (b.width > h * 2.4 || b.height > h * 1.8) return null;
    final prev = glyphs.lastOrNull;
    if (prev == null || b.left > prev.box.right + .03 * h) {
      glyphs.add(_Glyph(s));
    } else {
      if ((b.center.dy - prev.box.center.dy).abs() > h * .86) return null;
      prev.add(s);
      if (prev.box.height > h * 1.8 || prev.box.width > h * 2.3) return null;
    }
  }
  if (glyphs.length < 2) return null;
  final height = _median([for (final g in glyphs) g.box.height]);
  if (height < 5 ||
      glyphs.any(
        (g) => g.box.height < height * .58 || g.box.height > height * 1.5,
      )) {
    return null;
  }
  final slopes = <double>[];
  for (final (i, a) in glyphs.indexed) {
    for (final j in {i + 1, i + 3, glyphs.length - 1}) {
      if (j >= glyphs.length || j == i) continue;
      final b = glyphs[j].box;
      final dx = b.center.dx - a.box.center.dx;
      if (dx > height * .35) slopes.add((b.bottom - a.box.bottom) / dx);
    }
  }
  if (slopes.isEmpty) return null;
  final slope = _median(slopes);
  if (!slope.isFinite || slope.abs() > .32) return null;
  final origin = glyphs.first.box.center.dx;
  final intercept = _median([
    for (final g in glyphs) g.box.bottom - slope * (g.box.center.dx - origin),
  ]);
  final target = _median([for (final g in glyphs) g.box.bottom]);
  final angle = -math.atan(slope);
  final sin = math.sin(angle), cos = math.cos(angle);
  final out = <StudyStroke>[];
  for (final g in glyphs) {
    final center = g.box.bottomCenter;
    if ((center.dy - intercept - slope * (center.dx - origin)).abs() >
        .26 * height) {
      return null;
    }
    final scale = (height / g.box.height).clamp(.90, 1.10);
    Offset transform(Offset p) {
      final x = (p.dx - center.dx) * scale, y = (p.dy - center.dy) * scale;
      return Offset(center.dx + cos * x - sin * y, target + sin * x + cos * y);
    }

    for (final s in g.ink) {
      final mapped = s.mappedPoints(transform);
      if (mapped.any(
        (p) =>
            !p.p.isFinite ||
            p.pressure < 0 ||
            p.pressure > 1 ||
            !p.pressure.isFinite,
      )) {
        return null;
      }
      out.add(s.withPoints(mapped));
    }
  }
  return out;
}

void applyAlignedInk(StudyDocument d, List<StudyStroke> ink) {
  d.checkpointTransform([], ink.map((s) => d.strokeById(s.id)!).toList());
  for (final s in ink) {
    d.strokes[d.strokeSlot(s.id)] = s;
  }
  d.changed();
}

Future<bool> previewAlignment(
  BuildContext context,
  List<StudyStroke> ink,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.inkLevel),
        content: SizedBox(
          width: 500,
          height: 160,
          child: CustomPaint(painter: _InkLine(ink)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l10n.inkLevelApply),
          ),
        ],
      ),
    ) ??
    false;

class _InkLine extends CustomPainter {
  _InkLine(this.ink);
  final List<StudyStroke> ink;
  @override
  void paint(Canvas canvas, Size size) {
    final r = ink
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b))
        .inflate(6);
    final scale = math.min(size.width / r.width, size.height / r.height);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    canvas.translate(-r.center.dx, -r.center.dy);
    for (final s in ink) {
      s.recordInk(canvas);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InkLine old) => ink != old.ink;
}

/// A bounded, pressure-preserving low pass. The bend test protects corners
/// and reversals. Anchor points and stroke order never move in this pass.
StudyStroke smoothInk(StudyStroke stroke) {
  final points = stroke.points;
  if (points.length < 3) return stroke;
  InkPoint smooth(int i) {
    final point = points[i];
    final a = point.p - points[i - 1].p, b = points[i + 1].p - point.p;
    final lengths = a.distance * b.distance;
    if (lengths == 0 || a.dx * b.dx + a.dy * b.dy < .45 * lengths) return point;
    final delta = (b - a) * .22;
    final limit = math.min(
      stroke.width * .55,
      math.min(a.distance, b.distance) * .32,
    );
    return InkPoint(
      point.p +
          (delta.distance > limit ? delta * (limit / delta.distance) : delta),
      point.pressure,
    );
  }

  return stroke.withPoints([
    points.first,
    for (var i = 1; i < points.length - 1; i++) smooth(i),
    points.last,
  ]);
}
