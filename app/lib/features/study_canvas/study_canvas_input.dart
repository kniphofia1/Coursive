import 'canvas_ports.dart';
import 'canvas_action_menu.dart';
import 'study_stylus.dart';
import 'study_shape_interaction.dart';
import '../../core/stylus_contact.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import '../player/video_card_hold.dart';
import 'canvas_ink_gesture.dart';
import 'canvas_pointer_contacts.dart';
import 'canvas_snap.dart';

import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_document.dart';
import 'study_geometry.dart' show distanceToInkSegment;
import 'canvas_pointer_policy.dart';
import 'study_selection_geometry.dart';
import 'study_shape.dart';
import 'study_transform.dart';

class InkInputController extends InkInputBase with StudyStylus, StudyShapeInteraction {
  InkInputController(super.canvasScope);
  @override
  late final contacts = CanvasGestureArbiter(
    editing: () => canvasScope.edits.textCard != null,
    onCommitView: (origin) {
      final d = document;
      if (mounted && d != null) canvasScope.viewport.motion.finishGesture(d, origin);
    },
  );
  @override
  final inkGesture = CanvasInkGesture();
  @override
  final eraserLasso = <Offset>[], lasso = <Offset>[];
  @override
  final cursor = ValueNotifier(0);
  @override
  Offset? eraserCursor;
  @override
  double cursorRadius = 18, pressureThreshold = .8;
  @override
  bool pressureEraser = true;
  @override
  bool get usingTemporaryEraser => erasing && canvasScope.tools.activeTool != StudyTool.eraser;
  @override
  Timer? shapeTimer;
  @override
  final inputSurface = GlobalKey();
  @override
  StreamSubscription? stylusEvents;
  @override
  Timer? predictionExpiry;
  @override
  bool predictionEnabled = true, penButtons = true;
  @override
  List<InkPoint> predicted = [];
  @override
  int acceptedPredictions = 0;
  @override
  int? lastRealStylusTime;
  @override
  Offset lastRealStylusPosition = Offset.zero;
  @override
  Offset? shapeHoldOrigin, shapeHandle;
  @override
  StudyShape? pendingShape;
  @override
  List<InkPoint>? shapePreview;
  @override
  ValueNotifier<bool> get pinching => contacts.pinching;
  @override
  bool get pdfPinching => pinching.value;
  @override
  Rect? marquee;
  @override
  bool get erasing => contacts.role == CanvasGesture.inkErasing;
  @override
  int? get drawingPointer => contacts.drawingPointer;

  @override
  bool overReader(Offset local) {
    final point = canvasScope.viewport.toWorld(local);
    final card = canvasScope.viewport.visibility.cardAt(document!, point);
    return card != null && !card.collapsed && card.readingSurface && !_inHeader(card, point);
  }

  bool _inHeader(StudyCard card, Offset world) {
    final transform = StudyCardTransform(card);
    return studyHeaderHit(
      transform.toLocal(world).dy,
      transform.layoutSize.height,
      card.contentScale * document!.zoom,
    );
  }

  Iterable<GlobalKey<CanvasPdfBase>> get _visiblePdfs => canvasScope.reader.pdfBodies.values.where((key) {
    final card = key.currentState?.card;
    return card != null && canvasScope.viewport.visibility.showsDetail(card);
  });

