import 'package:flutter/foundation.dart';
import 'package:flutter/animation.dart';
import 'package:flutter/scheduler.dart';

import 'canvas_guides.dart';

import 'canvas_snap.dart';
import 'study_selection_geometry.dart';
import 'study_transform.dart';

class CanvasSelectionTransform {
  // Selection decoration and the tools displaying the selection share this
  // invalidation boundary. Content widgets are not subscribers.
  final controls = ValueNotifier(0);
  int? _lassoFrame;

  // The caller retains the latest box (and all freehand samples). Only the
  // preview is coalesced. Pointer up resolves exact membership synchronously.
  void scheduleLasso(VoidCallback preview) {
    _lassoFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _lassoFrame = null;
      preview();
    });
  }

  void cancelLasso() {
    if (_lassoFrame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
      _lassoFrame = null;
    }
  }

  void dispose() {
    cancelLasso();
    _guideFade?.dispose();
    transformSession?.dispose();
    controls.dispose();
  }

  ({Set<String> cards, Set<String> ink})? boxPreview;
  Offset? rotatePivot;
  double rotateLast = 0;
  StudyTransformSession? transformSession;
  CanvasSnap? drag;
  GripSnap? grip;
  AnimationController? _guideFade;
  List<Measure> guides = const [];
  bool _showing = false;
  double get opacity => _guideFade?.value ?? 1;

  bool presentGuides(
    TickerProvider vsync,
    ValueNotifier<int> cursor,
    bool reduceMotion,
  ) {
    final next = drag?.marks ?? grip?.marks ?? const <Measure>[];
    if (next.isNotEmpty) guides = List.of(next);
    if (next.isNotEmpty == _showing) return false;
    _showing = next.isNotEmpty;
    final fade = _guideFade ??=
        AnimationController(
          vsync: vsync,
          duration: const Duration(milliseconds: 90),
        )..addListener(() {
          if (!_showing && opacity == 0) guides = const [];
          cursor.value++;
        });
    if (reduceMotion) {
      fade.value = _showing ? 1 : 0;
    } else if (_showing) {
      fade.forward(from: .4);
    } else {
      fade.reverse();
    }
    return _showing;
  }

  void clearGuides() {
    _guideFade?.stop();
    guides = const [];
    grip = null;
    _showing = false;
  }

  int? transformPointer, transformCorner;
  Offset transformStart = Offset.zero, transformVector = Offset.zero;
  double rotationRaw = 0, rotationBase = 0;
  String? rotationLabel;
  StudyAngleSnap angleSnap = StudyAngleSnap();
  StudySelectionHandle? selectionHandle;
  Rect? selectionResizeStart;
  List<Offset> selectionResizePolygon = [];
  void clearResize() {
    selectionHandle = null;
    selectionResizeStart = null;
    selectionResizePolygon = [];
  }
}
