import 'dart:ui' show PointMode;

import 'canvas_ink_gesture.dart';
import 'canvas_ink_pictures.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_document.dart';
import 'study_transform.dart';
import 'transient_transform_layer.dart';

/// The paper colour as shown: in dark mode each paper keeps a trace of its
/// hue over the scheme's low container surface.
Color studyPaperTone(int color, ColorScheme cs) => cs.brightness == Brightness.dark
    ? Color.alphaBlend(Color(color).withValues(alpha: color == 0xffffffff ? 0 : .06), cs.surfaceContainerLow)
    : Color(color);

class CanvasPaper extends CustomPainter {
  CanvasPaper({this.document, super.repaint, this.style = 'ruled', this.color = 0xffffffff, this.scheme});
  final String style;
  final int color;
  final StudyDocument? document;

  /// Tones the paper for dark mode; null paints [color] as stored.
  final ColorScheme? scheme;
  @override
  void paint(Canvas c, Size s) {
    final tone = scheme == null ? Color(color) : studyPaperTone(color, scheme!);
    c.drawRect(Offset.zero & s, Paint()..color = tone);
    if (style == 'blank') return;
    var spacing = document == null ? 14.0 : 36 * document!.zoom;
    while (document != null && spacing < 22) {
      spacing *= 2;
    }
    final camera = document?.camera ?? Offset.zero;
    final line = Paint()
      ..color = tone.computeLuminance() > .5 ? const Color(0x1826354a) : const Color(0x1fffffff)
      ..strokeWidth = .7;
    final left = camera.dx % spacing, top = camera.dy % spacing;
    final rows = ((s.height - top) / spacing).ceil();
    final columns = ((s.width - left) / spacing).ceil();
    final dots = style != 'ruled' && style != 'grid';
    // Submit one display-list operation for the whole pattern. Spacing has a
    // screen-space lower bound so a wide view cannot multiply the work.
    final points = Float32List(dots ? 2 * rows * columns : 4 * (rows + (style == 'grid' ? columns : 0)));
    var i = 0;
    for (var row = 0; row < rows; row++) {
      final y = top + spacing * row;
      if (dots) {
        for (var col = 0; col < columns; col++) {
          points[i++] = left + spacing * col;
          points[i++] = y;
        }
      } else {
        points[i++] = 0;
        points[i++] = y;
        points[i++] = s.width;
        points[i++] = y;
      }
    }
    if (style == 'grid') {
      for (var col = 0; col < columns; col++) {
        final x = left + spacing * col;
        points[i++] = x;
        points[i++] = 0;
        points[i++] = x;
        points[i++] = s.height;
      }
    }
    if (dots) {
      line.strokeCap = StrokeCap.round;
      line.strokeWidth = 1.6;
    }
    c.drawRawPoints(dots ? PointMode.points : PointMode.lines, points, line);
  }

  @override
  bool shouldRepaint(CanvasPaper old) =>
      old.document != document || old.style != style || old.color != color || old.scheme != scheme;
}

/// A paused drawing is sampled once. Keep this separate from live ink so a
/// stylus move does not submit thousands of old brush paths to the GPU.
class CanvasStoredInkLayer extends StatefulWidget {
  const CanvasStoredInkLayer({
    super.key,
    required this.painter,
    required this.pixelRatio,
  });
  final CanvasInkScene painter;
  final double pixelRatio;
  @override
  State<CanvasStoredInkLayer> createState() => _StoredInkLayerState();
}

class _StoredInkLayerState extends State<CanvasStoredInkLayer> {
  // SnapshotWidget itself disposes its raster on any pixel-ratio change.
  // Keep the allocated ratio until the covered strokes or their bounds change.
  late double _sampleRatio = widget.pixelRatio;
  final controller = SnapshotController(allowSnapshotting: true);
  @override
  void didUpdateWidget(CanvasStoredInkLayer old) {
    super.didUpdateWidget(old);
    if (widget.painter.shouldRepaint(old.painter)) {
      _sampleRatio = widget.pixelRatio;
      controller.clear();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ink = RepaintBoundary(child: CustomPaint(isComplex: true, painter: widget.painter));
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(devicePixelRatio: _sampleRatio),
      child: SnapshotWidget(controller: controller, child: ink),
    );
  }
}

