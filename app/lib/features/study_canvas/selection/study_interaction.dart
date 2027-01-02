import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/l10n.dart';
import '../../../widgets/states.dart';
import '../ink/canvas_ink_gesture.dart';
import '../model/study_document.dart';
import '../model/study_shape.dart';
import '../model/study_transform.dart';
import '../scope/canvas_config.dart';
import '../scope/canvas_ports.dart';

mixin StudyInteraction on EditingBase {
  @override
  void updateEraserCursor(Offset local) {
    canvasScope.input.eraserCursor = local;
    canvasScope.input.cursorRadius = canvasScope.tools.eraserSize;
    canvasScope.input.cursor.value++;
  }

  @override
  void eraseAt(Offset a, Offset b) {
    final d = document!;
    final warned = d.cutLimited;
    final hit = canvasScope.tools.eraserMode == 'stroke'
        ? d.eraseWhole(a, b, canvasScope.tools.eraserSize / d.zoom)
        : d.erase(a, b, canvasScope.tools.eraserSize / d.zoom);
    if (!warned && d.cutLimited) toast(l10n.studyCanvasEraseLimit, kind: ToastKind.warning);
    if (hit) canvasScope.viewport.visibility.pictures.scheduleErase(d.inkChanges.flushErase);
  }

  @override
  void startErase(Offset local, Offset p, {StudyStroke? prefix}) {
    final d = document!..beginErase(prefix: prefix);
    if (prefix != null) canvasScope.viewport.visibility.pictures.scheduleErase(d.inkChanges.flushErase);
    if (selectionReady || selection.isNotEmpty || detail.objectId != null) clearSelection();
    regionSelection = null;
    detail.clear();
    canvasScope.input.contacts.last = p;
    canvasScope.input.eraserLasso.clear();
    if (canvasScope.tools.eraserMode == 'lasso') {
      canvasScope.input.eraserLasso.add(p);
    } else {
      eraseAt(p, p);
    }
    updateEraserCursor(local);
  }

  @override
  void finishSelection(Offset end) {
    final d = document!, rectangle = Rect.fromPoints(canvasScope.input.lasso.first, end);
    final polygon = lassoRectangle
        ? rectCorners(rectangle)
        : [...canvasScope.input.lasso, if (canvasScope.input.lasso.last != end) end];
    if (polygon.length < 3) return;
    final r = pointsBounds(polygon);
    if (r.width * d.zoom < 5 || r.height * d.zoom < 5) return;
    groupTransform = false;
    setRegionSelection(r, polygon);
    if (captureLasso) unawaited(captureRegionCard());
  }

  @override
  void setRegionSelection(Rect r, List<Offset> polygon, {bool keepCrop = false}) {
    final d = document!;
    detail.clear();
    if (selectionKinds.contains(StudySelectionKind.ink)) {
      detail.strokeIds.addAll(d.strokesInPolygon(polygon));
    }
    selection.clear();
    for (final card in d.cardsInLasso(polygon, r)) {
      if (selectionKinds.contains(studyCardSelectionKind(card))) {
        selection.add(card.id);
      }
    }
    setSelectionCrop(r, polygon);
    // A frame inside one PDF asks about that passage. Around or across its
    // edge, it still picks the card.
    final sheet = selection.length == 1 && detail.strokeIds.isEmpty ? d.cardById(selection.single) : null;
    final inPage = sheet != null && sheet.pdfSheet && polygon.every(sheet.containsWorld);
    if (keepCrop || captureLasso || inPage) {
      cropOnly = true;
      return;
    }
    if (selection.length == 1 && detail.strokeIds.isEmpty) {
      detail.clear();
      final card = d.cardById(selection.single)!;
      selectionPolygon = card.corners;
      selectionBounds = regionSelection = card.visualBounds;
      detail.region = regionSelection;
      cropOnly = false;
      return;
    }
    cropOnly = selection.isEmpty && detail.strokeIds.isEmpty;
    if (cropOnly) clearSelection();
  }

  // Keep the attachment and its handles on the same area, even if the lasso
  // intersects only part of a stroke or document.
  @override
  void setSelectionCrop(Rect region, List<Offset> polygon) {
    selectionPolygon = List<Offset>.of(polygon);
    regionSelection = region;
    selectionBounds = region;
    detail.region = region;
    // A resized region is a different picture.
    selectionReady = true;
    canvasScope.input.cursor.value++;
  }

  @override
  Rect? boundsOfSelection() {
    final d = document!;
    final bounds = [
      for (final id in detail.strokeIds)
        if (d.strokeById(id) case final s?) d.worldStroke(s).bounds,
      for (final id in selection) ?d.cardById(id)?.visualBounds,
    ];
    return bounds.isEmpty ? null : bounds.reduce((a, b) => a.expandToInclude(b));
  }

  @override
  void styleInk(Rect bounds, {int? color, double? width}) {
    final d = document!;
    final ink = d.selectedInk(const {}, detail.strokeIds).where((s) => d.editable(s.layer)).toList();
    if (ink.isEmpty) return;
    d.checkpointTransform(const [], ink);
    d.transformInk(detail.strokeIds, bounds, bounds, color: color, width: width);
    canvasScope.input.cursor.value++;
    update(() {});
  }

  @override
  void duplicateSelection({Offset? offset}) {
    final d = document!;
    final bounds = selectionBounds ?? boundsOfSelection();
    if (bounds == null) return;
    final cards = d.cardsById(sectionGraph(d, selection)).where((c) => c.duplicable).toList();
    final cardIds = {for (final c in cards) c.id: studyId()};
    final ink = d.selectedInk(cardIds.keys.toSet(), detail.strokeIds);
    if (cards.isEmpty && ink.isEmpty) return;
    if (!d.canAddObjects(cards.length) ||
        d.strokes.length + ink.length > 29000 ||
        d.inkPointCount + ink.fold<int>(0, (n, s) => n + s.points.length) > 490000) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    if (d.strokes.length + ink.length > 29000 ||
        d.inkPointCount + ink.fold<int>(0, (n, s) => n + s.points.length) > 490000) {
      toast(l10n.studyInkLimit, kind: ToastKind.warning);
      return;
    }
    if (!d.editable(d.activeLayer)) {
      toast(l10n.studyLayerUnavailable, kind: ToastKind.warning);
      return;
    }
    d.checkpoint();
    final direct = canvasScope.tools.activeTool != StudyTool.region;
    final delta =
        offset ??
        (canvasScope.viewport.visibleWorld.contains(bounds.center)
            ? Offset(28 / d.zoom, 28 / d.zoom)
            : canvasScope.viewport.visibleWorld.center - bounds.center);
    final gestureIds = {for (final s in ink) s.gesture: studyId()};
    final edges = [
      for (final edge in d.connectionsFor(cardIds.keys))
        if (cardIds.containsKey(edge.from) && cardIds.containsKey(edge.to))
          StudyConnection.fromJson({
            ...edge.json(),
            'id': studyId(),
            'from': cardIds[edge.from],
            'to': cardIds[edge.to],
          }),
    ];
    detail.clear();
    selection.clear();
    for (final card in cards) {
      final copy = card.copy(id: cardIds[card.id])
        ..sectionId = cardIds[card.sectionId] ?? ''
        ..pdfColumn = cardIds[card.pdfColumn] ?? ''
        ..layer = d.activeLayer
        ..positionLocked = false
        ..rect = card.rect.shift(delta);
      d.cards.add(copy);
      selection.add(copy.id);
    }
    for (final s in ink) {
      final copy = s.withPoints(
        s.space == InkSpace.world ? s.mappedPoints((p) => p + delta) : s.points,
        id: studyId(),
        layer: d.activeLayer,
        gesture: gestureIds[s.gesture],
        anchor: cardIds[s.anchor],
      );
      d.strokes.add(copy);
      if (!direct || !selection.contains(copy.anchor)) {
        detail.strokeIds.add(copy.id);
      }
    }
    d.connections.addAll(edges);
    canvasScope.tools.activeTool = direct ? StudyTool.select : StudyTool.region;
    selectionBounds = boundsOfSelection();
    selectionPolygon = [];
    regionSelection = direct ? null : selectionBounds;
    detail.region = regionSelection;
    selectionReady = !direct && (selection.length != 1 || detail.strokeIds.isNotEmpty);
    cropOnly = false;
    groupTransform = false;
    d.changed();
  }

  @override
  void deleteSelection() => removeCards(selection, includeSelectedInk: true);

  @override
  void removeCards(Set<String> ids, {bool includeSelectedInk = false}) {
    if (ids.contains(canvasScope.media.recordingCard)) unawaited(canvasScope.media.finishRecording());
    final d = document!;
    final cards = d.cards.where((c) => ids.contains(c.id) && d.canRemoveCard(c)).map((c) => c.id).toSet();
    final selected = Set<String>.of(cards);
    cards.addAll(d.cards.where((c) => selected.contains(c.pdfColumn)).map((c) => c.id));
    final ink = d.strokes
        .where(
          (s) =>
              d.editable(s.layer) &&
              ((includeSelectedInk && detail.strokeIds.contains(s.id)) || cards.contains(s.anchor)),
        )
        .map((s) => s.id)
        .toSet();
    if (cards.isEmpty && ink.isEmpty) return;
    d.checkpoint();
    if (cards.contains('lecture')) unawaited(widget.ctl.pause());
    for (final c in d.cards) {
      if (cards.contains(c.sectionId)) c.sectionId = '';
    }
    d.cards.removeWhere((c) => cards.contains(c.id));
    d.strokes.removeWhere((s) => ink.contains(s.id));
    d.connections.removeWhere((c) => cards.contains(c.from) || cards.contains(c.to));
    selection.clear();
    detail.clear();
    selectionReady = false;
    selectionBounds = null;
    regionSelection = null;
    d.changed();
  }

  @override
  void clearSelection() {
    resetSelection();
    refreshSelection();
  }

  @override
  void resetSelection() {
    selectionReady = false;
    selectionBounds = null;
    regionSelection = null;
    selectionPolygon = [];
    selection.clear();
    detail.clear();
    canvasScope.input.cursor.value++;
  }

  @override
  bool get hasSelectedImage => document!.cards.any(
    (card) =>
        selection.contains(card.id) &&
        // A frame can cover a figure even when another part of the slide has text.
        (card.type == 'image' || (cropOnly && card.officeSource) || (card.pdfSheet && card.text.trim().isEmpty)),
  );

  /// What the selection binds, one entry per source, as the composer names it.
}

