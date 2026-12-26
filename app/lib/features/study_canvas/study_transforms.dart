import '../../l10n/l10n.dart';
import 'canvas_guides.dart';
import 'anchor_graph.dart';
import 'package:flutter/foundation.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_pointer_contacts.dart';
import 'canvas_snap.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_agent_ui.dart';
import 'study_document.dart';
import 'study_interaction_widgets.dart';
import 'study_selection_geometry.dart';
import 'study_transform.dart';

mixin StudyTransforms on EditingBase {
  PointerEvent _surfaceEvent(PointerEvent e) {
    final box = canvasScope.input.inputSurface.currentContext!.findRenderObject() as RenderBox;
    return e.transformed(Matrix4.inverted(box.getTransformTo(null)));
  }

  Offset _surfacePoint(Offset global) =>
      (canvasScope.input.inputSurface.currentContext!.findRenderObject() as RenderBox).globalToLocal(global);

  @override
  bool keyboardTransform(LogicalKeyboardKey key, HardwareKeyboard keys) {
    final direction = switch (key) {
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      _ => null,
    };
    if (direction == null ||
        keys.isMetaPressed ||
        keys.isControlPressed ||
        selectionBusy ||
        detail.objectId != null ||
        (!selectionReady && selection.isEmpty && detail.strokeIds.isEmpty) ||
        (selectionReady && cropOnly)) {
      return false;
    }
    final bounds = boundsOfSelection();
    if (bounds == null || !regionCanTransform) return false;
    final d = document!;
    canvasScope.viewport.motion.interrupt();
    selectionTransform.transformSession = StudyTransformSession(
      d,
      selection,
      detail.strokeIds,
      pivot: bounds.center,
      nudge: true,
    )..preview(translation: direction * ((keys.isShiftPressed ? 10 : 1) / d.zoom));
    finishTransform();
    return true;
  }

  @override
  void refreshSelection() {
    // Region controls can dock below the workspace and resize it. Direct
    // manipulation in Select changes only placements and selection chrome.
    if (canvasScope.tools.activeTool != StudyTool.select || selectionReady || selectionToolbarDocked) {
      update(() {});
      return;
    }
    canvasScope.viewport.visibility.revision.value++;
    selectionTransform.controls.value++;
    measureSelectionControls();
  }

  @override
  void finishTransform({bool cancel = false}) {
    final session = selectionTransform.transformSession;
    final copy = selectionTransform.drag?.operation == DragOperation.copy;
    selectionTransform.drag = null;
    selectionTransform.clearGuides();
    selectionTransform.transformPointer = null;
    selectionTransform.transformCorner = null;
    selectionTransform.rotatePivot = null;
    if (session == null) return;
    if (cancel || copy) session.cancel();
    final committed = !cancel && !copy && session.commit();
    selectionTransform.transformSession = null;
    if (copy && !cancel && session.changed) {
      duplicateSelection(offset: session.translation);
    }
    final crop = regionSelection;
    if (selectionReady && crop != null) {
      if (committed) {
        final single = singleFrameCard;
        final polygon =
            single?.corners ??
            (selectionPolygon.isEmpty ? rectCorners(crop) : selectionPolygon).map(session.project).toList();
        setSelectionCrop(pointsBounds(polygon), polygon);
        if (groupTransform && groupSelected) selectionBounds = boundsOfSelection();
      }
    } else {
      selectionBounds = boundsOfSelection();
    }
    canvasScope.scene.invalidateScene();
    canvasScope.input.cursor.value++;
    selectionTransform.rotationLabel = null;
    if (mounted) refreshSelection();
    session.dispose();
    if (!committed && canvasScope.repository.hasUnsavedEdits) {
      canvasScope.repository.persistence.scheduleSave(canvasScope.repository.saveWhenIdle);
    }
  }

  void _beginGrip(PointerDownEvent e, {int? corner}) {
    if (canvasScope.input.contacts.active) {
      canvasScope.input.down(_surfaceEvent(e) as PointerDownEvent);
      return;
    }
    final d = document!, bounds = selectionReady ? selectionBounds : boundsOfSelection();
    if (bounds == null || !d.canRotateSelection(selection, detail.strokeIds)) {
      return;
    }
    final single = singleFrameCard;
    final corners = single == null ? rectCorners(bounds) : StudyCardTransform(single).corners;
    final local = _surfacePoint(e.position), world = canvasScope.viewport.toWorld(local);
    final pivot = corner == null ? bounds.center : corners[(corner + 2) % 4];
    final event = _surfaceEvent(e) as PointerDownEvent;
    if (!canvasScope.input.routeContact(event)) return;
    canvasScope.input.contacts.claim(CanvasGesture.objectTransform);
    selectionTransform.transformSession = StudyTransformSession(
      d,
      Set.of(selection),
      Set.of(detail.strokeIds),
      pivot: pivot,
    );
    selectionTransform.transformPointer = e.pointer;
    selectionTransform.transformCorner = corner;
    if (corner != null) {
      selectionTransform.grip = GripSnap()..speed.sample(local, e.timeStamp);
    }
    selectionTransform.transformStart = world;
    selectionTransform.transformVector = corner == null ? world - pivot : corners[corner] - pivot;
    selectionTransform.rotateLast = (world - pivot).direction;
    selectionTransform.rotationRaw = 0;
    selectionTransform.rotationBase = single == null ? 0 : StudyCardTransform(single).angle;
    selectionTransform.angleSnap = StudyAngleSnap();
    selectionTransform.rotatePivot = corner == null ? pivot : null;
    canvasScope.repository.persistence.cancelSave();
    update(() {});
  }

  void _moveGrip(PointerMoveEvent e) {
    if (selectionTransform.transformPointer != e.pointer || selectionTransform.transformSession == null) {
      canvasScope.input.move(_surfaceEvent(e) as PointerMoveEvent);
      return;
    }
    final d = document!, session = selectionTransform.transformSession!;
    final event = _surfaceEvent(e) as PointerMoveEvent;
    if (!canvasScope.input.contacts.move(event)) return;
    final p = canvasScope.viewport.toWorld(event.localPosition);
    if (selectionTransform.transformCorner case final corner?) {
      final grip = selectionTransform.grip!;
      grip.speed.sample(event.localPosition, e.timeStamp);
      final keys = HardwareKeyboard.instance;
      final centered = keys.isAltPressed;
      final single = session.resizesSingleCard ? session.originals.single : null;
      final frame = single?.contentRect ?? boundsOfSelection()!;
      Size resolve(Size raw, Size minimum) => grip.resolve(
        original: frame.size, raw: raw, minimum: minimum, center: frame.center, corner: corner,
        angle: single == null ? 0 : StudyCardTransform(single).angle,
        centered: centered, proportional: single == null || keys.isShiftPressed,
        enabled: !keys.isControlPressed && !keys.isMetaPressed, zoom: d.zoom,
        neighbors: (area) => d.cardsIn(area)
            .where((c) => c.onCanvas && d.visible(c.layer) && !session.cardIds.contains(c.id))
            .map((c) => c.visualBounds),
      );
      final delta = p - selectionTransform.transformStart;
      if (single != null) {
        session.previewCorner(corner, delta, centered: centered, resolve: resolve);
      } else if (!frame.isEmpty) {
        final v = selectionTransform.transformVector;
        final change = (delta.dx * v.dx + delta.dy * v.dy) / math.max(1e-9, v.distanceSquared);
        final scale = session.limitScale(1 + change * (centered ? 2 : 1));
        final size = resolve(frame.size * scale, frame.size * session.limitScale(0));
        final factor = session.limitScale(size.width / frame.width);
        session.preview(scale: factor,
            translation: centered ? (frame.center - session.pivot) * (1 - factor) : Offset.zero);
      }
      final reduce = MediaQuery.disableAnimationsOf(context);
      final entered = selectionTransform.presentGuides(canvasScope.mount, canvasScope.input.cursor, reduce);
      if (entered && !reduce && e.kind != PointerDeviceKind.mouse && defaultTargetPlatform == TargetPlatform.android) {
        unawaited(HapticFeedback.selectionClick());
      }
    } else {
      final v = p - session.pivot;
      if (v.distance * d.zoom < 4) return;
      final angle = v.direction;
      selectionTransform.rotationRaw += studyAngle(angle - selectionTransform.rotateLast);
      selectionTransform.rotateLast = angle;
      final before = selectionTransform.angleSnap.locked;
      final snapped = selectionTransform.angleSnap.update(
        selectionTransform.rotationBase + selectionTransform.rotationRaw,
        enabled: !HardwareKeyboard.instance.isAltPressed,
      );
      session.preview(angle: snapped - selectionTransform.rotationBase);
      if (selectionTransform.angleSnap.locked != null &&
          before != selectionTransform.angleSnap.locked &&
          !MediaQuery.disableAnimationsOf(context) && defaultTargetPlatform == TargetPlatform.android &&
          e.kind != PointerDeviceKind.mouse) {
        unawaited(HapticFeedback.selectionClick());
      }
      final degrees = studyAngle(snapped) * 180 / math.pi;
      selectionTransform.rotationLabel = '${(degrees.abs() == 180 ? 180 : degrees).toStringAsFixed(1)}°';
    }
    canvasScope.input.cursor.value++;
  }

  void _endGrip(PointerEvent e) {
    canvasScope.input.up(_surfaceEvent(e));
  }

  void _beginCardLink(PointerDownEvent e, StudyCard card, StudyCardEdge edge) {
    final d = document!;
    if (canvasScope.input.contacts.active) {
      canvasScope.input.down(_surfaceEvent(e) as PointerDownEvent);
      return;
    }
    if (e.buttons != kPrimaryButton || !d.editable(card.layer)) {
      return;
    }
    if (!canvasScope.input.routeContact(_surfaceEvent(e) as PointerDownEvent)) return;
    canvasScope.input.contacts.claim(CanvasGesture.connectionDragging);
    links.begin(LinkPress(e.pointer, e.position, d, card, edge));
    links.move(_surfacePoint(e.position));
  }

  @override
  void endCardLink(PointerEvent e) {
    final drag = links.press;
    if (drag == null || drag.pointer != e.pointer) return;
    final moved = links.tip.value != null;
    links.clear();
    final d = drag.document;
    final pressed = drag.body ?? drag.reconnect?.link;
    if (!moved && pressed != null) {
      final link = pressed;
      if (e is PointerUpEvent &&
          (e.position - drag.down).distance < drag.slop &&
          d == document &&
          d.connectionById(link.id) == link) {
        if(link.anchorLink case final edge?){
          final a=d.endpointBounds(link.from),b=d.endpointBounds(link.to);
          if(a==null||b==null)return;
          final press=canvasScope.viewport.toWorld(_surfacePoint(e.position));
          final nearFrom=(a.center-press).distance<(b.center-press).distance;
          final anchor=canvasScope.evidence.anchorAt(nearFrom?edge.source:edge.target,link.id);
          if(anchor!=null)unawaited(canvasScope.evidence.focusSource(anchor));
        }
        update(() => editingConnectionId = link.id);
      }
      return;
    }
    final card = drag.card;
    if (card == null) return;
    if (e is! PointerUpEvent ||
        (e.position - drag.down).distance < 6 ||
        document != d ||
        d.cardById(card.id) != card ||
        !d.editable(card.layer)) {
      return;
    }
    final drop = _surfacePoint(e.position);
    if (!(Offset.zero & canvasScope.viewport.size).contains(drop)) return;
    final target = drag.resolve(drop);
    final passage=target==null?null:d.passageViews[target.card.id]?.passageAt(canvasScope.viewport.toWorld(drop));
    final valid = target != null && _commitCardLink(d, card, drag, target,passage);
    if (MediaQuery.disableAnimationsOf(context)) return;
    links.feedback.value = (valid
        ? canvasScope.viewport.toScreen(StudyCardTransform(target.card).edgeCenter(target.edge))
        : drop, valid);
    if (valid && defaultTargetPlatform == TargetPlatform.android && e.kind != PointerDeviceKind.mouse) {
      unawaited(HapticFeedback.lightImpact());
    }
  }

  bool _commitCardLink(StudyDocument d, StudyCard card, LinkPress drag, Port target, Locator? passage) {
    final reconnect = drag.reconnect;
    final link = reconnect?.link;
    final index = link == null ? -1 : d.connectionSlot(link.id);
    if (link == null && d.connections.length >= 4000) return false;
    if (link != null &&
        (index < 0 ||
            d.connections[index] != link ||
            editableConnectionCard(d, link.from) == null ||
            editableConnectionCard(d, link.to) == null)) {
      return false;
    }
    final moveFrom = reconnect?.fromEnd == true;
    final from = moveFrom ? target.card.id : card.id;
    final to = moveFrom ? card.id : target.card.id;
    final fromEdge = moveFrom ? target.edge : drag.edge;
    final toEdge = moveFrom ? drag.edge : target.edge;
    bool matches(StudyConnection c) =>
        c.from == from && c.to == to && c.fromEdge == fromEdge && c.toEdge == toEdge;
    if (passage==null && d.connectionsFor([from]).any(matches)) return false;
    final id = link?.id ?? studyId();
    final prior=link?.anchorLink;
    final anchor=passage==null&&prior==null?null:AnchorLink(id,
      moveFrom?passage??Locator.cardRef(from):prior?.source??Locator.cardRef(from),
      moveFrom?prior?.target??Locator.cardRef(to):passage??Locator.cardRef(to),
      prior?.relation??AnchorRelation.expand,prior?.preview??l10n.studyLinkTitle);
    d.checkpointConnection(id);
    if (link == null) {
      d.connections.add(StudyConnection(id, from, to, '',anchorLink:anchor, fromEdge: fromEdge, toEdge: toEdge));
    } else {
      d.connections[index] = link.copy(from: from, to: to, anchorLink:anchor,fromEdge: fromEdge, toEdge: toEdge);
    }
    d.changed();
    // Keep prompt link persistence, after the drop frame and outside the input callback.
    canvasScope.repository.persistence.scheduleSave(
      canvasScope.repository.saveWhenIdle,
      delay: const Duration(milliseconds: 32),
    );
    return true;
  }

  @override
  Widget cardLinkPreview(StudyDocument d) => Positioned.fill(
    child: IgnorePointer(
      child: AnimatedBuilder(
        animation: Listenable.merge([links.hint, links.feedback]),
        builder: (_, _) {
          final drag = links.press;
          final preview = links.hint.value;
          if (drag == null || preview == null || drag.document != d) {
            final feedback = links.feedback.value;
            if (feedback == null) return const SizedBox.shrink();
            final (at, ok) = feedback;
            return Stack(children: [
              Positioned(left: at.dx - 15, top: at.dy - 15,
                child: TweenAnimationBuilder<double>(
                  key: ValueKey(feedback),
                  tween: Tween(begin: 1, end: 0), duration: const Duration(milliseconds: 160),
                  onEnd: () {
                    if (links.feedback.value == feedback) links.feedback.value = null;
                  },
                  builder: (_, t, child) => Opacity(opacity: t, child: child),
                  child: CircleAvatar(radius: 15,
                    backgroundColor: ok ? chrome.accent : Theme.of(context).colorScheme.error,
                    child: Icon(ok ? Icons.check : Icons.close, color: chrome.paper, size: 17)),
                )),
            ]);
          }
          return RepaintBoundary(
            child: _LinkPreview(
              drag, links.tip, chrome.accent, preview,
              reduceMotion: MediaQuery.disableAnimationsOf(context),
            ),
          );
        },
      ),
    ),
  );

  @override
  List<Offset> rectCorners(Rect r) => [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];

  @override
  Rect pointsBounds(List<Offset> points) => points.fold(
    Rect.fromPoints(points.first, points.first),
    (bounds, p) => bounds.expandToInclude(Rect.fromPoints(p, p)),
  );

  @override
  StudyCard? get singleFrameCard =>
      (!selectionReady || !cropOnly) &&
          detail.objectId == null &&
          selection.length == 1 &&
          detail.strokeIds.isEmpty
      ? document!.cardById(selection.single)
      : null;

  @override
  bool get regionCanTransform => document!.canRotateSelection(selection, detail.strokeIds);

  @override
  Widget transformFrame(Widget? actions) {
    final d = document!;
    if (canvasScope.input.drawingPointer != null ||
        canvasScope.transfer.snapshotting ||
        (!selectionReady && detail.objectId != null)) {
      return const SizedBox.shrink();
    }
    if (groupSelected && !groupTransform) return const SizedBox.shrink();
    final bounds = selectionReady ? selectionBounds : boundsOfSelection();
    if (bounds == null) return const SizedBox.shrink();
    final single = singleFrameCard;
    final showGrips = single?.isSection != true && regionCanTransform && !(selectionReady && cropOnly);
    if (actions == null && !selectionReady && !showGrips && single?.positionLocked != true) {
      return const SizedBox.shrink();
    }
    final card =
        (canvasScope.tools.activeTool == StudyTool.select || canvasScope.tools.activeTool == StudyTool.region)
        ? single
        : null;
    // Only positions change during a preview. Scope listeners and decoration
    // to the selection, so a new tool, card or theme replaces them together.
    final targets = (
      rotation: showGrips ? _gripTarget(null) : null,
      resize: <Widget>[
        if (showGrips && single?.collapsed != true)
          for (var i = 0; i < 4; i++) _gripTarget(i),
      ],
      links: <Widget>[
        if (card != null && d.editable(card.layer))
          for (final edge in StudyCardEdge.values) _linkTarget(card, edge),
      ],
    );
    final session = selectionTransform.transformSession;
    final original = single == null ? rectCorners(bounds) : StudyCardTransform(single).corners;
    List<Offset> corners() {
      if (selectionTransform.selectionHandle != null) {
        return rectCorners(selectionBounds!);
      }
      if (session == null) return original;
      if (single == null) return original.map(session.project).toList();
      return StudyCardTransform(session.projectedCard(single)).corners;
    }

    return Positioned.fill(
      child: AnimatedBuilder(
        animation: Listenable.merge([
          canvasScope.viewport.cameraRevision,
          session,
          if (cropOnly) canvasScope.input.cursor,
        ]),
        child: actions == null
            ? null
            : Visibility(visible: session == null, maintainState: true, child: actions),
        builder: (_, bar) => _screenTransformFrame(d, corners(), card, bar, targets),
      ),
    );
  }

  Widget _angleLabel(String label) => IgnorePointer(
    child: Material(
      borderRadius: BorderRadius.circular(8),
      color: chrome.accent,
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Text(label, style: TextStyle(color: chrome.paper)),
      ),
    ),
  );

  Widget _gripTarget(int? corner) => ClipOval(
    clipBehavior: Clip.none,
    child: Listener(
      key: ValueKey(corner == null ? 'study-rotation-handle' : 'study-resize-handle-$corner'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => _beginGrip(e, corner: corner),
      onPointerMove: _moveGrip,
      onPointerUp: _endGrip,
      onPointerCancel: _endGrip,
      child: MouseRegion(
        cursor: corner == null
            ? SystemMouseCursors.grab
            : corner.isEven ? SystemMouseCursors.resizeUpLeftDownRight : SystemMouseCursors.resizeUpRightDownLeft,
        child: Center(
          child: Container(
            width: corner == null ? 28 : 12,
            height: corner == null ? 28 : 12,
            decoration: BoxDecoration(
              color: chrome.paper,
              border: Border.all(color: chrome.accent, width: 2),
              borderRadius: BorderRadius.circular(corner == null ? 20 : 3),
            ),
            child: corner == null ? Icon(Icons.rotate_right, size: 18, color: chrome.accent) : null,
          ),
        ),
      ),
    ),
  );

  Widget _linkTarget(StudyCard source, StudyCardEdge edge) => ClipOval(
    clipBehavior: Clip.none,
    child: Listener(
      key: ValueKey('study-card-link-${edge.name}'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => _beginCardLink(e, source, edge),
      onPointerMove: (e) => canvasScope.input.move(_surfaceEvent(e) as PointerMoveEvent),
      onPointerUp: (e) => canvasScope.input.up(_surfaceEvent(e)),
      onPointerCancel: (e) => canvasScope.input.up(_surfaceEvent(e)),
      child: MouseRegion(
        cursor: SystemMouseCursors.precise,
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: chrome.accent,
              border: Border.all(color: chrome.paper, width: 1.5),
            ),
            child: const SizedBox.square(dimension: 11),
          ),
        ),
      ),
    ),
  );

  static const _hitRadius = 22.0;

  Widget _targetAt(Rect rect, Widget child) => Transform.translate(
    offset: rect.topLeft,
    child: SizedBox.fromSize(size: rect.size, child: child),
  );

  Widget _frameOutline(List<Offset> points, Offset? grip) => SizedBox.expand(
    child: IgnorePointer(
      child: CustomPaint(
        key: const ValueKey('study-selection-outline'),
        painter: _TransformOutline(
          points,
          grip,
          chrome.accent,
          region: selectionReady && cropOnly,
          paper: chrome.paper,
          snapped: selectionTransform.angleSnap.locked != null && selectionTransform.rotatePivot != null,
        ),
      ),
    ),
  );

  Widget _screenTransformFrame(
    StudyDocument d,
    List<Offset> corners,
    StudyCard? card,
    Widget? bar,
    ({Widget? rotation, List<Widget> resize, List<Widget> links}) targets,
  ) {
    final (:rotation, :resize, :links) = targets;
    final points = corners.map(canvasScope.viewport.toScreen).toList();
    final screenBounds = pointsBounds(points);
    if (!screenBounds.overlaps(Offset.zero & canvasScope.viewport.size)) {
      return const SizedBox.shrink();
    }
    final top = (points[0] + points[1]) / 2;
    final direction = top - screenBounds.center;
    final gripDistance = links.isNotEmpty ? 46.0 : 32.0;
    final grip =
        top +
        (direction.distance < 1 ? Offset(0, -gripDistance) : direction / direction.distance * gripDistance);
    Rect target(Offset p) => Rect.fromCircle(center: p, radius: _hitRadius);
    return Stack(
      alignment: Alignment.topLeft,
      clipBehavior: Clip.none,
      children: [
        _frameOutline(points, rotation != null ? grip : null),
        for (var i = 0; i < resize.length; i++) _targetAt(target(points[i]), resize[i]),
        for (var i = 0; i < links.length; i++)
          _targetAt(studyLinkTarget(points, i, resize.isEmpty ? 0 : _hitRadius), links[i]),
        if (rotation != null) _targetAt(target(grip), rotation),
        if (bar != null && (card == null || overviewActionRect(d,card)==null))
          SizedBox.expand(
            child: CustomSingleChildLayout(
              delegate: CanvasFloatingLayout(screenBounds, canvasScope.bars.topBarsBottom, [
                ...selectionObstacles,
                if (rotation != null) target(grip),
                if (resize.isNotEmpty) ...points.map(target),
              ], keepAbove: true),
              child: bar,
            ),
          ),
        if (selectionTransform.grip?.dimensions case final size?)
          Positioned(
            left: (screenBounds.center.dx - 48).clamp(0.0, math.max(0.0, canvasScope.viewport.size.width - 120)),
            top: (screenBounds.bottom + 12).clamp(0.0, math.max(0.0, canvasScope.viewport.size.height - 36)),
            child: _angleLabel('${size.width.round()} × ${size.height.round()}'),
          ),
        if (selectionTransform.rotationLabel != null)
          Positioned(
            left: grip.dx + 24,
            top: grip.dy - 16,
            child: _angleLabel(selectionTransform.rotationLabel!),
          ),
      ],
    );
  }
}

