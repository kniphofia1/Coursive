import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_viewport.dart';
import 'canvas_camera_motion.dart';
import 'canvas_dynamics.dart' show centeredCardView;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_card.dart';
import 'study_document.dart';
import 'study_viewport_culling.dart';

class ViewportController extends ViewportBase with StudyViewport {
  ViewportController(super.canvasScope);
  @override
  late final motion = CameraController(canvasScope.mount, _publishCamera);
  @override
  Size get size => motion.viewport;
  @override
  ValueNotifier<int> get cameraRevision => motion.revision;
  @override
  AnimationController get fly => motion.fly;
  @override
  final visibility = StudyViewportCulling();
  @override
  Timer? viewportTimer;
  @override
  void releaseOverviewReaders() {
    if (canvasScope.input.pdfPinching) return;
    visibility.endPinch();
    if (visibility.overview &&
        canvasScope.reader.pdfBodies.values.any((key) => key.currentState != null)) {
      visibility.revision.value++;
    }
  }

  @override
  ViewportTransform get transform => ViewportTransform.of(document!);
  @override
  Offset toWorld(Offset p) => transform.world(p);
  @override
  Offset toScreen(Offset p) => transform.screen(p);
  @override
  StudyTool get brushTool =>
      canvasScope.tools.brush.family == 'highlighter' ? StudyTool.highlighter : StudyTool.pen;
  @override
  bool get inking =>
      canvasScope.tools.activeTool == StudyTool.pen || canvasScope.tools.activeTool == StudyTool.highlighter;
  @override
  bool get writing =>
      inking ||
      canvasScope.tools.activeTool == StudyTool.eraser ||
      canvasScope.tools.activeTool == StudyTool.region;
  @override
  void cameraChanged() {
    motion.interrupt();
    motion.queueFrame();
  }

  void _publishCamera() {
    final d = document;
    if (!mounted || d == null) return;
    motion.syncZoom(d);
    cameraRevision.value++;
    scheduleViewportSave();
    visibility.cameraMoved(visibleWorld, d.zoom, pinching: canvasScope.input.pdfPinching);
  }

  @override
  void flyTo(Offset camera, double zoom) {
    final d = document!;
    motion.flyTo(
      d,
      camera,
      zoom,
      reduceMotion: MediaQuery.disableAnimationsOf(context),
      isCurrent: () => identical(document, d),
    );
  }

  @override
  void scroll(PointerSignalEvent e) {
    if (e is! PointerScrollEvent ||
        canvasScope.edits.links.press != null ||
        canvasScope.input.contacts.active ||
        canvasScope.input.overControls(
          e.position,
          includePdf: canvasScope.tools.activeTool != StudyTool.pan,
        ) ||
        (canvasScope.tools.activeTool == StudyTool.select &&
            canvasScope.input.overReader(e.localPosition) &&
            !HardwareKeyboard.instance.isMetaPressed &&
            !HardwareKeyboard.instance.isControlPressed)) {
      return;
    }
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final d = document!;
      motion.wheel(d, e.localPosition, e.scrollDelta,
        windows: defaultTargetPlatform == TargetPlatform.windows && e.kind == PointerDeviceKind.mouse,
        zooming: HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed,
        reduceMotion: MediaQuery.disableAnimationsOf(context),
        isCurrent: () => identical(d, document),
      );
    });
  }

  @override
  void zoomBy(double factor) {
    final area = canvasScope.evidence.openArea(mayDismiss: false);
    motion.zoomBy(document!, area.isEmpty ? size.center(Offset.zero) : area.center, factor);
  }

  @override
  void centerCard(StudyCard card) {
    final target = centeredCardView(card.visualBounds, canvasScope.evidence.openArea());
    if (target != null) flyTo(target.$1, target.$2);
  }

  @override
  void fit({bool animate = true}) {
    final d = document!;
    Rect? extent;
    void include(Rect r) {
      if (r.isFinite) extent = extent?.expandToInclude(r) ?? r;
    }
    for (final c in d.cards) {
      if (c.onCanvas && d.visible(c.layer)) include(c.visualBounds);
    }
    for (final s in d.strokes) {
      if (d.strokeVisible(s)) include(s.bounds);
    }
    for (final item in d.pluginObjects) {
      include(item.rect);
    }
    fitBounds(extent ?? const Rect.fromLTWH(0, 0, 880, 550), animate: animate);
  }

  @override
  void fitBounds(Rect r, {bool animate = true}) {
    final d = document!;
    final available = canvasScope.evidence.openArea(mayDismiss: false);
    if (!r.isFinite || available.isEmpty) return;
    final area = available.shortestSide > 80 ? available.deflate(24) : available;
    final zoom = math.min(area.width / math.max(1, r.width), area.height / math.max(1, r.height))
        .clamp(.05, 1.5).toDouble();
    final camera = area.center - r.center * zoom;
    if (animate) {
      flyTo(camera, zoom);
    } else {
      d.camera = camera;
      d.zoom = zoom;
      cameraChanged();
    }
  }

  @override
  Rect get visibleWorld => transform.visible(size);
}
