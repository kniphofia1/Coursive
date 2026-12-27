import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'canvas_tool_widgets.dart';

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'study_document.dart';

/// The same centered BoxFit.contain rectangle as the inline card, in the
/// card's unrotated coordinates. The border, header and resize grip scale
/// with its content. Ink itself always lives in canvas world coordinates.
Rect studyImagePaper(StudyCard card, Size pixels, double border) {
  final frame = card.contentRect.deflate(border * card.contentScale);
  final top = frame.top + 36 * card.contentScale;
  final body = Rect.fromLTWH(
    frame.left,
    top,
    math.max(1, frame.width),
    math.max(1, frame.bottom - 16 * card.contentScale - top),
  );
  return Alignment.center.inscribe(applyBoxFit(BoxFit.contain, pixels, body.size).destination, body);
}

Widget studyImageViewport({required Widget child, bool drawing = false, Key? key}) =>
    InteractiveViewer(key: key, maxScale: 12, panEnabled: !drawing, scaleEnabled: !drawing, child: child);

class StudyImageReader extends StatefulWidget {
  const StudyImageReader({
    super.key,
    required this.image,
    required this.document,
    required this.card,
    required this.border,
    required this.color,
    required this.width,
    required this.brush,
    required this.pressure,
    required this.onLimit,
  });

  final ImageProvider image;
  final StudyDocument document;
  final StudyCard card;
  final double border, width;
  final int color;
  final StudyBrush brush;
  final double Function(PointerEvent) pressure;
  final VoidCallback onLimit;

  @override
  State<StudyImageReader> createState() => _StudyImageReaderState();
}