mixin StudyStylus on InkInputBase {
  @override
  Future<void> startStylus() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    // Probe first: EventChannel reports a missing native plugin globally.
    try {
      await const MethodChannel('coursive/stylus').invokeMethod('status');
    } on MissingPluginException catch (_) {
      return;
    } on PlatformException catch (_) {
      return;
    }
    if (!mounted) return;
    stylusEvents = const EventChannel('coursive/stylus/events')
        .receiveBroadcastStream()
        .listen(_stylusEvent, onError: (_) {});
    unawaited(configureStylus());
  }

  @override
  Future<void> configureStylus() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await const MethodChannel('coursive/stylus')
          .invokeMethod('configure', {'prediction': predictionEnabled, 'buttons': penButtons});
    } on MissingPluginException catch (_) {
      // Older desktop/test shells still support ordinary pressure input.
    } on PlatformException catch (_) {
      // Pressure events still work without optional prediction and button support.
    }
  }

  @override
  void clearPrediction() {
    predictionExpiry?.cancel();
    predictionExpiry = null;
    if (predicted.isEmpty) return;
    predicted = [];
    canvasScope.scene.repaintInk();
  }

  void _stylusEvent(dynamic value) {
    if (!mounted || value is! Map) return;
    if (value['type'] == 'clear') {
      clearPrediction();
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == false ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    if (value['type'] == 'toggleEraser') {
      // A button pressed while drawing must not change a stroke's tool halfway.
      if (!penButtons || contacts.pointerIds.isNotEmpty || document == null) return;
      if (canvasScope.tools.activeTool == StudyTool.eraser) {
        canvasScope.tools.pickPen(canvasScope.tools.presetIndex);
      } else {
        canvasScope.tools.chooseTool(StudyTool.eraser);
      }
      if (!MediaQuery.disableAnimationsOf(context)) unawaited(HapticFeedback.selectionClick());
      return;
    }
    if (value['type'] != 'prediction' ||
        !predictionEnabled ||
        drawingPointer == null ||
        pendingShape != null ||
        inkGesture.hold.frozen ||
        inkGesture.points.isEmpty ||
        lastRealStylusTime != value['time'] ||
        !canvasScope.viewport.inking) {
      return;
    }
    final box = inputSurface.currentContext?.findRenderObject() as RenderBox?;
    final x = value['x'], y = value['y'], samples = value['points'];
    if (box == null || x is! num || y is! num || samples is! List) return;
    final actual = Offset(x.toDouble(), y.toDouble());
    if (!actual.isFinite || (actual - lastRealStylusPosition).distance > 3) return;
    var previous = Offset.zero;
    final preview = <InkPoint>[];
    for (final sample in samples.take(8)) {
      if (sample is! List || sample.length != 3 || sample.any((v) => v is! num || !v.isFinite)) {
        continue;
      }
      final p = Offset((sample[0] as num).toDouble(), (sample[1] as num).toDouble());
      if (!inkGesture.motion.accepts(p - actual, previous)) break;
      previous = p - actual;
      preview.add(
        InkPoint(canvasScope.viewport.toWorld(box.globalToLocal(p)), (sample[2] as num).toDouble().clamp(.05, 1)),
      );
    }
    clearPrediction();
    if (preview.isEmpty) return;
    predicted = preview;
    acceptedPredictions++;
    canvasScope.scene.repaintInk();
    // A stopped pen cannot leave a predicted hook on screen indefinitely.
    predictionExpiry = Timer(const Duration(milliseconds: 24), () {
      lastRealStylusTime = null;
      if (mounted) clearPrediction();
    });
  }

  @override
  void realStylus(PointerEvent e) {
    clearPrediction();
    lastRealStylusTime = e.kind == PointerDeviceKind.stylus ? e.timeStamp.inMilliseconds : null;
    lastRealStylusPosition = e.position;
  }

  @override
  Future<void> stylusSettings() async {
    Map status = {};
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        status = await const MethodChannel('coursive/stylus').invokeMapMethod('status') ?? {};
      } on MissingPluginException catch (_) {
        // The settings panel supports older shells without a status channel.
      } on PlatformException catch (_) {
        // The panel uses local settings when hardware status is unavailable.
      }
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
          title: const Text('手写笔'),
          content: SizedBox(
            width: 330,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (defaultTargetPlatform == TargetPlatform.android) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('笔迹预测'),
                    subtitle: const Text('只改善笔尖预览，保存真实笔迹'),
                    value: predictionEnabled,
                    onChanged: (v) {
                      change(() => predictionEnabled = v);
                      clearPrediction();
                      unawaited(configureStylus());
                      unawaited(canvasScope.tools.saveBrushSettings());
                    },
                  ),
                  Text(
                    '预测引擎：${switch (status['backend']) {
                      'huawei' => '华为 Pencil Engine（无结果时回退 AndroidX）',
                      'androidx' => 'AndroidX',
                      _ => '未启用',
                    }}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  Text(
                    '本页接收 $acceptedPredictions 帧；引擎输出 ${status['previewFrames'] ?? 0} 帧（华为 ${status['vendorFrames'] ?? 0} / AndroidX ${status['fallbackFrames'] ?? 0}）；按钮 ${status['buttonEvents'] ?? 0} 次',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('笔按钮切换橡皮'),
                  subtitle: const Text('悬空按键切换；按住侧键落笔临时擦除。需要设备上报标准笔按钮事件。'),
                  value: penButtons,
                  onChanged: (v) {
                    change(() => penButtons = v);
                    unawaited(configureStylus());
                    unawaited(canvasScope.tools.saveBrushSettings());
                  },
                ),
                const Text('M-Pencil 双击和轻捏尚未验证；本设置不代表设备支持这些手势。', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('完成'))],
        ),
      ),
    );
  }
}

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
    inkGesture.hold.observe(event.localPosition, event.timeStamp, inkGesture.points.length, () => _fit(pointer));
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
    final tip = inkGesture.hold.settledTip;
    if (tip != null) raw.last = canvasScope.viewport.toWorld(tip);
    final shape = recognizeStudyShape(raw, zoom: document!.zoom);
    final local = tip ?? contacts.positionOf(pointer);
    if (shape == null || local == null) return false;
    clearPrediction();
    pendingShape = _adjusted = shape;
    _tip = canvasScope.viewport.toWorld(local);
    _wiggle.reset(local);
    _pressure = inkGesture.points.take(count).fold<double>(0, (a, b) => a + b.pressure) / count;
    inkGesture.clearPrefix();
    unawaited(HapticFeedback.selectionClick());
    if (MediaQuery.disableAnimationsOf(context)) {
      _show(shape.points);
    } else {
      _snap.start(shape, raw, _show);
    }
    return true;
  }

  List<InkPoint> _ink(List<Offset> points) => [for (final p in points) InkPoint(p, _pressure)];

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
    if (edit == null || edit.tail.document != document || !edit.tail.valid || !canvasScope.viewport.inking) {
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
    final stroke = inkGesture.stroke(d), shape = _adjusted, index = d.strokes.length;
    final fitted = shape == null ? null : _ink(shape.points);
    canvasScope.edits.commitStroke(stroke, fitted);
    if (shape != null && fitted != null) {
      _edit = (tail: ShapeTail(d.strokes, index, d), stroke: stroke.withPoints(fitted), shape: shape);
    }
  }

  void _finishHandle(StudyDocument d) {
    final edit = _edit, shape = _drag;
    if (edit == null || !edit.tail.valid || edit.tail.document != d || shape == null) {
      return;
    }
    final updated = edit.stroke.withPoints([
      for (final p in shape.points) InkPoint(p, edit.stroke.points.first.pressure),
    ]);
    final pieces = StudyDocument.chunks(d.storeStroke(updated));
    if (edit.tail.replace(pieces)) {
      _edit = (tail: edit.tail, stroke: updated, shape: shape);
    }
  }
}
