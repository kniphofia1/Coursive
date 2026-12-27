import 'pdf_notice.dart';
import '../study_canvas/study_document.dart' show StudyStroke, InkPoint;

import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../core/ink_erase.dart';
import '../../core/ink_curve.dart';
import '../../core/stylus_contact.dart';
import '../study_canvas/study_brush.dart';
import '../study_canvas/study_shape.dart';
import '../study_canvas/study_shape_hold.dart';
import '../study_canvas/study_shape_tail.dart';
import 'dock_document.dart';
import 'dock_painter.dart';

class PDFSheet extends StatefulWidget {
  const PDFSheet({
    super.key,
    required this.pdf,
    required this.number,
    required this.sheets,
    required this.crossings,
    this.textLayer,
    required this.shapeAssist,
    required this.pressureThreshold,
    required this.brush,
    required this.penButtons,
    required this.inkColor,
    required this.penWidth,
    required this.squareTip,
    required this.marker,
    required this.erasing,
    required this.eraseMode,
    required this.eraseRadius,
    required this.onChanged,
  });
  final DockPDF pdf;
  final int number;
  final Widget? textLayer;
  final bool shapeAssist;
  final double? pressureThreshold;
  final StudyBrush? brush;
  final bool penButtons;
  final Set<PDFSheetState> sheets;
  final List<StudyStroke> crossings;
  final bool erasing, squareTip, marker;
  final Color inkColor;
  final double? penWidth;
  final double eraseRadius;
  final String eraseMode;
  final void Function({bool erased}) onChanged;
  @override
  State<PDFSheet> createState() => PDFSheetState();
}

class PDFSheetState extends State<PDFSheet> {
  late Future<Uint8List> image = widget.pdf.render(widget.number);
  int? pointer;
  late Matrix4 _toPaper;
  late double _zoom;
  @override
  void initState() {
    super.initState();
    widget.sheets.add(this);
  }

  Offset _point(PointerEvent event) {
    final p = MatrixUtils.transformPoint(_toPaper, event.position);
    return Offset(
      (p.dx / _paper.width).clamp(0.0, 1 + widget.pdf.margin / 100),
      (p.dy / _paper.height).clamp(0.0, 1.0),
    );
  }

  void startPointer(PointerDownEvent e, Size size, Matrix4 toSheet, {String? gesture}) {
    pointer = e.pointer;
    _toPaper = toSheet;
    // The hit-test transform includes both camera and card scale, even when
    // the retained reader has not rebuilt since the last pinch.
    _zoom = 1 / toSheet.getColumn(0).length;
    _paper = Size(size.width / (1 + widget.pdf.margin / 100), size.height);
    erase = widget.erasing || temporaryEraser(e, buttons: widget.penButtons);
    _inkCurve.reset();
    live = [_point(e)];
    _radius = widget.eraseRadius / _zoom;
    _mode = widget.eraseMode;
    if (gesture == null && !erase) {
      _handle = _handles?.handleAt(_local(live.first), _zoom);
      if (_handle != null) return;
    }
    _dismissHandles();
    if (erase) {
      _processed = 0;
      _preview = DockPageErase(widget.pdf.visiblePage(widget.number), widget.pdf.canEraseStroke);
    } else {
      active = StudyStroke.pdf(
        widget.number,
        live,
        gesture: gesture,
        brush: widget.brush,
        pressures: [isPen(e) ? penPressure(e, pencil: widget.brush?.family == 'pencil') : 1],
        argb: widget.inkColor.toARGB32(),
        width: widget.penWidth == null ? .003 : widget.penWidth! / _paper.width,
        square: widget.squareTip,
        marker: widget.marker,
      );
    }
    _updateIntent(e);
    _queueFrame();
  }

  void movePointer(PointerMoveEvent e) {
    if (e.pointer != pointer) return;
    if (_handle case final index?) {
      _drag = _committedShape?.moveHandle(index, _local(_point(e)));
      _motion.value++;
      return;
    }
    if (_shape != null || !_hold.suppress(e.position)) _append(_point(e), e);
    _updateIntent(e);
    _queueFrame();
  }