class CanvasInkScene extends CustomPainter {
  CanvasInkScene(this.ink, this.stage, this.pictures, {this.paper});
  static void Function(String cardId)? onPaperPaint;
  final String? paper;
  final CanvasInkPictures pictures;
  final List<(StudyStroke, bool)> ink;
  final Rect stage;

  // Capture both stroke identity and paper color: card visibility and the
  // document can change in place between paints, including after undo.
  static List<(StudyStroke, bool)> visible(
    StudyDocument d,
    Iterable<StudyStroke> strokes,
    bool inlinePDF,
    bool dark,
  ) {
    final visible = <(StudyStroke, bool)>[];
    for (final stroke in strokes) {
      if (!d.strokeVisible(stroke) || d.strokeById(stroke.id)?.space==InkSpace.markdown) continue;
      final card = d.cardById(stroke.anchor);
      if (inlinePDF &&
          card != null &&
          ((card.type == 'pdfdoc' && !card.collapsed) ||
              (card.type == 'pdf' &&
                  card.pdfColumn.isNotEmpty &&
                  d.cardById(card.pdfColumn)?.type == 'pdfdoc'))) {
        continue;
      }
      visible.add((stroke, dark && !studyOnPrintedPage(card?.type)));
    }
    return visible;
  }

  // Split only on selection boundaries so translucent strokes retain their
  // original compositing order. Each run is recorded once per gesture.
  static Widget dragging(
    List<(StudyStroke, bool)> ink,
    Rect stage,
    StudyTransformSession session,
    CanvasInkPictures pictures,
  ) {
    final runs = <Widget>[];
    bool moves(int i) => session.strokeIds.contains(ink[i].$1.id);
    for (int start = 0; start < ink.length;) {
      final moving = moves(start);
      var end = start + 1;
      while (end < ink.length && moves(end) == moving) {
        end++;
      }
      final layer = RepaintBoundary(
        child: CustomPaint(painter: CanvasInkScene(ink.sublist(start, end), stage, pictures)),
      );
      runs.add(
        moving ? TransientTransformLayer(session: session, origin: stage.topLeft, child: layer) : layer,
      );
      start = end;
    }
    return Stack(fit: StackFit.expand, children: runs);
  }

  @override
  void paint(Canvas c, Size s) {
    c.save();
    if (paper case final id?) onPaperPaint?.call(id);
    c.translate(-stage.left, -stage.top);
    pictures.paint(c, ink);
    c.restore();
  }

  @override
  bool shouldRepaint(CanvasInkScene old) => old.stage != stage || old.paper != paper || !listEquals(ink, old.ink);
  @override
  bool shouldRebuildSemantics(CanvasInkScene oldDelegate) => false;
}

class CanvasInkTail extends CustomPainter {
  CanvasInkTail({
    required this.document,
    required this.gesture,
    required this.prediction,
    required this.shape,
    required this.dark,
    required Listenable repaint,
  }) : super(repaint: repaint);
  final StudyDocument document;
  final CanvasInkGesture gesture;
  final List<InkPoint> Function() prediction;
  final List<InkPoint>? Function() shape;
  final bool dark;

  @override
  void paint(Canvas c, Size s) {
    final fitted = shape(), forecast = prediction();
    final p = fitted ?? gesture.tail(forecast);
    if (p.isEmpty) return;
    final darkPaper = dark && !studyOnPrintedPage(document.cardById(gesture.anchor)?.type);
    c.save();
    c.translate(document.camera.dx, document.camera.dy);
    c.scale(document.zoom);
    paintInk(
      c,
      p,
      darkPaper ? inkOnDark(gesture.color, gesture.tool) : gesture.color,
      gesture.width,
      gesture.tool,
      brush: fitted == null ? gesture.tailBrush : gesture.brush,
      darkPaper: darkPaper,
      markerPath: fitted == null ? gesture.markerPath(forecast) : null,
    );
    c.restore();
  }

  @override
  bool shouldRepaint(CanvasInkTail old) => old.document != document || old.dark != dark;
  @override
  bool shouldRebuildSemantics(CanvasInkTail oldDelegate) => false;
}
