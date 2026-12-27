import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'canvas_ports.dart';
import 'study_document.dart';
import 'study_shape.dart';
import 'study_shape_hold.dart';
import 'study_shape_tail.dart';

typedef _ShapeEdit = ({ShapeTail tail, StudyStroke stroke, StudyShape shape});

mixin StudyShapeInteraction on InkInputBase {
  final _snap = ShapeSnap();
  final _wiggle = ShapeWiggle();
  Offset? _tip;
  double _pressure = 1;
  bool _cancelled = false;
  StudyShape? _adjusted;
  _ShapeEdit? _edit;
  int? _handle;
  StudyShape? _drag;

  @override
  StudyShape? pendingShape;
  @override
  List<InkPoint>? shapePreview;

  @override
  void resetShape() {
    // Pen up retains the current handles. Attaching a different document
    // must release the former document and its editable tail.
    if (_edit?.tail.document != document) _edit = null;
    inkGesture.hold.reset();
    _snap.cancel();
    _cancelled = false;
    pendingShape = null;
    _tip = null;
    shapePreview = null;
    _adjusted = null;
    _handle = null;
    _drag = null;
  }

  @override
  void watchShape(PointerEvent event) {
    if (!canvasScope.tools.presets[canvasScope.tools.presetIndex].shapeAssist ||
        inkGesture.press.pending ||
        pendingShape != null ||
        _cancelled ||
        !canvasScope.viewport.inking) {
      inkGesture.hold.reset();
      return;
    }
    final pointer = event.pointer;
    inkGesture.hold.observe(
      event.localPosition,
      event.timeStamp,
      inkGesture.points.length,
      () => _fit(pointer),
    );
  }

  bool _fit(int pointer) {
    if (!mounted ||
        drawingPointer != pointer ||
        _cancelled ||
        inkGesture.press.pending ||
        ModalRoute.of(context)?.isCurrent == false ||
        !canvasScope.viewport.inking ||
        document == null) {
      return true;
    }
    final count = inkGesture.hold.fitCount(inkGesture.points.length);
    if (count < 3 || count > 20000) return false;
    final raw = [for (final p in inkGesture.points.take(count)) p.p];
    if (inkGesture.hold.retryTip case final tip?) {
      raw.last = canvasScope.viewport.toWorld(tip);
    }
    final shape = recognizeStudyShape(raw, zoom: document!.zoom);
    final local = inkGesture.hold.settledTip ?? contacts.positionOf(pointer);
    if (shape == null || local == null) return false;
    clearPrediction();
    pendingShape = _adjusted = shape;
    _tip = canvasScope.viewport.toWorld(local);
    _wiggle.reset(local);
    _pressure =
        inkGesture.points
            .take(count)
            .fold<double>(0, (a, b) => a + b.pressure) /
        count;
    inkGesture.clearPrefix();
    unawaited(HapticFeedback.selectionClick());
    if (MediaQuery.disableAnimationsOf(context)) {
      _show(shape.points);
    } else {
      _snap.start(shape, raw, _show);
    }
    return true;
  }

  List<InkPoint> _ink(List<Offset> points) => [
    for (final p in points) InkPoint(p, _pressure),
  ];

  void _show(List<Offset> points) {
    shapePreview = _ink(points);
    canvasScope.scene.repaintInk();
  }

  @override
  bool cancelShapePreview() {
    if (pendingShape == null) return false;
    resetShape();
    _cancelled = true;
    canvasScope.scene.repaintInk();
    return true;
  }

  bool updateShape(PointerMoveEvent event, Offset point) {
    if (_cancelled) return true;
    if (_handle case final handle?) {
      if (handleShape != null) {
        _drag = _edit!.shape.moveHandle(handle, point);
        cursor.value++;
      }
      return true;
    }
    final shape = pendingShape;
    if (shape == null) return false;
    if (_wiggle.add(event.localPosition, event.timeStamp)) {
      cancelShapePreview();
      return true;
    }
    if ((point - _tip!).distance * document!.zoom <= 9) {
      if (_adjusted == shape) return true;
      _adjusted = shape;
    } else {
      _adjusted = StudyShape(shape.kind, shape.adjust(_tip!, point));
    }
    _snap.cancel();
    _show(_adjusted!.points);
    return true;
  }

  @override
  StudyShape? get handleShape {
    final edit = _edit;
    if (edit == null ||
        edit.tail.document != document ||
        !edit.tail.valid ||
        !canvasScope.viewport.inking) {
      return null;
    }
    return _drag ?? edit.shape;
  }

  @override
  bool get movingShapeHandle => _drag != null;

  bool pickShapeHandle(Offset world, {required bool enabled}) {
    if (_edit == null) return false;
    final shape = handleShape;
    if (enabled && shape != null) {
      _handle = shape.handleAt(world, document!.zoom);
      if (_handle != null) return true;
    }
    _edit = null;
    cursor.value++;
    return false;
  }

  void finishInk(PointerEvent event, StudyDocument d) {
    if (_handle != null) {
      _finishHandle(d);
      return;
    }
    if (!_cancelled && pendingShape == null && inkGesture.points.isNotEmpty) {
      inkGesture.append(
        d,
        canvasScope.viewport.toWorld(event.localPosition),
        inkGesture.points.last.pressure,
        lift: true,
      );
    }
    final stroke = inkGesture.stroke(d),
        shape = _adjusted,
        index = d.strokes.length;
    final fitted = shape == null ? null : _ink(shape.points);
    canvasScope.edits.commitStroke(stroke, fitted);
    if (shape != null && fitted != null) {
      _edit = (
        tail: ShapeTail(d.strokes, index, d),
        stroke: stroke.withPoints(fitted),
        shape: shape,
      );
    }
  }

  void _finishHandle(StudyDocument d) {
    final edit = _edit, shape = _drag;
    if (edit == null ||
        !edit.tail.valid ||
        edit.tail.document != d ||
        shape == null) {
      return;
    }
    final updated = edit.stroke.withPoints([
      for (final p in shape.points)
        InkPoint(p, edit.stroke.points.first.pressure),
    ]);
    final pieces = StudyDocument.chunks(d.storeStroke(updated));
    if (edit.tail.replace(pieces)) {
      _edit = (tail: edit.tail, stroke: updated, shape: shape);
    }
  }
}