  bool get canCrossPage => _shape == null && !_cancelled && _handle == null;

  void crossPage(PointerMoveEvent e) {
    _append(_point(e), e);
    widget.crossings.add(active!);
    finishPointer();
  }

  void commitPointer(PointerUpEvent e) {
    if (e.pointer != pointer) return;
    if (_handle != null) {
      final adjusted = _drag, tail = _tail;
      final changed = adjusted != null && tail != null &&
          tail.replace([tail.last.withPoints(_samples(adjusted.points))]);
      finishPointer();
      if (changed) widget.onChanged(erased: false);
      return;
    }
    _append(_point(e), e);
    var changed = true;
    if (erase) {
      _applyTrail(end: true);
      changed = _preview!.replacements.isNotEmpty;
      widget.pdf.replace(_preview!);
    } else {
      if (_adjusted case final fitted?) _fit(fitted);
      _tail = widget.pdf.record([...widget.crossings, active!], freehand: _freehand);
      _kind = _shape?.kind;
    }
    widget.crossings.clear();
    finishPointer();
    if (changed) widget.onChanged(erased: erase);
  }

  bool erase = false;
  StudyStroke? active;
  List<Offset> live = [];
  DockPageErase? _preview;
  int _processed = 0;
  int? _frame;
  final _motion = ValueNotifier<int>(0);
  final _marks = ValueNotifier<int>(0);
  late Size _paper;
  late double _radius;
  late String _mode;

  final _press = PenPress();
  final _hold = StudyShapeHold();
  final _snap = ShapeSnap();
  final _wiggle = ShapeWiggle();
  StudyShape? _shape;
  List<Offset>? _adjusted;
  StudyStroke? _freehand;
  bool _cancelled = false;
  Offset? _shapeTip;
  Offset _local(Offset p) => Offset(p.dx * _paper.width, p.dy * _paper.height);
  Offset _normal(Offset p) => Offset(p.dx / _paper.width, p.dy / _paper.height);

  ShapeTail? _tail;
  String? _kind;
  int? _handle;
  StudyShape? _drag;

  // Reconstruct local axes from page-normalized points. The paper size
  // and transform may have changed since the previous stylus contact.
  StudyShape? get _committedShape {
    final tail = _tail, kind = _kind;
    if (tail == null || !tail.valid || kind == null || !widget.shapeAssist || widget.erasing) return null;
    return StudyShape(kind, [for (final sample in tail.last.points) _local(sample.p)]);
  }

  StudyShape? get _handles => _drag ?? _committedShape;

  void _dismissHandles() {
    if (_tail == null) return;
    _tail = null;
    _kind = null;
    _motion.value++;
  }

  void _updateIntent(PointerEvent e) {
    if (erase || active == null || widget.crossings.isNotEmpty || _shape != null || _cancelled) return;
    final screen = e.position;
    _press.observe(e, widget.pressureThreshold, () {
      if (active == null) return;
      final at = live.last;
      erase = true;
      active = null;
      live = [at];
      _processed = 0;
      _preview = DockPageErase(widget.pdf.visiblePage(widget.number), widget.pdf.canEraseStroke);
      _queueFrame();
    });
    if (_press.pending || !widget.shapeAssist) {
      _hold.reset();
      return;
    }
    _hold.observe(screen, e.timeStamp, live.length, _recognize);
  }

  bool _recognize() {
    if (!mounted || active == null || _cancelled || erase || _press.pending) return true;
    final raw = live.take(_hold.fitCount(live.length)).map(_local).toList();
    if (raw.isNotEmpty && _hold.retryTip != null) {
      raw.last = MatrixUtils.transformPoint(_toPaper, _hold.retryTip!);
    }
    final fitted = recognizeStudyShape(raw, zoom: _zoom);
    if (fitted == null) return false;
    _shape = fitted;
    _adjusted = fitted.points;
    _freehand = active;
    final tip = _hold.settledTip;
    _shapeTip = tip == null ? _local(live.last) : MatrixUtils.transformPoint(_toPaper, tip);
    _wiggle.reset(_shapeTip! * _zoom);
    unawaited(HapticFeedback.selectionClick());
    if (MediaQuery.disableAnimationsOf(context)) {
      _fit(fitted.points);
    } else {
      _snap.start(fitted, raw, _fit);
    }
    return true;
  }

