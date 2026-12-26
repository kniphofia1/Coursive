import 'dart:math' as math;
import 'dart:ui';

enum Arrangement {
  left,
  centerX,
  right,
  top,
  centerY,
  bottom,
  distributeX,
  distributeY,
  equalWidth,
  equalHeight,
}

/// Operate on visual bounds in painting order. Slot identity survives sorting.
/// A crowded row grows to fit instead of producing a negative gap.
List<Rect> arrangeBounds(List<Rect> frames, Arrangement action) {
  if (frames.length < 2) return frames;
  final span = frames.reduce((a, b) => a.expandToInclude(b));
  final result = List.of(frames);
  final slots = List.generate(frames.length, (i) => i);
  void sort(double Function(Rect) key) {
    slots.sort((a, b) {
      final c = key(frames[a]).compareTo(key(frames[b]));
      return c == 0 ? a.compareTo(b) : c;
    });
  }

  if (action == Arrangement.distributeX || action == Arrangement.distributeY) {
    final horizontal = action == Arrangement.distributeX;
    double start(Rect r) => horizontal ? r.left : r.top;
    double length(Rect r) => horizontal ? r.width : r.height;
    sort(start);
    final total = frames.fold(0.0, (s, r) => s + length(r));
    final gap = math.max(0.0, (length(span) - total) / (frames.length - 1));
    var cursor = start(span);
    for (final index in slots) {
      final r = frames[index];
      result[index] = r.shift(
        horizontal ? Offset(cursor - r.left, 0) : Offset(0, cursor - r.top),
      );
      cursor += length(r) + gap;
    }
    return result;
  }
  final w = frames.map((r) => r.width).reduce(math.max),
      h = frames.map((r) => r.height).reduce(math.max);
  return [
    for (final r in frames)
      switch (action) {
        Arrangement.left => r.shift(Offset(span.left - r.left, 0)),
        Arrangement.centerX => r.shift(Offset(span.center.dx - r.center.dx, 0)),
        Arrangement.right => r.shift(Offset(span.right - r.right, 0)),
        Arrangement.top => r.shift(Offset(0, span.top - r.top)),
        Arrangement.centerY => r.shift(Offset(0, span.center.dy - r.center.dy)),
        Arrangement.bottom => r.shift(Offset(0, span.bottom - r.bottom)),
        Arrangement.equalWidth => r.topLeft & Size(w, r.height),
        Arrangement.equalHeight => r.topLeft & Size(r.width, h),
        _ => r,
      },
  ];
}