  bool _hit(GlobalKey key, Offset global) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    return box != null && box.hasSize && box.size.contains(box.globalToLocal(global));
  }

  @override
  bool onPdf(Offset global) => _visiblePdfs.any((key) => _hit(key, global));

  @override
  void clearPaperCursor() {
    if (eraserCursor != null) {
      eraserCursor = null;
      cursor.value++;
    }
  }

  bool _selectsPdf(String id) =>
      canvasScope.tools.activeTool == StudyTool.region ||
      (canvasScope.tools.activeTool == StudyTool.select &&
          canvasScope.edits.selection.contains(id) &&
          canvasScope.edits.detail.objectId == null);

  @override
  bool overControls(Offset global, {bool expandedInk = false, bool includePdf = true}) {
    for (final key in [
      canvasScope.bars.dockKey,
      canvasScope.bars.zoomKey,
      canvasScope.bars.draftBarKey,
      canvasScope.edits.selectionMenuKey,
      if (canvasScope.edits.transformSession == null) canvasScope.edits.cardActionsKey,
      canvasScope.edits.overviewActionsKey,
      canvasScope.bars.moduleKey,
      canvasScope.bars.toolbarKey,
      canvasScope.bars.topBarKey,
      canvasScope.bars.shelfKey,
      if (includePdf)
        for (final key in _visiblePdfs)
          if (!_selectsPdf(key.currentState!.card.id) &&
              (key.currentState!.root == null || expandedInk))
            key,
    ]) {
      if (_hit(key, global)) return true;
    }
    return false;
  }

  @override
  bool routeContact(PointerDownEvent e) {
    final d = document!;
    d.endNudge();
    final decision = contacts.begin(e, d.camera, d.zoom);
    if (decision == ContactDecision.blocked) return false;
    canvasScope.viewport.motion.interrupt();
    if (decision == ContactDecision.pinch) {
      _discardPreview();
      contacts.restoreSelection?.call();
      contacts.restoreSelection = null;
      return false;
    }
    _rememberSelection();
    return true;
  }

  void _rememberSelection() {
    final cards = Set.of(canvasScope.edits.selection), ink = Set.of(canvasScope.edits.detail.strokeIds);
    final (id, start, end, region) = (
      canvasScope.edits.detail.objectId,
      canvasScope.edits.detail.start,
      canvasScope.edits.detail.end,
      canvasScope.edits.detail.region,
    );
    final (bounds, crop, polygon, ready) = (
      canvasScope.edits.selectionBounds,
      canvasScope.edits.regionSelection,
      canvasScope.edits.selectionPolygon,
      canvasScope.edits.selectionReady,
    );
    contacts.restoreSelection = () {
      // A frame may have published the first finger's deselection before
      // another finger promotes it to a pinch.
      final changed =
          canvasScope.edits.selectionReady != ready ||
          canvasScope.edits.selectionBounds != bounds ||
          canvasScope.edits.regionSelection != crop ||
          canvasScope.edits.detail.objectId != id ||
          !setEquals(canvasScope.edits.selection, cards) ||
          !setEquals(canvasScope.edits.detail.strokeIds, ink);
      canvasScope.edits.selection
        ..clear()
        ..addAll(cards);
      canvasScope.edits.detail
        ..objectId = id
        ..start = start
        ..end = end
        ..region = region;
      canvasScope.edits.detail.strokeIds
        ..clear()
        ..addAll(ink);
      canvasScope.edits.selectionBounds = bounds;
      canvasScope.edits.regionSelection = crop;
      canvasScope.edits.selectionPolygon = polygon;
      canvasScope.edits.selectionReady = ready;
      if (changed) canvasScope.edits.refreshSelection();
    };
  }

  (InkBeautifyGroup,Offset)? _reviewTap;
  String? _toggleCard;
  Offset? _mousePress;
  ({Set<String> cards, Set<String> ink})? _boxBase;

  void _beginCardDrag(StudyCard card, Offset point) {
    final d = document!;
    final extend = HardwareKeyboard.instance.isShiftPressed;
    final selected =
        canvasScope.edits.selection.contains(card.id) && canvasScope.edits.detail.objectId == null;
    _toggleCard = selected && extend ? card.id : null;
    if (!selected) {
      if (!extend) canvasScope.edits.selection.clear();
      canvasScope.edits.selection.add(card.id);
    }
    final detail = canvasScope.edits.detail;
    if ((!selected && !extend) || detail.objectId != null || detail.region != null) {
      detail.clear();
    }
    canvasScope.edits.selectionReady = false;
    canvasScope.edits.regionSelection = null;
    canvasScope.edits.selectionPolygon = [];
    canvasScope.edits.selectionBounds = null;
    if (d.canTransformCard(card)) {
      _beginTranslation(point, canvasScope.edits.boundsOfSelection()!);
    }
    canvasScope.edits.refreshSelection();
  }

  void _beginTranslation(Offset point, Rect bounds) {
    final d = document!;
    final cards = Set.of(canvasScope.edits.selection);
    final duplicate = HardwareKeyboard.instance.isAltPressed;
    if (duplicate && d.cardsById(cards).any((c) => !c.duplicable)) return;
    contacts.claim(CanvasGesture.objectDragging);
    canvasScope.edits.selectionTransform.drag = CanvasSnap(
      bounds,
      operation: duplicate ? DragOperation.copy : DragOperation.move,
    );
    canvasScope.edits.selectionTransform.transformSession = StudyTransformSession(
      d,
      cards,
      Set.of(canvasScope.edits.detail.strokeIds),
      pivot: bounds.center,
    );
    canvasScope.edits.selectionTransform.transformStart = point;
    canvasScope.repository.persistence.cancelSave();
  }

  @override
  void preemptTouch() {
    if (contacts.touching) cancelInteraction();
  }

  @override
  void down(PointerDownEvent e) {
    final d = document!;
    if (canvasScope.edits.editingConnectionId != null) canvasScope.edits.dismissConnection();
    // Controls remain usable by the other hand during pen contact.
    if (overControls(e.position, includePdf: false) || contacts.controlPointers.contains(e.pointer)) {
      return;
    }
    final policy = CanvasPointerPolicy(canvasScope.tools.activeTool);
    if (policy.preempts(e)) preemptTouch();
    final point = canvasScope.viewport.toWorld(e.localPosition);
    final card = canvasScope.viewport.visibility.cardAt(d, point);
    if (canvasScope.edits.textCard?.containsWorld(point) == true) return;
    if (e.kind == PointerDeviceKind.mouse && e.buttons == kSecondaryMouseButton && !contacts.active) {
      unawaited(openCanvasMenu(canvasScope,at:e.position,card:card));
      return;
    }
    final actions = card == null
        ? null
        : canvasScope.scene.cardHeaderActions[card.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (actions != null && actions.hasSize && actions.size.contains(actions.globalToLocal(e.position))) {
      return;
    }
    if (!routeContact(e)) return;
    canvasScope.viewport.visibility.clearSearchHit(except: card?.id);
    if (policy.selects(e.kind) &&
        e.buttons == kPrimaryButton &&
        d
            .pluginsIn(Rect.fromCircle(center: point, radius: .01))
            .any((o) => o.mode != 'fixed' && o.rect.contains(point))) {
      return;
    }
    if (card == null &&
        !policy.preempts(e) &&
        canvasScope.drawer.panelKey.currentState?.dismissible == true &&
        !d
            .inkIn(Rect.fromCircle(center: point, radius: 3 / d.zoom))
            .any((stroke) => stroke.bounds.inflate(3 / d.zoom).contains(point))) {
      contacts.blankTapStart = e.position;
    }
    realStylus(e);
    final focus = FocusManager.instance.primaryFocus?.context;
    final editing = focus?.widget is EditableText ||
        focus?.findAncestorWidgetOfExactType<EditableText>() != null;
    final hand = e.kind == PointerDeviceKind.mouse &&
        !editing &&
        e.buttons == kPrimaryButton &&
        canvasScope.tools.activeTool != StudyTool.pan &&
        HardwareKeyboard.instance.logicalKeysPressed.contains(LogicalKeyboardKey.space);
    final pan = e.buttons == kMiddleMouseButton || hand;
    if (canvasScope.tools.activeTool == StudyTool.select &&
        !pan &&
        card == null &&
        canvasScope.edits.beginConnectionPress(e, d, point)) {
      contacts.claim(CanvasGesture.connectionDragging);
      canvasScope.edits.clearSelection();
      return;
    }
    _reviewTap = null;
    if (!pan && canvasScope.tools.activeTool == StudyTool.select && d.review.preview == null && !d.review.busy) {
      for (final g in d.review.visible) {
        final s = d.strokeById(g.sourceStrokeIds.first);
        if (s == null || !d.strokeVisible(s) || !d.editable(g.layerId)) continue;
        final bounds = d.linkedInkBounds(g.sourceStrokeIds);
        if (bounds == null || !bounds.contains(point)) continue;
        final edits = canvasScope.edits;
        edits.clearSelection();
        edits.detail.strokeIds.addAll(g.sourceStrokeIds);
        edits.selectionBounds = bounds;
        edits.selectionReady = true;
        edits.refreshSelection();
        _reviewTap = (g, e.position);
        _beginTranslation(point, bounds);
        return;
      }
    }
    _dispatchContact(e, point, card, pan);
    if (contacts.role == CanvasGesture.objectDragging) {
      if (policy.selects(e.kind)) _mousePress = e.localPosition;
      canvasScope.edits.selectionTransform.drag?.speed.sample(e.localPosition, e.timeStamp);
    }
    if (hand) contacts.holdHand();
  }

  void _dispatchContact(PointerDownEvent e, Offset point, StudyCard? card, bool pan) {
    final d = document!;
    final header = card != null && _inHeader(card, point);
    final paper =
        card != null &&
        canvasScope.reader.inlinePDF &&
        (card.type == 'pdfdoc' || canvasScope.scene.pdfPageCard(card)) &&
        !header;
    final policy = CanvasPointerPolicy(canvasScope.tools.activeTool);
    final reading = card != null && !header && card.readingSurface;
    final owner = policy.resolve(
      kind: e.kind,
      header: header,
      paper: paper,
      reading: reading,
      selected: card != null && canvasScope.edits.selection.contains(card.id),
      panOverride: pan,
    );
    contacts.worldStart = contacts.last = point;
    switch (owner) {
      case StudyContactOwner.card:
      case StudyContactOwner.selection when card != null && card == canvasScope.edits.singleFrameCard:
        if (card != null && d.editable(card.layer)) _beginCardDrag(card, point);
      case StudyContactOwner.paper:
      case StudyContactOwner.reading:
        contacts.beginReading(e, allowPan: owner == StudyContactOwner.reading && policy.readsWithDrag(e.kind));
        if (contacts.canPanReader) canvasScope.viewport.motion.beginPan(e, defaultTargetPlatform);
        contacts.worldStart = contacts.last = null;
      case StudyContactOwner.selection:
        _beginRegion(point);
      case StudyContactOwner.ink:
        _beginInk(e, point, card);
      case StudyContactOwner.camera:
        _beginNavigation(e, point, card, pan || policy.tool == StudyTool.pan);
    }
  }

  void _beginRegion(Offset point) {
    final d = document!;
    final selected = canvasScope.edits.selectionReady && canvasScope.edits.selectionBounds != null;
    final handle = selected && canvasScope.edits.cropOnly
        ? studySelectionHandleAt(canvasScope.edits.selectionBounds!, point, 16 / d.zoom)
        : null;
    if (handle != null) {
      canvasScope.edits.selectionTransform.selectionHandle = handle;
      canvasScope.edits.selectionTransform.selectionResizeStart = canvasScope.edits.selectionBounds;
      canvasScope.edits.selectionTransform.selectionResizePolygon = List.of(
        canvasScope.edits.selectionPolygon,
      );
      contacts.claim(CanvasGesture.objectTransform);
    } else if (canvasScope.edits.insideGroup(point)) {
      _beginTranslation(point, canvasScope.edits.selectionBounds!);
    } else {
      canvasScope.edits.selectionReady = false;
      canvasScope.edits.selectionBounds = null;
      canvasScope.edits.detail.clear();
      canvasScope.edits.selection.clear();
      canvasScope.edits.regionSelection = null;
      contacts.claim(CanvasGesture.marqueeSelecting);
      lasso
        ..clear()
        ..add(point);
      marquee = Rect.fromPoints(point, point);
    }
    canvasScope.scene.invalidateScene();
    update(() {});
  }

  void _beginInk(PointerDownEvent e, Offset point, StudyCard? card) {
    final d = document!;
    if (canvasScope.tools.activeTool == StudyTool.eraser || temporaryEraser(e, buttons: penButtons)) {
      contacts.claimInk(e, CanvasGesture.inkErasing);
      canvasScope.edits.startErase(e.localPosition, point);
      return;
    }
    if (!d.editable(d.activeLayer)) {
      toast(l10n.studyLayerUnavailable, kind: ToastKind.warning);
      return;
    }
    final used = d.inkPointCount;
    if (d.strokes.length >= 29000 || used >= 490000) {
      toast(l10n.studyInkLimit, kind: ToastKind.warning);
      return;
    }
    contacts.claimInk(e, CanvasGesture.inkDrawing);
    resetShape();
    inkGesture.begin(
      d,
      InkPoint(point, penPressure(e, pencil: canvasScope.tools.brush.family == 'pencil')),
      time: e.timeStamp,
      surface: card?.id ?? '',
      preset: canvasScope.tools.brush,
      size: canvasScope.tools.penWidth,
      argb: canvasScope.tools.penColor,
      highlighter: canvasScope.tools.activeTool == StudyTool.highlighter,
    );
    watchPressure(e);
    watchShape(e);
    canvasScope.scene.repaintInk();
    if (canvasScope.edits.wholeCardSelected || canvasScope.edits.selectionReady) {
      canvasScope.edits.selectionTransform.controls.value++;
    }
  }

  bool _selectedInkAt(Offset p, StudyDocument d) {
    final radius = 4 / d.zoom;
    for (final s in d.inkIn(Rect.fromCircle(center: p, radius: radius))) {
      if (!canvasScope.edits.detail.strokeIds.contains(s.id) || !d.strokeVisible(s)) continue;
      for (int i = 0; i < s.points.length; i++) {
        final previous = i > 0 ? s.points[i - 1].p : s.points[i].p;
        if (distanceToInkSegment(p, previous, s.points[i].p) <= radius + s.width / 2) return true;
      }
    }
    return false;
  }

  void _beginNavigation(PointerDownEvent e, Offset point, StudyCard? card, bool pan) {
    final d = document!;
    final policy = CanvasPointerPolicy(canvasScope.tools.activeTool);
    if (policy.selects(e.kind) && card != null && !pan) {
      canvasScope.edits.selection
        ..clear()
        ..add(card.id);
      canvasScope.edits.detail.clear();
      canvasScope.edits.regionSelection = null;
      update(() {});
      return;
    }
    final keys = HardwareKeyboard.instance;
    final desktop = const {TargetPlatform.linux, TargetPlatform.macOS, TargetPlatform.windows}
        .contains(defaultTargetPlatform);
    if (card == null && !pan && canvasScope.tools.activeTool == StudyTool.select &&
        policy.selects(e.kind) && e.buttons == kPrimaryButton && !keys.isShiftPressed &&
        canvasScope.edits.detail.strokeIds.isNotEmpty &&
        _selectedInkAt(point, d)) {
      // Undo may have replaced the stroke. The spatial index already tested
      // its current geometry, including the screen-space hit allowance.
      final bounds = canvasScope.edits.boundsOfSelection();
      if (bounds == null) return;
      _beginTranslation(point, bounds);
      canvasScope.edits.refreshSelection();
      return;
    }
    if (card == null && !pan && canvasScope.tools.activeTool == StudyTool.select &&
        e.buttons == kPrimaryButton && policy.marquee(e,
          desktop: desktop && (d.cards.isNotEmpty || d.strokes.isNotEmpty),
          modified: keys.isShiftPressed || keys.isMetaPressed || keys.isControlPressed)) {
      final edits = canvasScope.edits;
      _boxBase = (
        cards: keys.isShiftPressed ? Set.of(edits.selection) : <String>{},
        ink: keys.isShiftPressed ? Set.of(edits.detail.strokeIds) : <String>{},
      );
      contacts.claim(CanvasGesture.marqueeSelecting);
      marquee = Rect.fromPoints(point, point);
      return;
    }
    if (card == null && !pan) {
      final hadSelection =
          canvasScope.edits.selection.isNotEmpty ||
          canvasScope.edits.selectionReady ||
          canvasScope.edits.selectionBounds != null ||
          canvasScope.edits.detail.objectId != null ||
          canvasScope.edits.detail.region != null ||
          canvasScope.edits.detail.strokeIds.isNotEmpty;
      canvasScope.edits.selection.clear();
      canvasScope.edits.detail.clear();
      canvasScope.edits.selectionReady = false;
      canvasScope.edits.selectionBounds = null;
      if (hadSelection) {
        canvasScope.scene.invalidateScene();
        update(() {});
      }
    }
    contacts.beginPan(d.camera);
    canvasScope.viewport.motion.beginPan(e, defaultTargetPlatform);
  }

  void _trackEdge(PointerMoveEvent e) {
    final role = contacts.role;
    if (role != CanvasGesture.objectDragging && role != CanvasGesture.marqueeSelecting &&
        role != CanvasGesture.connectionDragging) {
      return;
    }
    if (role == CanvasGesture.connectionDragging && canvasScope.edits.links.press?.card == null) return;
    final d = document!, local = e.localPosition;
    canvasScope.viewport.motion.trackEdge(d, local,
      active: () => mounted && document == d && contacts.owns(e.pointer) && contacts.role == role,
      reproject: () {
        final p = canvasScope.viewport.toWorld(local);
        if (role == CanvasGesture.objectDragging) {
          _moveHeldCard(p);
        } else if (role == CanvasGesture.marqueeSelecting) {
          _moveMarquee(p);
        } else {
          canvasScope.edits.links.move(local);
        }
      },
    );
  }

  @override
  void move(PointerMoveEvent e) {
    if (!contacts.move(e)) return;
    // Latch once in screen space, before any snapping or edge scrolling.
    // After crossing the threshold a drag can return to a 1 px adjustment.
    if (_mousePress case final press?) {
      if ((e.localPosition - press).distanceSquared <= 9) return;
      _mousePress = null;
      _toggleCard = null;
    }
    _trackEdge(e);
    if (drawingPointer == e.pointer) realStylus(e);
    final d = document!;
    final link = canvasScope.edits.links.press;
    if (link != null && link.pointer == e.pointer) {
      if (canvasScope.edits.links.tip.value != null || (e.position - link.down).distance >= link.slop) {
        canvasScope.edits.links.move(e.localPosition);
      }
      return;
    }
    if (contacts.role == CanvasGesture.cameraPinch) {
      final (world, screen, zoom) = contacts.pinch;
      canvasScope.viewport.motion.anchor(d, world, screen, zoom);
      return;
    }
    if (contacts.role == CanvasGesture.contentReading) return;
    final p = canvasScope.viewport.toWorld(e.localPosition);
    if (contacts.role == CanvasGesture.cameraPan) {
      canvasScope.viewport.motion.sample(e);
      canvasScope.viewport.motion.position(d, contacts.pan);
      return;
    }
    switch (contacts.role) {
      case CanvasGesture.inkDrawing:
        _moveInk(e, p);
      case CanvasGesture.inkErasing:
        _moveEraser(e, p);
      case CanvasGesture.objectDragging:
        canvasScope.edits.selectionTransform.drag?.speed.sample(e.localPosition, e.timeStamp);
        _moveHeldCard(p);
      case CanvasGesture.objectTransform:
        _resizeCrop(p);
      case CanvasGesture.marqueeSelecting:
        _moveMarquee(p);
      default:
        return;
    }
  }

  void _moveInk(PointerMoveEvent e, Offset p) {
    final d = document!;
    if (pendingShape != null) {
      adjustShape(p);
      return;
    }
    watchPressure(e);
    watchShape(e);
    inkGesture.append(d, p, penPressure(e, pencil: inkGesture.brush.family == 'pencil'), time: e.timeStamp);
    canvasScope.scene.repaintInk();
  }

  void _moveEraser(PointerMoveEvent e, Offset p) {
    final d = document!;
    canvasScope.edits.updateEraserCursor(e.localPosition);
    if (canvasScope.tools.eraserMode == 'lasso') {
      if (eraserLasso.length < 1024 && (eraserLasso.last - p).distance > 3 / d.zoom) {
        eraserLasso.add(p);
      }
      cursor.value++;
    } else {
      canvasScope.edits.eraseAt(contacts.last!, p);
    }
    contacts.last = p;
  }

  void _resizeCrop(Offset p) {
    final d = document!;
    if (canvasScope.edits.selectionTransform.selectionHandle != null) {
      final to = studyResizeSelection(
        canvasScope.edits.selectionTransform.selectionResizeStart!,
        canvasScope.edits.selectionTransform.selectionHandle!,
        p - contacts.worldStart!,
        24 / d.zoom,
      );
      final original = canvasScope.edits.selectionTransform.selectionResizeStart!;
      final polygon = canvasScope.edits.selectionTransform.selectionResizePolygon.isEmpty
          ? [to.topLeft, to.topRight, to.bottomRight, to.bottomLeft]
          : canvasScope.edits.selectionTransform.selectionResizePolygon
                .map(
                  (point) => Offset(
                    to.left + (point.dx - original.left) * to.width / original.width,
                    to.top + (point.dy - original.top) * to.height / original.height,
                  ),
                )
                .toList();
      // Only the crop geometry is needed while the edge follows the pointer.
      // Resolve card and ink membership once on release.
      canvasScope.edits.selectionBounds = to;
      canvasScope.edits.selectionPolygon = polygon;
      cursor.value++;
    }
  }

  void _moveMarquee(Offset p) {
    final d = document!, base = _boxBase;
    if (base != null) {
      final r = marquee = Rect.fromPoints(contacts.worldStart!, p);
      final cards = Set.of(base.cards), ink = Set.of(base.ink);
      if (r.width * d.zoom >= 3 && r.height * d.zoom >= 3) {
        final polygon = canvasScope.edits.rectCorners(r);
        for (final c in d.cardsInLasso(polygon, r)) {
          if (!cards.add(c.id)) cards.remove(c.id);
        }
        for (final id in d.strokesInPolygon(polygon, freeOnly: true)) {
          if (!ink.add(id)) ink.remove(id);
        }
      }
      canvasScope.edits.selectionTransform.boxPreview = (cards: cards, ink: ink);
      cursor.value++;
      return;
    }
    if (marquee != null) {
      marquee = canvasScope.edits.lassoRectangle
          ? Rect.fromPoints(contacts.worldStart!, p)
          : marquee!.expandToInclude(Rect.fromPoints(p, p));
      if (!canvasScope.edits.lassoRectangle && (lasso.last - p).distance > 2 / d.zoom) {
        if (lasso.length >= 2048) {
          final reduced = [for (var i = 0; i < lasso.length; i += 2) lasso[i]];
          lasso
            ..clear()
            ..addAll(reduced);
        }
        lasso.add(p);
      }
      cursor.value++;
    }
  }

  void _moveHeldCard(Offset p) {
    final d = document!,
        drag = canvasScope.edits.selectionTransform.drag!,
        session = canvasScope.edits.transformSession!;
    final raw = p - canvasScope.edits.selectionTransform.transformStart;
    if (_toggleCard != null && raw.distance * d.zoom > 3) _toggleCard = null;
    Iterable<Rect> targets(Rect area) => d
        .cardsIn(area)
        .where((c) => c.onCanvas && d.visible(c.layer) && !session.cardIds.contains(c.id))
        .map((c) => c.visualBounds);
    final keys = HardwareKeyboard.instance;
    session.preview(
      translation: drag.update(raw, d.zoom, targets, shift: keys.isShiftPressed,
          enabled: !keys.isControlPressed && !keys.isMetaPressed),
    );
    final reduce = MediaQuery.disableAnimationsOf(context);
    final snapped = canvasScope.edits.selectionTransform.presentGuides(canvasScope.mount, cursor, reduce);
    if (snapped && contacts.touching && !reduce && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(HapticFeedback.selectionClick());
    }
    cursor.value++;
  }

  @override
  Widget videoInput(Widget child) => VideoCardHoldScope(
    writing: canvasScope.viewport.writing,
    onControlDown: (e) => contacts.controlPointers.add(e.pointer),
    onSurfaceEnd: (e) => contacts.controlPointers.remove(e.pointer),
    child: child,
  );

  void _clearInkInput() {
    clearPrediction();
    lastRealStylusTime = null;
    resetShape();
    inkGesture.clear();
    canvasScope.scene.repaintInk();
  }

  void _discardPreview() {
    _mousePress = null;
    _toggleCard = null;
    _boxBase = null;
    canvasScope.edits.selectionTransform.boxPreview = null;
    canvasScope.edits.links.clear();
    canvasScope.edits.finishTransform(cancel: true);
    canvasScope.edits.selectionTransform.clearResize();
    marquee = null;
    lasso.clear();
    eraserLasso.clear();
    eraserCursor = null;
    cursor.value++;
  }

  @override
  void cancelInteraction() {
    document?.endNudge();
    canvasScope.viewport.motion.interrupt();
    final d = document;
    final origin = contacts.initialView;
    if (d != null && origin != null && (d.camera != origin.$1 || d.zoom != origin.$2)) {
      d.zoom = origin.$2;
      canvasScope.viewport.motion.position(d, origin.$1);
    }
    final redraw = erasing || drawingPointer != null || canvasScope.edits.transformSession != null;
    if (erasing) canvasScope.edits.finishErase(cancel: true);
    // A nested PDF receives a new pen before this ancestor sees the down.
    // Cancel only the old contact, never the pen that is taking over.
    if (contacts.role == CanvasGesture.contentReading) {
      for (final pointer in contacts.pointerIds) {
        for (final key in canvasScope.reader.pdfBodies.values) {
          key.currentState?.reader.currentState?.cancelInk(pointer);
        }
      }
    }
    if (drawingPointer != null || erasing) _clearInkInput();
    _discardPreview();
    contacts.reset(rollback: true);
    if (redraw) {
      canvasScope.scene.invalidateScene();
      update(() {});
    }
  }

  void _commitInk(PointerEvent e, StudyDocument d) {
    if (pendingShape == null && inkGesture.points.isNotEmpty) {
      inkGesture.append(
        d,
        canvasScope.viewport.toWorld(e.localPosition),
        inkGesture.points.last.pressure,
        lift: true,
      );
    }
    canvasScope.edits.commitStroke(inkGesture.stroke(d), shapePreview);
  }

  // Erase is a press-and-hold at touchdown. Once the pen has travelled,
  // endpoint holds belong to shape recognition, even with heavy pressure.
  @override
  void watchPressure(PointerEvent e) {
    final pointer = e.pointer, keep = inkGesture.points.length - 1;
    inkGesture.press.observe(e, pressureEraser ? pressureThreshold : null, () {
      final local = contacts.positionOf(pointer);
      if (!mounted || drawingPointer != pointer || local == null) return;
      resetShape();
      final prefix = keep <= 1 ? null : inkGesture.stroke(document!, inkGesture.points.take(keep).toList());
      clearPrediction();
      inkGesture.clear();
      contacts.claim(CanvasGesture.inkErasing);
      canvasScope.edits.startErase(local, canvasScope.viewport.toWorld(local), prefix: prefix);
      canvasScope.scene.invalidateScene();
      canvasScope.scene.repaintInk();
      if (!MediaQuery.disableAnimationsOf(context)) unawaited(HapticFeedback.selectionClick());
    });
  }

  void _finishRegion(PointerEvent e) {
    if (canvasScope.tools.activeTool == StudyTool.region && marquee != null) {
      canvasScope.edits.finishSelection(canvasScope.viewport.toWorld(e.localPosition));
    }
    if (canvasScope.edits.selectionTransform.selectionHandle != null) {
      canvasScope.edits.setRegionSelection(
        canvasScope.edits.selectionBounds!,
        canvasScope.edits.selectionPolygon,
        keepCrop: true,
      );
      canvasScope.edits.selectionTransform.clearResize();
    }
    marquee = null;
    lasso.clear();
  }

  @override
  void up(PointerEvent e) {
    if (!contacts.owns(e.pointer)) return;
    _mousePress = null;
    if (e is PointerCancelEvent) {
      cancelInteraction();
      return;
    }
    canvasScope.viewport.motion.stopEdge();
    final d = document!, role = contacts.role;
    final reviewTap=_reviewTap;
    _reviewTap=null;
    if(reviewTap!=null&&(e.position-reviewTap.$2).distance<=kTouchSlop){
      canvasScope.edits.finishTransform(cancel:true);
      contacts.reset();
      canvasScope.edits.editInkGroups([reviewTap.$1]);
      return;
    }
    final tap = contacts.blankTapStart;
    if (tap != null && (e.position - tap).distance <= kTouchSlop) {
      canvasScope.drawer.panelKey.currentState?.dismiss();
    }
    final edits = canvasScope.edits;
    if (_boxBase != null) {
      _moveMarquee(canvasScope.viewport.toWorld(e.localPosition));
      final preview = edits.selectionTransform.boxPreview!;
      edits.selection
        ..clear()
        ..addAll(preview.cards);
      edits.detail.clear();
      edits.detail.strokeIds.addAll(preview.ink);
      edits.regionSelection = null;
      edits.selectionPolygon = [];
      edits.selectionReady = false;
      edits.cropOnly = false;
      edits.selectionBounds = edits.boundsOfSelection();
      edits.selectionTransform.boxPreview = null;
      _boxBase = null;
      marquee = null;
      contacts.reset();
      cursor.value++;
      edits.refreshSelection();
      return;
    }
    if (_toggleCard case final id?) {
      _toggleCard = null;
      edits.finishTransform(cancel: true);
      edits.selection.remove(id);
      edits.selectionBounds = edits.boundsOfSelection();
      edits.refreshSelection();
    }
    if (canvasScope.edits.links.press != null) canvasScope.edits.endCardLink(e);
    if (canvasScope.edits.transformSession != null) canvasScope.edits.finishTransform();
    final cameraOnly =
        role == CanvasGesture.cameraPan ||
        role == CanvasGesture.cameraPinch ||
        role == CanvasGesture.guardedTouch;
    if (role == CanvasGesture.cameraPan) {
      canvasScope.viewport.motion.endPan(d, e, reduceMotion: MediaQuery.disableAnimationsOf(context));
    }
    final writing = drawingPointer == e.pointer;
    if (writing) _commitInk(e, d);
    if (erasing) {
      if (canvasScope.tools.eraserMode == 'lasso') d.eraseLasso(eraserLasso);
      canvasScope.edits.finishErase(cancel: false);
      eraserLasso.clear();
      eraserCursor = null;
    }
    if (drawingPointer != null || erasing) _clearInkInput();
    if (contacts.lift(e, d.camera)) return;
    _finishRegion(e);
    contacts.reset();
    cursor.value++;
    if (role == CanvasGesture.objectDragging) return;
    if (!cameraOnly && !writing && role != CanvasGesture.contentReading) {
      canvasScope.scene.invalidateScene();
      update(() {});
    }
  }
}
