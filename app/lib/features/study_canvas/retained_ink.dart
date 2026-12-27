import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'canvas_ink_pictures.dart';
import 'ink_changes.dart';
import 'study_canvas_paint.dart';
import 'study_document.dart';
import 'study_viewport_culling.dart';

typedef InkRows = List<(StudyStroke, bool)>;

/// Only opaque pen batches can be flattened without their backdrop. Stop at
/// the first marker or oversized batch so the remaining vectors always keep
/// their original paint order. Use full world bounds, never a camera clip,
/// to make a retained texture independent of continuous pan and zoom.
({Rect area, int count})? inkRasterPrefix(InkRows rows, CanvasRasterBudget budget, {required bool preview}) {
  const stride = CanvasInkPictures.batchSize;
  if (!budget.enabled || rows.length < stride) return null;
  Rect? bounds;
  ({Rect area, int count})? prefix;
  for (var i = 0; i < rows.length; i++) {
    final mark = rows[i].$1;
    if (mark.marker || mark.brush?.family == 'pencil' || (mark.brush?.opacity ?? 1) != 1) break;
    bounds = bounds?.expandToInclude(mark.bounds) ?? mark.bounds;
    if ((i + 1) % stride != 0) continue;
    final area = bounds.inflate(1);
    if (!budget.fullResolutionInk(area.size, 1, preview: preview)) break;
    prefix = (area: area, count: i + 1);
  }
  return prefix;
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