  bool cancelShapePreview() {
    if (_freehand == null) return false;
    _snap.cancel();
    _hold.reset();
    active = _freehand;
    live = [for (final point in active!.points) point.p];
    _shape = null;
    _adjusted = null;
    _freehand = null;
    _cancelled = true;
    _queueFrame();
    return true;
  }

  List<InkPoint> _samples(List<Offset> points) => [
    for (final p in points.map(_normal))
      InkPoint(Offset(p.dx.clamp(0, 1 + widget.pdf.margin / 100), p.dy.clamp(0, 1)), 1),
  ];

  void _fit(List<Offset> points) {
    final samples = _samples(points);
    live = [for (final point in samples) point.p];
    active = active!.withPoints(samples);
    _queueFrame();
  }

  final _inkCurve = InkCurve();

  void _append(Offset p, PointerEvent event) {
    if (_cancelled) return;
    if (_shape case final fitted?) {
      final pos = _local(p);
      if (_wiggle.add(pos * _zoom, event.timeStamp)) {
        cancelShapePreview();
        return;
      }
      if ((pos - _shapeTip!).distance * _zoom <= 9) {
        if (_adjusted == fitted.points) return;
        _adjusted = fitted.points;
      } else {
        _adjusted = fitted.adjust(_shapeTip!, pos);
      }
      _snap.cancel();
      _fit(_adjusted!);
    } else if (p != live.last) {
      if (erase) {
        live.add(p);
      } else {
        _inkCurve.append(_local(live.last), _local(p), _zoom, (position, t) {
          final q = _normal(position);
          live.add(
            t == 1 ? p : Offset(q.dx.clamp(0, 1 + widget.pdf.margin / 100), q.dy.clamp(0, 1)),
          );
          final previous = active!.points.last.pressure;
          final pressure = isPen(event) && event is! PointerUpEvent
              ? penPressure(event, pencil: widget.brush?.family == 'pencil')
              : previous;
          active!.points.add(InkPoint(live.last, previous + (pressure - previous) * t));
        });
      }
    }
  }

  void _applyTrail({bool end = false}) {
    final preview = _preview;
    if (preview == null || _processed == live.length || (_mode == 'lasso' && !end)) {
      return;
    }
    final section = _processed == 0 ? live : live.sublist(_processed - 1);
    _processed = live.length;
    if (preview.apply(InkEraser(section, _paper, _radius, _mode))) {
      _marks.value++;
    }
  }

