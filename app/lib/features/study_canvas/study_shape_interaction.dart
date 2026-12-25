import 'canvas_ports.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import 'study_document.dart';
import 'study_shape.dart';

mixin StudyShapeInteraction on InkInputBase {
  void _cancelShapeHold() {
    shapeTimer?.cancel();
    shapeTimer = null;
    shapeHoldOrigin = null;
  }

  @override
  void resetShape() {
    _cancelShapeHold();
    pendingShape = null;
    shapeHandle = null;
    shapePreview = null;
  }

  @override
  void watchShape(PointerEvent event) {
    if (!canvasScope.tools.presets[canvasScope.tools.presetIndex].shapeAssist ||
        contacts.holding ||
        inkGesture.press.pending ||
        pendingShape != null ||
        !canvasScope.viewport.inking) {
      _cancelShapeHold();
      return;
    }
    if (shapeHoldOrigin != null && (event.localPosition - shapeHoldOrigin!).distance <= 6) {
      return;
    }
    _cancelShapeHold();
    shapeHoldOrigin = event.localPosition;
    final pointer = event.pointer;
    shapeTimer = Timer(const Duration(milliseconds: 700), () {
      shapeTimer = null;
      if (!mounted ||
          drawingPointer != pointer ||
          inkGesture.press.pending ||
          ModalRoute.of(context)?.isCurrent == false ||
          inkGesture.points.length < 3) {
        return;
      }
      final shape = recognizeStudyShape([for (final p in inkGesture.points) p.p], zoom: document!.zoom);
      final local = contacts.positionOf(pointer);
      if (shape == null || local == null) return;
      clearPrediction();
      pendingShape = shape;
      shapeHandle = canvasScope.viewport.toWorld(local);
      final pressure = inkGesture.points.fold<double>(0, (a, b) => a + b.pressure) / inkGesture.points.length;
      shapePreview = [for (final p in shape.points) InkPoint(p, pressure)];
      inkGesture.clearPrefix();
      canvasScope.scene.repaintInk();
    });
  }

  @override
  void adjustShape(Offset point) {
    // Ignore sensor jitter before the user deliberately adjusts the fitted shape.
    final points = (point - shapeHandle!).distance * document!.zoom <= 6
        ? pendingShape!.points
        : pendingShape!.adjust(shapeHandle!, point);
    final pressure = shapePreview!.first.pressure;
    shapePreview = [for (final p in points) InkPoint(p, pressure)];
    canvasScope.scene.repaintInk();
  }
}
