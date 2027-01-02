import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../core/stylus_contact.dart';
import '../../../l10n/l10n.dart';
import '../../../widgets/states.dart';
import '../model/canvas_pointer_policy.dart';
import '../model/study_document.dart';
import 'canvas_ports.dart';

/// Ink shares the reader's scroll and zoom transform.
class ReaderInk extends StatefulWidget {
  const ReaderInk(this.owner, this.card, {super.key, this.space = InkSpace.world, this.image, required this.child});
  final CanvasScope owner;
  final StudyCard card;
  final Widget child;
  final InkSpace space;
  final Rect? image;

  @override
  State<ReaderInk> createState() => _ReaderInkState();
}

class _ReaderInkState extends State<ReaderInk> {
  final _paint = ValueNotifier(0);
  final _ink = EagerGestureRecognizer();
  final _trail = <Offset>[];
  StudyDocument? _gestureDoc;
  StudyStroke? _draft;
  int? _pointer;
  int _revision = -1, _budget = 0;
  double _radius = 0;
  String? _erase;
  StudyCard get card => widget.card;
  DrawingToolsBase get tools => widget.owner.tools;
  bool get pdf => widget.space == InkSpace.pdf;
  String get anchor => pdf && card.pdfColumn.isNotEmpty ? card.pdfColumn : card.id;
  int get page => pdf ? pdfInkPage(card) : 0;
  Offset get origin =>
      widget.image?.topLeft ?? card.contentRect.topLeft + Offset(0, cardHeaderHeight * card.contentScale);
  double _scale(Size s) => pdf
      ? s.width
      : (widget.space == InkSpace.markdown
            ? 1
            : (widget.image == null ? 1 / card.contentScale : s.width / widget.image!.width));

  Offset _stored(Offset p, Size size) {
    if (pdf) return Offset(p.dx / size.width, p.dy / size.height);
    if (widget.space == InkSpace.markdown) return p;
    return card.mapWorld(origin + p / _scale(size), StudyCardTransform(card).angle);
  }

  void _begin(PointerDownEvent event) {
    final temporary = temporaryEraser(event, buttons: widget.owner.input.penButtons);
    if (!temporary && !CanvasPointerPolicy.inkContact(event, CanvasPointerPolicy(tools.activeTool).draws)) return;
    _ink.addPointer(event);
    final d = widget.owner.document;
    if (_pointer != null || d == null || !d.editable(card.layer)) return;
    final box = context.findRenderObject()! as RenderBox;
    final zoom = math.max(.001, box.getTransformTo(null).entry(0, 0).abs());
    final scale = _scale(box.size) * zoom;
    if (temporary || tools.activeTool == StudyTool.eraser) {
      if (d.erasing) return;
      d.beginErase();
      _erase = tools.eraserMode;
      _radius = tools.eraserSize / zoom;
    } else {
      if (!d.editable(d.activeLayer)) return;
      final remaining = 499900 - d.inkPointCount, marker = tools.brush.family == 'highlighter';
      _budget = marker || widget.space != InkSpace.world
          ? math.min(20000, remaining)
          : math.min(20000, math.min(remaining * 64 ~/ 65, (29999 - d.strokes.length) * 64));
      if (_budget <= 0 || d.strokes.length >= 29000 || d.inkPointCount >= 490000) {
        return widget.owner.toast(l10n.studyInkLimit, kind: ToastKind.warning);
      }
      final minWidth = widget.space == InkSpace.world ? StudyStroke.minWidth : 0.0;
      _draft = StudyStroke(
        id: studyId(),
        layer: d.activeLayer,
        anchor: anchor,
        page: page,
        space: widget.space,
        points: [],
        width: (tools.penWidth / scale).clamp(minWidth, StudyStroke.maxWidth),
        color: tools.penColor,
        brush: tools.brush,
        tool: marker ? 'highlighter' : 'pen',
      );
    }
    _gestureDoc = d;
    _revision = d.edit;
    _pointer = event.pointer;
    _sample(event);
  }

