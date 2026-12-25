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

/// Reuse the card pixels only while two fingers move the camera. Its live
/// widget tree stays mounted so scroll position, selection and editing survive.
class CanvasPinchWorldPreview extends StatelessWidget {
  const CanvasPinchWorldPreview({
    super.key,
    required this.enabled,
    required this.pinching,
    required this.ratio,
    required this.child,
    this.panning,
  });
  final bool enabled;
  final ValueListenable<bool> pinching;
  final ValueListenable<bool>? panning;
  final double ratio;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return ListenableBuilder(
      listenable: panning == null ? pinching : Listenable.merge([pinching, panning]),
      child: child,
      builder: (_, body) => CanvasPinchCardPreview(
        active: pinching.value || (panning?.value ?? false),
        pixelRatio: ratio,
        child: body!,
      ),
    );
  }
}

class CanvasPinchCardPreview extends StatefulWidget {
  const CanvasPinchCardPreview({
    super.key,
    required this.active,
    required this.pixelRatio,
    required this.child,
  });
  final double pixelRatio;
  final bool active;
  final Widget child;

  @override
  State<CanvasPinchCardPreview> createState() => _PinchCardPreviewState();
}

class _PinchCardPreviewState extends State<CanvasPinchCardPreview> {
  late final _controller = SnapshotController(allowSnapshotting: widget.active);

  @override
  void didUpdateWidget(CanvasPinchCardPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.allowSnapshotting = widget.active;
    if (widget.active && (oldWidget.pixelRatio != widget.pixelRatio || oldWidget.child != widget.child)) {
      _controller.clear();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(devicePixelRatio: widget.pixelRatio),
      child: SnapshotWidget(
        controller: _controller,
        mode: SnapshotMode.permissive,
        child: MediaQuery(data: media, child: widget.child),
      ),
    );
  }
}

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
    for (var y = camera.dy % spacing; y < s.height; y += spacing) {
      if (style == 'ruled' || style == 'grid') {
        c.drawLine(Offset(0, y), Offset(s.width, y), line);
      } else {
        for (var x = camera.dx % spacing; x < s.width; x += spacing) {
          c.drawCircle(Offset(x, y), .8, line);
        }
      }
    }
    if (style == 'grid') {
      for (var x = camera.dx % spacing; x < s.width; x += spacing) {
        c.drawLine(Offset(x, 0), Offset(x, s.height), line);
      }
    }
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
    required this.cache,
    required this.pixelRatio,
  });
  final CanvasInkScene painter;
  final bool cache;
  final double pixelRatio;
  @override
  State<CanvasStoredInkLayer> createState() => _StoredInkLayerState();
}

class _StoredInkLayerState extends State<CanvasStoredInkLayer> {
  late final controller = SnapshotController(allowSnapshotting: widget.cache);
  @override
  void didUpdateWidget(CanvasStoredInkLayer old) {
    super.didUpdateWidget(old);
    controller.allowSnapshotting = widget.cache;
    if (widget.cache &&
        (widget.painter.shouldRepaint(old.painter) || (widget.pixelRatio - old.pixelRatio).abs() > .001)) {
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
    if (!widget.cache) return ink;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(devicePixelRatio: widget.pixelRatio),
      child: SnapshotWidget(controller: controller, child: ink),
    );
  }
}

class CanvasInkScene extends CustomPainter {
  CanvasInkScene(this.ink, this.stage, this.pictures);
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
      if (!d.strokeVisible(stroke)) continue;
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
    c.translate(-stage.left, -stage.top);
    pictures.paint(c, ink);
    c.restore();
  }

  @override
  bool shouldRepaint(CanvasInkScene old) => old.stage != stage || !listEquals(ink, old.ink);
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
