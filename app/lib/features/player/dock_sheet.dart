import '../study_canvas/study_document.dart' show StudyStroke, InkPoint;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../l10n/l10n.dart';
import '../../core/ink_erase.dart';
import '../../core/ink_curve.dart';
import '../../core/stylus_contact.dart';
import '../study_canvas/study_brush.dart';
import '../study_canvas/study_shape.dart';
import 'dock_document.dart';
import '../study_canvas/rendered_ink.dart';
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
    required this.zoom,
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
  final double zoom;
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
    _paper = Size(size.width / (1 + widget.pdf.margin / 100), size.height);
    erase = widget.erasing || temporaryEraser(e, buttons: widget.penButtons);
    _inkCurve.reset();
    live = [_point(e)];
    _radius = widget.eraseRadius;
    _mode = widget.eraseMode;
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
    _append(_point(e), e);
    _updateIntent(e);
    _queueFrame();
  }

  void crossPage(PointerMoveEvent e) {
    _append(_point(e), e);
    widget.crossings.add(active!);
    finishPointer();
  }

  void commitPointer(PointerUpEvent e) {
    if (e.pointer != pointer) return;
    _append(_point(e), e);
    var changed = true;
    if (erase) {
      _applyTrail(end: true);
      changed = _preview!.replacements.isNotEmpty;
      widget.pdf.replace(_preview!);
    } else {
      widget.pdf.record([...widget.crossings, active!]);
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
  Timer? _shapeHold;
  Offset? _holdAt;
  StudyShape? _shape;
  Offset? _shapeTip;
  Offset _local(Offset p) => Offset(p.dx * _paper.width, p.dy * _paper.height);
  Offset _normal(Offset p) => Offset(p.dx / _paper.width, p.dy / _paper.height);
  void _updateIntent(PointerEvent e) {
    if (erase || active == null || widget.crossings.isNotEmpty) return;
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
    if (_press.pending) {
      _shapeHold?.cancel();
      _holdAt = null;
      return;
    }
    if (!widget.shapeAssist || _shape != null || live.length < 3) return;
    if (_holdAt != null && (screen - _holdAt!).distance <= 6) return;
    _holdAt = screen;
    _shapeHold?.cancel();
    _shapeHold = Timer(const Duration(milliseconds: 700), () {
      final fitted = recognizeStudyShape(live.map(_local).toList(), zoom: widget.zoom);
      if (fitted == null || active == null) return;
      _shape = fitted;
      _shapeTip = _local(live.last);
      _fit(fitted.points);
    });
  }

  void _fit(List<Offset> points) {
    live = points.map(_normal).toList();
    active = active!.withPoints([for (final p in live) InkPoint(p, 1)]);
    _queueFrame();
  }

  final _inkCurve = InkCurve();

  void _append(Offset p, PointerEvent event) {
    if (_shape case final fitted?) {
      final pos = _local(p);
      _fit(
        (pos - _shapeTip!).distance * widget.zoom <= 6
            ? fitted.points
            : fitted.adjust(_shapeTip!, pos),
      );
    } else if (p != live.last) {
      if (erase) {
        live.add(p);
      } else {
        _inkCurve.append(_local(live.last), _local(p), widget.zoom, (position, t) {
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
    _shapeHold?.cancel();
    _shapeHold = null;
    _shape = null;
    _shapeTip = _holdAt = null;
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
    _shapeHold?.cancel();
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
                          return TextButton(
                            onPressed: () => setState(() => image = pdf.render(widget.number)),
                            child: Text(l10n.commonRetry),
                          );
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
                          final raw =
                              _preview?.visible ??
                              [
                                ...pdf.visiblePage(widget.number),
                                for (final s in widget.crossings)
                                  if (s.page == widget.number) s,
                              ];
                          // Keep complete blocks in a retained layer. Appending
                          // a short stroke normally invalidates just the tail.
                          final groups = pdf.review?.visible;
                          final indexed = groups == null || groups.isEmpty ? null : {for (final s in raw) s.id: s};
                          final rendered = RenderedInkLayer(groups ?? const [], (id) {
                            final s = indexed?[id];
                            return s?.withPoints(s.mappedPoints((p) => Offset(p.dx * w, p.dy * h)), width: s.width * w);
                          });
                          final marks = rendered.hidden.isEmpty
                              ? raw
                              : [
                                  for (final s in raw)
                                    if (!rendered.hidden.contains(s.id)) s,
                                  for (final s in rendered.vectors)
                                    s.withPoints(s.mappedPoints((p) => Offset(p.dx / w, p.dy / h)), width: s.width / w),
                                ];
                          final tail = marks.length ~/ 64 * 64;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              ...rendered.widgets(),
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
                      child: CustomPaint(
                        key: const ValueKey('pdf-live-ink'),
                        painter: DockLivePageInk(this, w, h),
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
  DockLivePageInk(this.sheet, this.w, this.h) : super(repaint: sheet._motion);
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
      sheet.widget.eraseRadius,
      live: true,
      lasso: cursor != null && sheet._mode == 'lasso' ? sheet.live : null,
    ).paint(canvas, size);
  }

  @override
  bool shouldRepaint(DockLivePageInk old) => old.w != w || old.h != h || old.sheet != sheet;
}