// Keep the ring on the same paint layer as the moving line. A change of
// magnetism animates one scalar, with no layout work on the fade frames.
class _LinkPreview extends StatefulWidget {
  const _LinkPreview(this.drag, this.live, this.accent, this.hint, {required this.reduceMotion});
  final LinkPress drag;
  final LinkTip live;
  final Color accent;
  final (Offset?, bool) hint;
  final bool reduceMotion;

  @override
  State<_LinkPreview> createState() => _LinkPreviewState();
}

class _LinkPreviewState extends State<_LinkPreview> with SingleTickerProviderStateMixin {
  late final intensity = AnimationController(vsync: this, duration: const Duration(milliseconds: 100));
  Offset? lastPort;
  double? goal;

  void _updateHint() {
    final (port, locked) = widget.hint;
    lastPort = port ?? lastPort;
    final next = port == null ? 0.0 : locked ? 1.0 : .45;
    if (widget.reduceMotion || goal == null) {
      intensity.value = next;
    } else if (next != goal) {
      intensity.animateTo(next, duration: const Duration(milliseconds: 100), curve: Curves.easeOut);
    }
    goal = next;
  }

  @override
  void initState() {
    super.initState();
    _updateHint();
  }

  @override
  void didUpdateWidget(_LinkPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateHint();
  }

