import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'canvas_ink_pictures.dart';
import 'ink_changes.dart';
import 'study_canvas_paint.dart';
import 'study_document.dart';
import 'study_viewport_culling.dart';

typedef InkRows = List<(StudyStroke, bool)>;

typedef InkTile = ({Rect area, int start, int end});

/// Keep consecutive opaque strokes together, in paint order. A long line
/// of writing can exceed the GPU edge limit even though its pixels fit.
/// Never split a stroke, flatten a marker or sample a camera-dependent crop.
List<InkTile> inkRasterTiles(InkRows rows, CanvasRasterBudget budget, {required bool preview, double zoom = 1}) {
  const stride = CanvasInkPictures.batchSize;
  if (!budget.enabled || rows.length < stride) return const [];
  final tiles = <InkTile>[];
  var remaining = budget.inkLimit(preview: preview);
  Rect? extent;
  var start = 0;
  var allowLineEnd = false;
  while (start < rows.length && tiles.length < 32) {
    Rect? area;
    var end = start;
    var cost = 0;
    var hitEdge = false;
    for (; end < rows.length; end++) {
      final mark = rows[end].$1;
      if (mark.marker || mark.brush?.family == 'pencil' || (mark.brush?.opacity ?? 1) != 1) break;
      final bounds = mark.bounds.inflate(1);
      // A gap wider than the existing writing wastes most of a texture on
      // transparent pixels. Keep those strokes as pictures. Compare against
      // the whole prefix so a new line after a tile split is still adjacent.
      if (extent != null && end >= 4 && !extent.inflate(extent.longestSide).overlaps(bounds)) {
        return const [];
      }
      final next = area?.expandToInclude(bounds) ?? bounds;
      final pixels = budget.inkPixels(next.size, 1);
      if (pixels == null) {
        hitEdge = true;
        break;
      }
      if (pixels > remaining) break;
      extent = start == 0 ? next : extent!.expandToInclude(bounds);
      area = next;
      cost = pixels;
    }
    final short = end - start < 4;
    if (area == null || (short && !allowLineEnd)) break;
    tiles.add((area: area, start: start, end: end));
    // A single complete batch can be oversampled. Otherwise let one short
    // run finish a line at the texture edge only at native scale or below.
    allowLineEnd = hitEdge && !short && tiles.first.end < stride && zoom <= 1;
    remaining -= cost;
    start = end;
  }
  if (start < stride) return const [];
  final first = tiles.first;
  final box = first.area;
  if (zoom < 1 || first.end < stride || tiles.length == 1) return tiles;

  // Long lines can fill most of the budget with transparent gutters.
  // Cut only between complete runs, preserving the original pixel grid,
  // oversampling policy and vector suffix. Leave minified textures intact
  // because each image's dimensions influence mipmap sampling.
  final bands = <InkTile>[];
  final ratio = budget.pixelRatio;
  var top = box.top, bottom = top;
  var from = 0;
  InkTile band(int end) => (area: Rect.fromLTRB(box.left, top, box.right, bottom), start: from, end: end);
  for (var i = 0; i < first.end; i++) {
    final bounds = rows[i].$1.bounds.inflate(1);
    if (bounds.top < top) return tiles;
    if (i - from >= 4 && bounds.top - bottom > math.max(bottom - top, bounds.height)) {
      final y = box.top + ((bounds.top - box.top) * ratio).floor() / ratio;
      if ((y - bottom) * ratio >= 1) {
        if (bands.length + tiles.length >= 32) return tiles;
        bands.add(band(i));
        from = i;
        top = y;
      }
    }
    bottom = math.max(bottom, bounds.bottom);
  }
  if (bands.isEmpty || first.end - from < 4) return tiles;
  return [...bands, band(first.end), ...tiles.skip(1)];
}

/// Keep the last structural projection intact while writing. A lift touches
/// only the new samples and a tail of fewer than one picture's worth of rows.
/// Once full, that tail becomes a retained vector layer in the same z-order.
class RetainedInk extends StatefulWidget {
  const RetainedInk({
    super.key,
    this.history,
    required this.changes,
    required this.project,
    required this.pictures,
    required this.stage,
    this.paper,
    this.body,
    this.paperHistory,
  }) : assert((history == null) != (paperHistory == null));

  final Widget? history;
  final InkBatch changes;
  final InkRows Function(List<StudyStroke>) project;
  final CanvasInkPictures pictures;
  final Rect stage;
  final String? paper;
  final Widget? body;
  final InkRows Function()? paperHistory;

  @override
  State<RetainedInk> createState() => _RetainedInkState();
}

class _RetainedInkState extends State<RetainedInk> {
  final _sealed = <Widget>[];
  final _tail = ValueNotifier<InkRows>(const []);
  late Widget _history;
  double _bottom = 0;

  @override
  void initState() {
    super.initState();
    _reset();
    widget.changes.addListener(_onInk);
  }

  @override
  void didUpdateWidget(RetainedInk oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.changes != widget.changes) {
      oldWidget.changes.removeListener(_onInk);
      widget.changes.addListener(_onInk);
    }
    _reset();
  }

  void _reset() {
    // A fresh projection (stage move, erase, undo, theme or visibility
    // change) already contains the previously appended rows.
    _sealed.clear();
    _tail.value = const [];
    if (widget.paperHistory case final project?) {
      final rows = project();
      _bottom = rows.fold(0.0, (value, row) => math.max(value, row.$1.bounds.bottom + 18));
      _history = RepaintBoundary(
        child: CustomPaint(painter: CanvasInkScene(rows, widget.stage, widget.pictures, paper: widget.paper)),
      );
    } else {
      _history = widget.history!;
    }
  }

  @override
  void dispose() {
    widget.changes.removeListener(_onInk);
    _tail.dispose();
    super.dispose();
  }

  Widget _layer(InkRows rows) => RepaintBoundary(
    child: CustomPaint(
      willChange: true,
      painter: CanvasInkScene(rows, widget.stage, widget.pictures, paper: widget.paper),
    ),
  );

  void _onInk() {
    if (widget.changes.added.isEmpty) {
      setState(_reset);
      return;
    }
    final rows = widget.project(widget.changes.added);
    if (rows.isEmpty) return;
    final oldHeight = _bottom;
    if (widget.paper != null) {
      for (final (s, _) in rows) {
        _bottom = math.max(_bottom, s.bounds.bottom + 18);
      }
    }
    const stride = CanvasInkPictures.batchSize;
    final next = [..._tail.value, ...rows];
    var start = 0;
    while (start + stride <= next.length) {
      _sealed.add(_layer(next.sublist(start, start + stride)));
      start += stride;
    }
    _tail.value = start == 0 ? next : next.sublist(start);
    if (start > 0 || oldHeight != _bottom) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final layers = Stack(
      fit: StackFit.expand,
      children: [
        _history,
        ..._sealed,
        ValueListenableBuilder<InkRows>(
          valueListenable: _tail,
          builder: (_, rows, _) => rows.isEmpty ? const SizedBox.shrink() : _layer(rows),
        ),
      ],
    );
    if (widget.body == null) return layers;
    return Stack(
      children: [
        RepaintBoundary(child: widget.body),
        SizedBox(height: _bottom),
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(key: ValueKey('study-paper-ink/${widget.paper}'), child: layers),
          ),
        ),
      ],
    );
  }
}