class _StudyImageReaderState extends State<StudyImageReader> {
  ImageInfo? _image;
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_loaded, onError: _error);
  bool _failed = false, _drawing = false;
  int? _pointer;
  int _revision = -1, _budget = 0;
  final _points = <InkPoint>[];
  final _paint = _InkRepaint();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(StudyImageReader old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image) _resolve();
  }

  void _resolve() {
    final next = widget.image.resolve(createLocalImageConfiguration(context));
    if (_stream?.key == next.key) return;
    _stream?.removeListener(_listener);
    _image?.dispose();
    _image = null;
    _failed = false;
    _pointer = null;
    _points.clear();
    _stream = next;
    next.addListener(_listener);
  }

  void _loaded(ImageInfo info, bool synchronous) {
    _image?.dispose();
    setState(() {
      _image = info;
      _failed = false;
    });
  }

  void _error(Object error, StackTrace? stack) {
    setState(() => _failed = true);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _image?.dispose();
    _paint.dispose();
    super.dispose();
  }

  void _sample(PointerEvent event, Size size, Rect paper) {
    if (event.pointer != _pointer || _points.length >= _budget) return;
    final at = event.localPosition;
    if (!(Offset.zero & size).contains(at)) return;
    final card = widget.card;
    final world = card.mapWorld(
      Offset(paper.left + at.dx * paper.width / size.width, paper.top + at.dy * paper.height / size.height),
      card.rotation + card.quarterTurns * math.pi / 2,
    );
    if (_points.isNotEmpty && (_points.last.p - world).distanceSquared < .01) {
      return;
    }
    _points.add(InkPoint(world, widget.pressure(event)));
    _paint.changed();
  }

  void _begin(PointerDownEvent event, Size size, Rect paper) {
    if (!_drawing || _pointer != null || event.buttons != kPrimaryButton) {
      return;
    }
    final d = widget.document;
    if (!d.editable(widget.card.layer) || !d.editable(d.activeLayer)) return;
    if (d.strokes.length >= 29000 || d.inkPointCount >= 490000) {
      widget.onLimit();
      return;
    }
    _revision = d.edit;
    _budget = math.min(20000, 499900 - d.inkPointCount);
    _pointer = event.pointer;
    _sample(event, size, paper);
  }

  void _finish(int pointer, {bool cancel = false}) {
    if (_pointer != pointer) return;
    final d = widget.document, c = widget.card;
    if (!cancel &&
        d.edit == _revision &&
        d.cards.contains(c) &&
        d.editable(c.layer) &&
        d.editable(d.activeLayer) &&
        _points.isNotEmpty) {
      final enableUndo = !d.canUndo;
      d.addStroke(
        StudyStroke(
          id: studyId(),
          layer: d.activeLayer,
          anchor: c.id,
          page: c.type == 'pdf' ? c.page : 0,
          points: List.of(_points),
          width: widget.width,
          color: widget.color,
          brush: widget.brush,
          tool: widget.brush.family == 'highlighter' ? 'highlighter' : 'pen',
        ),
      );
      if (enableUndo) setState(() {});
    }
    _points.clear();
    _pointer = null;
    _paint.changed();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image?.image;
    if (_failed) return Center(child: Text(l10n.studyEvidenceMissing));
    if (image == null) return const Center(child: CircularProgressIndicator());
    final pixels = Size(image.width.toDouble(), image.height.toDouble());
    final paper = studyImagePaper(widget.card, pixels, widget.border);
    final d = widget.document;
    return Stack(
      fit: StackFit.expand,
      children: [
        LayoutBuilder(
          builder: (context, box) {
            final size = applyBoxFit(BoxFit.contain, pixels, box.biggest).destination;
            return studyImageViewport(
              key: const ValueKey('study-image-zoom'),
              drawing: _drawing,
              child: Center(
                child: SizedBox.fromSize(
                  size: size,
                  child: Listener(
                    key: const ValueKey('study-image-surface'),
                    onPointerDown: (e) => _begin(e, size, paper),
                    onPointerMove: (e) => _sample(e, size, paper),
                    onPointerUp: (e) => _finish(e.pointer),
                    onPointerCancel: (e) => _finish(e.pointer, cancel: true),
                    child: ColoredBox(
                      color: Colors.white,
                      child: CustomPaint(
                        foregroundPainter: _ImageInk(widget, paper, _points, _paint),
                        child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.high),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
        Positioned(
          top: Space.sm,
          right: Space.sm,
          child: GlassSurface(
            radius: Corners.full,
            depth: GlassDepth.float,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  key: const ValueKey('study-image-annotate'),
                  tooltip: l10n.studyImageAnnotate,
                  style: canvasToolFeedback(context),
                  iconSize: 18,
                  icon: const Icon(Icons.draw_outlined),
                  isSelected: _drawing,
                  onPressed: !d.editable(widget.card.layer) || !d.editable(d.activeLayer)
                      ? null
                      : () => setState(() => _drawing = !_drawing),
                ),
                IconButton(
                  tooltip: l10n.commonUndo,
                  style: canvasToolFeedback(context),
                  iconSize: 18,
                  icon: const Icon(Icons.undo),
                  onPressed: d.canUndo ? d.undo : null,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ImageInk extends CustomPainter {
  _ImageInk(this.reader, this.paper, this.draft, Listenable repaint) : super(repaint: repaint);
  final StudyImageReader reader;
  final Rect paper;
  final List<InkPoint> draft;
  @override
  void paint(Canvas canvas, Size size) {
    final card = reader.card, center = card.rect.center;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / paper.width, size.height / paper.height);
    canvas.translate(center.dx - paper.left, center.dy - paper.top);
    canvas.rotate(-card.rotation - card.quarterTurns * math.pi / 2);
    canvas.translate(-center.dx, -center.dy);
    for (final stroke in reader.document.inkOnCard(card.id)) {
      if (reader.document.visible(stroke.layer) && (stroke.page == 0 || stroke.page == card.page)) {
        stroke.paint(canvas);
      }
    }
    if (draft.isNotEmpty) {
      paintInk(
        canvas,
        draft,
        reader.color,
        reader.width,
        reader.brush.family == 'highlighter' ? 'highlighter' : 'pen',
        brush: reader.brush,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ImageInk old) => true;
}

class _InkRepaint extends ChangeNotifier {
  void changed() => notifyListeners();
}