  @override
  void dispose() {
    intensity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    key: const ValueKey('study-card-link-preview'),
    painter: _CardLinkPreviewPainter(widget.drag, widget.live, widget.accent, lastPort, intensity),
  );
}

class _CardLinkPreviewPainter extends CustomPainter {
  _CardLinkPreviewPainter(this.drag, this.live, this.accent, this.port, this.intensity)
    : super(repaint: Listenable.merge([live, intensity]));
  final LinkPress drag;
  final LinkTip live;
  final Color accent;
  final Offset? port;
  final Animation<double> intensity;

  @override
  void paint(Canvas canvas, Size size) {
    final preview = live.value;
    if (preview == null) return;
    final (position, target) = preview;
    final d = drag.document;
    Offset screen(Offset world) => world * d.zoom + d.camera;
    final fixed = screen(StudyCardTransform(drag.card!).edgeCenter(drag.edge));
    var tip = target == null ? position : screen(StudyCardTransform(target.card).edgeCenter(target.edge));
    final view=d.passageViews[target?.card.id];
    final p=view?.passageAt((position-d.camera)/d.zoom);
    final r=p==null?null:view?.passageRect(p);
    if(r!=null){
      canvas.drawRect(Rect.fromPoints(screen(r.topLeft),screen(r.bottomRight)).inflate(3),Paint()..color=accent.withValues(alpha:.2));
      tip=screen(r.center);
    }
    final fixedCenter = screen(drag.card!.rect.center);
    final movingCenter = target == null ? null : screen(target.card.rect.center);
    final path = drag.reconnect?.fromEnd == true
        ? cardLinkPath(tip, fixed, movingCenter, fixedCenter, 1)
        : cardLinkPath(fixed, tip, fixedCenter, movingCenter, 1);
    final link = drag.reconnect?.link;
    final color = link == null || link.color == 0 ? accent : Color(link.color);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = color.withValues(alpha: .75),
    );
    canvas.drawCircle(tip, target != null ? 6 : 3, Paint()..color = color);
    final glow = intensity.value;
    if (port != null && glow > 0) {
      canvas.drawCircle(port!, 12, Paint()..color = accent.withValues(alpha: .16 * glow));
      canvas.drawCircle(
        port!,
        12,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1 + glow
          ..color = accent.withValues(alpha: glow),
      );
    }
    final direction = link?.direction ?? 'none';
    if (direction == 'none') return;
    final metric = path.computeMetrics().firstOrNull;
    if (metric != null) {
      drawConnectionArrows(canvas, metric, direction, color, 1);
    }
  }

  @override
  bool shouldRepaint(_CardLinkPreviewPainter old) => true;
}

class _TransformOutline extends CustomPainter {
  _TransformOutline(
    this.points,
    this.grip,
    this.color, {
    required this.region,
    required this.paper,
    this.snapped = false,
  });
  final bool region;
  final Color paper;
  final List<Offset> points;
  final Offset? grip;
  final Color color;
  final bool snapped;
  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawPath(Path()..addPolygon(points, true), pen);
    if (region) {
      final fill = Paint()..color = paper;
      for (var i = 0; i < points.length; i++) {
        final mid = (points[i] + points[(i + 1) % points.length]) / 2;
        canvas.drawCircle(mid, 4, fill);
        canvas.drawCircle(mid, 4, pen);
        if (grip == null) {
          canvas.drawCircle(points[i], 4, fill);
          canvas.drawCircle(points[i], 4, pen);
        }
      }
    }
    final handle = grip;
    if (handle != null) {
      canvas.drawLine((points[0] + points[1]) / 2, handle, pen);
    }
    if (snapped && handle != null) {
      final centre = (points[0] + points[2]) / 2;
      canvas.drawLine(centre - (handle - centre), handle, pen..strokeWidth = .7);
    }
  }

  @override
  bool shouldRepaint(_TransformOutline old) => true;
}