  void _sample(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (!identical(_gestureDoc, widget.owner.document)) return _finish(event.pointer, cancel: true);
    final p = event.localPosition, size = context.size!;
    if (!size.contains(p)) return;
    if (_draft case final stroke?) {
      if (stroke.points.length >= _budget) return;
      stroke.points.add(InkPoint(_stored(p, size), penPressure(event, pencil: stroke.brush?.family == 'pencil')));
    } else {
      if (_erase != 'lasso') {
        _cut([_trail.lastOrNull ?? p, p], size);
        _trail.clear();
      }
      _trail.add(p);
    }
    _paint.value++;
  }

  void _cut(List<Offset> points, Size size) {
    final d = _gestureDoc!, limited = d.cutLimited;
    final trail = [for (final p in points) _stored(p, size)];
    final radius = pdf ? _radius : _radius / _scale(size);
    d.eraseOnCard(card, widget.space, trail, size, radius, _erase!);
    if (!limited && d.cutLimited) widget.owner.toast(l10n.studyCanvasEraseLimit, kind: ToastKind.warning);
  }

  void _finish(int pointer, {bool cancel = false}) {
    if (_pointer != pointer) return;
    final d = _gestureDoc!;
    cancel |= !identical(d, widget.owner.document) || d.edit != _revision;
    cancel = cancel || d.cardById(card.id) != card || !d.editable(card.layer);
    if (_erase != null) {
      if (!cancel && _erase == 'lasso') _cut(_trail, context.size!);
      d.finishErase(cancel: cancel);
    } else if (!cancel && d.editable(_draft!.layer)) {
      d.addStroke(_draft!);
    }
    _gestureDoc = null;
    _erase = null;
    _draft = null;
    _trail.clear();
    _pointer = null;
    _paint.value++;
  }

  @override
  void dispose() {
    if (_erase != null) _gestureDoc!.finishErase(cancel: true);
    _ink.dispose();
    _paint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: _begin,
    onPointerMove: _sample,
    onPointerUp: (e) => _finish(e.pointer),
    onPointerCancel: (e) => _finish(e.pointer, cancel: true),
    child: CustomPaint(foregroundPainter: _ReaderPaint(this), child: widget.child),
  );
}

class _ReaderPaint extends CustomPainter {
  _ReaderPaint(this.reader) : cursor = Theme.of(reader.context).colorScheme.primary, super(repaint: reader._paint);
  final _ReaderInkState reader;
  final Color cursor;

  @override
  void paint(Canvas canvas, Size size) {
    final card = reader.card, d = reader.widget.owner.document;
    if (d == null) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    if (reader.widget.space == InkSpace.world) {
      final center = card.rect.center, origin = reader.origin;
      canvas.scale(reader._scale(size));
      canvas.translate(center.dx - origin.dx, center.dy - origin.dy);
      canvas.rotate(-StudyCardTransform(card).angle);
      canvas.translate(-center.dx, -center.dy);
    }
    void draw(StudyStroke stroke) => (reader.pdf ? pdfPixels(stroke, size) : stroke).paint(canvas);

    // Markdown history is already drawn by RetainedInk below the live layer.
    if (reader.widget.space != InkSpace.markdown) {
      for (final s in d.inkOnCard(reader.anchor)) {
        if (s.space == reader.widget.space && s.page == reader.page && d.visible(s.layer)) draw(s);
      }
    }
    if (reader._draft case final draft?) draw(draft);
    canvas.restore();
    if (reader._trail.isEmpty) return;
    final paint = Paint()..style = PaintingStyle.stroke;
    paint.color = cursor;
    if (reader._erase == 'lasso') {
      canvas.drawPath(Path()..addPolygon(reader._trail, true), paint);
    } else {
      canvas.drawCircle(reader._trail.last, reader._radius, paint);
    }
  }

  @override
  bool shouldRepaint(_ReaderPaint old) => true;
}