  void _queueFrame() {
    if (!erase) {
      _motion.value++;
      return;
    }
    _frame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _frame = null;
      _applyTrail();
      _motion.value++;
    });
  }

  void finishPointer() {
    _press.reset();
    _snap.cancel();
    _hold.reset();
    _shape = null;
    _shapeTip = null;
    _adjusted = null;
    _freehand = null;
    _cancelled = false;
    _handle = null;
    _drag = null;
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _frame = null;
    pointer = null;
    _preview = null;
    active = null;
    live = [];
    _motion.value++;
    _marks.value++;
  }

  @override
  void dispose() {
    widget.sheets.remove(this);
    if (_frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_frame!);
    }
    _press.reset();
    _snap.cancel();
    _hold.reset();
    _motion.dispose();
    _marks.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pdf = widget.pdf, size = pdf.sizes[widget.number - 1];
    final factor = 1 + pdf.margin / 100;
    return AspectRatio(
      aspectRatio: size.aspectRatio * factor,
      child: LayoutBuilder(
        builder: (context, b) {
          final w = b.maxWidth / factor, h = b.maxHeight;
          return ColoredBox(
            color: Colors.white,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: SizedBox(
                    width: w * (1 + pdf.baseMargin / 100),
                    height: h,
                    child: FutureBuilder<Uint8List>(
                      future: image,
                      builder: (ctx, s) {
                        if (s.hasError) {
                          return Center(child: PdfNotice(
                            l10n.canvasPdfPageFailed,
                            () => setState(() => image = pdf.render(widget.number)),
                            label: l10n.canvasPdfReload,
                          ));
                        }
                        if (!s.hasData) {
                          return const Center(child: CircularProgressIndicator.adaptive());
                        }
                        return Image.memory(s.data!, fit: BoxFit.fill, gaplessPlayback: true);
                      },
                    ),
                  ),
                ),
                Stack(
                  fit: StackFit.expand,
                  children: [
                    RepaintBoundary(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([_marks, pdf.canvasChanges]),
                        builder: (_, child) {
                          final marks =
                              _preview?.visible ??
                              [
                                ...pdf.visiblePage(widget.number),
                                for (final s in widget.crossings)
                                  if (s.page == widget.number) s,
                              ];
                          // Keep complete blocks in a retained layer. Appending
                          // a short stroke normally invalidates just the tail.
                          final tail = marks.length ~/ 64 * 64;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              for (var block = 0; block < tail; block += 64)
                                RepaintBoundary(
                                  child: CustomPaint(
                                    isComplex: true,
                                    painter: DockInk(
                                      marks,
                                      w,
                                      h,
                                      null,
                                      0,
                                      start: block,
                                      end: block + 64,
                                    ),
                                  ),
                                ),
                              RepaintBoundary(
                                child: CustomPaint(
                                  key: const ValueKey('pdf-committed-ink'),
                                  painter: DockInk(
                                    marks,
                                    w,
                                    h,
                                    null,
                                    0,
                                    start: tail,
                                    end: marks.length,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                    RepaintBoundary(
                      child: TapRegion(
                        onTapInside: (event) {
                          if (event.kind == PointerDeviceKind.touch && pointer == null) _dismissHandles();
                        },
                        onTapOutside: (_) => _dismissHandles(),
                        child: CustomPaint(
                          key: const ValueKey('pdf-live-ink'),
                          painter: DockLivePageInk(this, w, h),
                        ),
                      ),
                    ),
                  ],
                ),
                if (widget.textLayer case final layer?)
                  Positioned(left: 0, top: 0, width: w, height: h, child: layer),
              ],
            ),
          );
        },
      ),
    );
  }
}

class DockLivePageInk extends CustomPainter {
  DockLivePageInk(this.sheet, this.w, this.h)
      : super(repaint: Listenable.merge([sheet._motion, sheet.widget.pdf.canvasChanges]));
  final PDFSheetState sheet;
  final double w, h;
  Offset? get cursor => sheet.erase && sheet.pointer != null ? sheet.live.last : null;
  @override
  void paint(Canvas canvas, Size size) {
    DockInk(
      [?sheet.active],
      w,
      h,
      cursor,
      sheet.pointer == null ? 0 : sheet._radius,
      live: true,
      lasso: cursor != null && sheet._mode == 'lasso' ? sheet.live : null,
    ).paint(canvas, size);
    if (sheet._handles case final shape?) {
      Offset project(Offset local) {
        final p = sheet._normal(local);
        return Offset(p.dx * w, p.dy * h);
      }
      final scale = sheet._zoom;
      final outline = Paint()
        ..color = const Color(0xff42639a)
        ..strokeWidth = 1.5 / scale
        ..style = PaintingStyle.stroke;
      if (sheet._drag != null) {
        canvas.drawPath(Path()..addPolygon(shape.points.map(project).toList(), false), outline);
      }
      final fill = Paint()..color = Colors.white;
      for (final point in shape.handles) {
        canvas.drawCircle(project(point), 4 / scale, fill);
        canvas.drawCircle(project(point), 4 / scale, outline);
      }
    }
  }

  @override
  bool shouldRepaint(DockLivePageInk old) => old.w != w || old.h != h || old.sheet != sheet;
}
