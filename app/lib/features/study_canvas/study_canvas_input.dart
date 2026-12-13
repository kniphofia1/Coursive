part of 'study_canvas.dart';

extension _CanvasInput on StudyCanvasState {
  bool _overReader(Offset local) {
    final point = _world(local);
    final card = document!.cardAt(point);
    return card != null &&
        !card.collapsed &&
        card.readingSurface &&
        !_inHeader(card, point);
  }

  bool _inHeader(StudyCard card, Offset world) {
    final transform = StudyCardTransform(card);
    return studyHeaderHit(
      transform.toLocal(world).dy,
      transform.layoutSize.height,
      card.contentScale * document!.zoom,
    );
  }

  Iterable<GlobalKey<_CanvasPdfState>> get _visiblePdfs =>
      _pdfBodies.values.where((key) {
        final card = key.currentState?.widget.card;
        return card != null && _visibility.showsDetail(card);
      });

  bool _hit(GlobalKey key, Offset global) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    return box != null && box.hasSize && box.size.contains(box.globalToLocal(global));
  }

  bool _onPdf(Offset global) => _visiblePdfs.any((key) => _hit(key, global));

  void _clearPaperCursor() {
    if (_eraserCursor != null) {
      _eraserCursor = null;
      _cursor.value++;
    }
  }

  bool _selectsPdf(String id) =>
      _tool == StudyTool.region ||
      (_tool == StudyTool.select &&
          _selection.contains(id) &&
          _detail.objectId == null);

  bool _overControls(
    Offset global, {
    bool expandedInk = false,
    bool includePdf = true,
  }) {
    for (final key in [
      _dockKey,
      _zoomKey,
      _draftBarKey,
      _selectionMenuKey,
      if (_transformSession == null) _cardActionsKey,
      _overviewActionsKey,
      _moduleKey,
      _toolbarKey,
      _topBarKey,
      _shelfKey,
      if (includePdf)
        for (final key in _visiblePdfs)
          if (!_selectsPdf(key.currentState!.widget.card.id) &&
              (key.currentState!.widget.root == null || expandedInk))
            key,
    ]) {
      if (_hit(key, global)) return true;
    }
    return false;
  }

  bool _routeContact(PointerDownEvent e) {
    final d = document!;
    final decision = _contacts.begin(e, d.camera, d.zoom);
    if (decision == ContactDecision.blocked) return false;
    _motion.interrupt();
    if (decision == ContactDecision.pinch) {
      _discardPreview();
      _contacts.restoreSelection?.call();
      _contacts.restoreSelection = null;
      return false;
    }
    _rememberSelection();
    return true;
  }

  void _rememberSelection() {
    final cards = Set.of(_selection), ink = Set.of(_detail.strokeIds);
    final (id, start, end, region) = (
      _detail.objectId,
      _detail.start,
      _detail.end,
      _detail.region,
    );
    final (bounds, crop, polygon, ready) = (
      _selectionBounds,
      _regionSelection,
      _selectionPolygon,
      _selectionReady,
    );
    _contacts.restoreSelection = () {
      // A frame may have published the first finger's deselection before
      // another finger promotes it to a pinch.
      final changed =
          _selectionReady != ready ||
          _selectionBounds != bounds ||
          _regionSelection != crop ||
          _detail.objectId != id ||
          !setEquals(_selection, cards) ||
          !setEquals(_detail.strokeIds, ink);
      _selection
        ..clear()
        ..addAll(cards);
      _detail
        ..objectId = id
        ..start = start
        ..end = end
        ..region = region;
      _detail.strokeIds
        ..clear()
        ..addAll(ink);
      _selectionBounds = bounds;
      _regionSelection = crop;
      _selectionPolygon = polygon;
      _selectionReady = ready;
      if (changed) _refreshSelection();
    };
  }

  void _beginCardDrag(StudyCard card, Offset point) {
    final d = document!;
    final extend = HardwareKeyboard.instance.isShiftPressed;
    final selected = _selection.contains(card.id) && _detail.objectId == null;
    if (!selected) {
      if (!extend) _selection.clear();
      _selection.add(card.id);
    }
    _detail.clear();
    _selectionReady = false;
    _regionSelection = null;
    _selectionPolygon = [];
    _selectionBounds = null;
    if (d.canTransformCard(card)) {
      _beginTranslation(point, _boundsOfSelection()!);
    }
    _refreshSelection();
  }

  void _beginTranslation(Offset point, Rect bounds) {
    final d = document!;
    final cards = Set.of(_selection);
    final duplicate = HardwareKeyboard.instance.isAltPressed;
    if (duplicate && d.cardsById(cards).any((c) => !c.duplicable)) return;
    _contacts.claim(CanvasGesture.objectDragging);
    _transform.drag = CanvasSnap(
      bounds,
      operation: duplicate ? DragOperation.copy : DragOperation.move,
    );
    _transform.transformSession = StudyTransformSession(
      d,
      cards,
      Set.of(_detail.strokeIds),
      pivot: bounds.center,
    );
    _transform.transformStart = point;
    _storage.cancelSave();
  }

  void _preemptTouch() {
    if (_contacts.touching) _cancelInteraction();
  }

  void _down(PointerDownEvent e) {
    final d = document!;
    if (_editingConnectionId != null) _dismissConnection();
    // Controls remain usable by the other hand during pen contact.
    if (_overControls(e.position, includePdf: false) ||
        _contacts.controlPointers.contains(e.pointer)) {
      return;
    }
    if (isPen(e)) _preemptTouch();
    final point = _world(e.localPosition);
    final card = d.cardAt(point);
    if (_textCard?.containsWorld(point) == true) return;
    final actions = card == null
        ? null
        : _cardHeaderActions[card.id]?.currentContext?.findRenderObject()
              as RenderBox?;
    if (actions != null &&
        actions.hasSize &&
        actions.size.contains(actions.globalToLocal(e.position))) {
      return;
    }
    if (!_routeContact(e)) return;
    if (_tool == StudyTool.select && !isPen(e) && e.buttons == kPrimaryButton &&
        d.pluginsIn(Rect.fromCircle(center: point, radius: .01))
            .any((o) => o.mode != 'fixed' && o.rect.contains(point))) {
      return;
    }
    if (card == null &&
        !isPen(e) &&
        _drawerKey.currentState?.dismissible == true &&
        !d.inkIn(Rect.fromCircle(center: point, radius: 3 / d.zoom)).any(
          (stroke) => stroke.bounds.inflate(3 / d.zoom).contains(point),
        )) {
      _contacts.blankTapStart = e.position;
    }
    _realStylus(e);
    final pan =
        _tool == StudyTool.pan ||
        e.buttons == kMiddleMouseButton ||
        (e.kind == PointerDeviceKind.mouse &&
            HardwareKeyboard.instance.logicalKeysPressed.contains(
              LogicalKeyboardKey.space,
            ));
    if (_tool == StudyTool.select &&
        !pan &&
        card == null &&
        !isPen(e) &&
        _beginConnectionPress(e, d, point)) {
      _contacts.claim(CanvasGesture.connectionDragging);
      _clearSelection();
      return;
    }
    _dispatchContact(e, point, card, pan);
  }

  void _dispatchContact(
    PointerDownEvent e,
    Offset point,
    StudyCard? card,
    bool pan,
  ) {
    final d = document!;
    final header = card != null && _inHeader(card, point);
    final paper =
        card != null &&
        _inlinePDF &&
        (card.type == 'pdfdoc' || _pdfPageCard(card)) &&
        !header;
    final reading =
        card != null &&
        !header &&
        (paper ||
            card.readerCard ||
            card.type == 'text' ||
            (_tool == StudyTool.select && card.readingSurface));
    final owner = studyContactOwner(
      kind: e.kind,
      header: header,
      paper: paper,
      reading: reading,
      inkTool: _ink || _tool == StudyTool.eraser,
      lasso: _tool == StudyTool.region,
      selectionHandle:
          _insideGroup(point) ||
          (_cropOnly &&
              _selectionReady &&
              _selectionBounds != null &&
              studySelectionHandleAt(_selectionBounds!, point, 16 / d.zoom) !=
                  null),
      pan: pan,
    );
    _contacts.worldStart = _contacts.last = point;
    switch (owner) {
      case StudyContactOwner.card:
      case StudyContactOwner.selection
          when card != null && card == _singleFrameCard:
        if (card != null && d.editable(card.layer)) _beginCardDrag(card, point);
      case StudyContactOwner.paper:
      case StudyContactOwner.reading:
        _contacts.claim(CanvasGesture.contentReading);
        _contacts.worldStart = _contacts.last = null;
      case StudyContactOwner.selection:
        _beginRegion(point);
      case StudyContactOwner.ink:
        _beginInk(e, point, card);
      case StudyContactOwner.camera:
        _beginNavigation(e, point, card, pan);
    }
  }

  void _beginRegion(Offset point) {
    final d = document!;
    final selected = _selectionReady && _selectionBounds != null;
    final handle = selected && _cropOnly
        ? studySelectionHandleAt(_selectionBounds!, point, 16 / d.zoom)
        : null;
    if (handle != null) {
      _transform.selectionHandle = handle;
      _transform.selectionResizeStart = _selectionBounds;
      _transform.selectionResizePolygon = List.of(_selectionPolygon);
      _contacts.claim(CanvasGesture.objectTransform);
    } else if (_insideGroup(point)) {
      _beginTranslation(point, _selectionBounds!);
    } else {
      _selectionReady = false;
      _selectionBounds = null;
      _detail.clear();
      _selection.clear();
      _regionSelection = null;
      _contacts.claim(CanvasGesture.marqueeSelecting);
      _lasso
        ..clear()
        ..add(point);
      _marquee = Rect.fromPoints(point, point);
    }
    _scene.value++;
    _update(() {});
  }

  void _beginInk(PointerDownEvent e, Offset point, StudyCard? card) {
    final d = document!, stylus = isPen(e);
    final switchToPen = _tool == StudyTool.select && stylus;
    if (switchToPen) _tool = _brushTool;
    if (_tool == StudyTool.eraser || temporaryEraser(e, buttons: _penButtons)) {
      _contacts.claimInk(e, CanvasGesture.inkErasing);
      _startErase(e.localPosition, point);
      return;
    }
    if (!d.editable(d.activeLayer)) {
      _toast(l10n.studyLayerUnavailable);
      return;
    }
    final used = d.inkPointCount;
    if (d.strokes.length >= 29000 || used >= 490000) {
      _toast(l10n.studyInkLimit);
      return;
    }
    _contacts.claimInk(e, CanvasGesture.inkDrawing);
    _resetShape();
    _inkGesture.begin(
      d,
      InkPoint(point, penPressure(e, pencil: _brush.family == 'pencil')),
      surface: card?.id ?? '',
      preset: _brush,
      size: _penWidth,
      argb: _color,
      highlighter: _tool == StudyTool.highlighter,
    );
    _watchPressure(e);
    _watchShape(e);
    _live.value++;
    if (switchToPen || _wholeCardSelected || _selectionReady) {
      _transform.controls.value++;
    }
  }

  void _beginNavigation(
    PointerDownEvent e,
    Offset point,
    StudyCard? card,
    bool pan,
  ) {
    final d = document!;
    if (e.kind == PointerDeviceKind.mouse && card != null && !pan) {
      _selection
        ..clear()
        ..add(card.id);
      _detail.clear();
      _regionSelection = null;
      _update(() {});
      return;
    }
    if (card == null && !pan) {
      final hadSelection =
          _selection.isNotEmpty ||
          _selectionReady ||
          _selectionBounds != null ||
          _detail.objectId != null ||
          _detail.region != null ||
          _detail.strokeIds.isNotEmpty;
      _selection.clear();
      _detail.clear();
      _selectionReady = false;
      _selectionBounds = null;
      if (hadSelection) {
        _scene.value++;
        _update(() {});
      }
    }
    _contacts.beginPan(d.camera);
    if (!pan &&
        card != null &&
        e.kind == PointerDeviceKind.touch &&
        d.canTransformCard(card) &&
        d.editable(card.layer)) {
      _contacts.watchHold(e.localPosition, canvasCardHoldDelay, () {
        if (!mounted || d.cardById(card.id) != card) return;
        _motion.interrupt();
        _beginCardDrag(card, point);
        unawaited(HapticFeedback.selectionClick());
      });
    }
    _motion.beginPan(e, defaultTargetPlatform);
  }

  void _move(PointerMoveEvent e) {
    if (!_contacts.move(e)) return;
    if (_drawingPointer == e.pointer) _realStylus(e);
    final d = document!;
    final link = _links.press;
    if (link != null && link.pointer == e.pointer) {
      if (_links.tip.value != null ||
          (e.position - link.down).distance >= link.slop) {
        _links.move(e.localPosition);
      }
      return;
    }
    if (_contacts.role == CanvasGesture.cameraPinch) {
      final (world, screen, zoom) = _contacts.pinch;
      _motion.anchor(d, world, screen, zoom);
      return;
    }
    if (_contacts.role == CanvasGesture.contentReading) return;
    final p = _world(e.localPosition);
    if (_contacts.role == CanvasGesture.cameraPan) {
      _motion.sample(e);
      _motion.position(d, _contacts.pan);
      return;
    }
    switch (_contacts.role) {
      case CanvasGesture.inkDrawing:
        _moveInk(e, p);
      case CanvasGesture.inkErasing:
        _moveEraser(e, p);
      case CanvasGesture.objectDragging:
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
    if (_shape != null) {
      _adjustShape(p);
      return;
    }
    _watchPressure(e);
    _watchShape(e);
    _inkGesture.append(
      d,
      p,
      penPressure(e, pencil: _inkGesture.brush.family == 'pencil'),
    );
    _live.value++;
  }

  void _moveEraser(PointerMoveEvent e, Offset p) {
    final d = document!;
    _updateEraserCursor(e.localPosition);
    if (_eraserMode == 'lasso') {
      if (_eraserLasso.length < 1024 &&
          (_eraserLasso.last - p).distance > 3 / d.zoom) {
        _eraserLasso.add(p);
      }
      _cursor.value++;
    } else {
      _eraseAt(_contacts.last!, p);
    }
    _contacts.last = p;
  }

  void _resizeCrop(Offset p) {
    final d = document!;
    if (_transform.selectionHandle != null) {
      final to = studyResizeSelection(
        _transform.selectionResizeStart!,
        _transform.selectionHandle!,
        p - _contacts.worldStart!,
        24 / d.zoom,
      );
      final original = _transform.selectionResizeStart!;
      final polygon = _transform.selectionResizePolygon.isEmpty
          ? [to.topLeft, to.topRight, to.bottomRight, to.bottomLeft]
          : _transform.selectionResizePolygon
                .map(
                  (point) => Offset(
                    to.left +
                        (point.dx - original.left) * to.width / original.width,
                    to.top +
                        (point.dy - original.top) * to.height / original.height,
                  ),
                )
                .toList();
      // Only the crop geometry is needed while the edge follows the pointer.
      // Resolve card and ink membership once on release.
      _selectionBounds = to;
      _selectionPolygon = polygon;
      _cursor.value++;
    }
  }

  void _moveMarquee(Offset p) {
    final d = document!;
    if (_marquee != null) {
      _marquee = _lassoRectangle
          ? Rect.fromPoints(_contacts.worldStart!, p)
          : _marquee!.expandToInclude(Rect.fromPoints(p, p));
      if (!_lassoRectangle && (_lasso.last - p).distance > 2 / d.zoom) {
        if (_lasso.length >= 2048) {
          final reduced = [
            for (var i = 0; i < _lasso.length; i += 2) _lasso[i],
          ];
          _lasso
            ..clear()
            ..addAll(reduced);
        }
        _lasso.add(p);
      }
      _cursor.value++;
    }
  }

  void _moveHeldCard(Offset p) {
    final d = document!, drag = _transform.drag!, session = _transformSession!;
    final raw = p - _transform.transformStart;
    Iterable<Rect> targets(Rect area) => d
        .cardsIn(area)
        .where(
          (c) =>
              c.onCanvas &&
              d.visible(c.layer) &&
              !session.cardIds.contains(c.id),
        )
        .map((c) => c.visualBounds);
    session.preview(
      translation: drag.update(
        raw,
        d.zoom,
        targets,
        shift: HardwareKeyboard.instance.isShiftPressed,
      ),
    );
    _cursor.value++;
  }

  Widget _videoInput(Widget child) => VideoCardHoldScope(
    writing: _writing,
    onControlDown: (e) => _contacts.controlPointers.add(e.pointer),
    onSurfaceEnd: (e) => _contacts.controlPointers.remove(e.pointer),
    child: child,
  );

  void _clearInkInput() {
    _clearPrediction();
    _lastRealStylusTime = null;
    _resetShape();
    _inkGesture.clear();
    _live.value++;
  }

  void _discardPreview() {
    _links.clear();
    _finishTransform(cancel: true);
    _transform.clearResize();
    _marquee = null;
    _lasso.clear();
    _eraserLasso.clear();
    _eraserCursor = null;
    _cursor.value++;
  }

  void _cancelInteraction() {
    _motion.interrupt();
    final d = document;
    final origin = _contacts.initialView;
    if (d != null &&
        origin != null &&
        (d.camera != origin.$1 || d.zoom != origin.$2)) {
      d.zoom = origin.$2;
      _motion.position(d, origin.$1);
    }
    final redraw = _erasing || _drawingPointer != null || _transformSession != null;
    if (_erasing) d?.finishErase(cancel: true);
    // A nested PDF receives a new pen before this ancestor sees the down.
    // Cancel only the old contact, never the pen that is taking over.
    if (_contacts.role == CanvasGesture.contentReading) {
      for (final pointer in _contacts.pointerIds) {
        for (final key in _pdfBodies.values) {
          key.currentState?._reader.currentState?.cancelInk(pointer);
        }
      }
    }
    if (_drawingPointer != null || _erasing) _clearInkInput();
    _discardPreview();
    _contacts.reset(rollback: true);
    if (redraw) {
      _scene.value++;
      _update(() {});
    }
  }

  void _commitInk(PointerEvent e, StudyDocument d) {
    if (_shape == null && _inkGesture.points.isNotEmpty) {
      _inkGesture.append(
        d,
        _world(e.localPosition),
        _inkGesture.points.last.pressure,
        lift: true,
      );
    }
    final firstNew = d.strokes.length;
    final controlsChanged =
        !d.canUndo ||
        d.canRedo ||
        _wholeCardSelected ||
        _selectionReady ||
        (_selection.firstOrNull ?? '') != _inkGesture.anchor;
    d.addStroke(_inkGesture.stroke(d));
    _commitShape(firstNew);
    if (controlsChanged) _transform.controls.value++;
    final added = d.strokes.getRange(firstNew, d.strokes.length);
    _detail.clear();
    _detail.strokeIds.addAll(added.map((s) => s.id));
    var region = added
        .map((s) => s.bounds)
        .reduce((a, b) => a.expandToInclude(b))
        .inflate(16);
    _selectionPolygon = [];
    _regionSelection = region;
    _selection.clear();
    final anchored = d.cardById(_inkGesture.anchor);
    if (anchored != null) {
      _selection.add(anchored.id);
      _detail.objectId = anchored.id;
      region = region.intersect(_sourceBounds(anchored));
      _detail.region = _normalizeRegion(region, _sourceBounds(anchored));
    } else {
      _detail.region = region;
    }
  }

  void _finishRegion(PointerEvent e) {
    if (_tool == StudyTool.region && _marquee != null) {
      _finishSelection(_world(e.localPosition));
    }
    if (_transform.selectionHandle != null) {
      _setRegionSelection(_selectionBounds!, _selectionPolygon, keepCrop: true);
      _transform.clearResize();
    }
    _marquee = null;
    _lasso.clear();
  }

  void _up(PointerEvent e) {
    if (!_contacts.owns(e.pointer)) return;
    if (e is PointerCancelEvent) {
      _cancelInteraction();
      return;
    }
    final d = document!, role = _contacts.role;
    final tap = _contacts.blankTapStart;
    if (tap != null && (e.position - tap).distance <= kTouchSlop) {
      _drawerKey.currentState?.dismiss();
    }
    if (_links.press != null) _endCardLink(e);
    if (_transformSession != null) _finishTransform();
    final cameraOnly =
        role == CanvasGesture.cameraPan ||
        role == CanvasGesture.cameraPinch ||
        role == CanvasGesture.guardedTouch;
    if (role == CanvasGesture.cameraPan) {
      _motion.endPan(
        d,
        e,
        reduceMotion: MediaQuery.disableAnimationsOf(context),
      );
    }
    final writing = _drawingPointer == e.pointer;
    if (writing) _commitInk(e, d);
    if (_erasing) {
      if (_eraserMode == 'lasso') d.eraseLasso(_eraserLasso);
      d.finishErase(cancel: false);
      _eraserLasso.clear();
      _eraserCursor = null;
    }
    if (_drawingPointer != null || _erasing) _clearInkInput();
    if (_contacts.lift(e, d.camera)) return;
    _finishRegion(e);
    _contacts.reset();
    _cursor.value++;
    if (role == CanvasGesture.objectDragging) return;
    if (!cameraOnly && !writing && role != CanvasGesture.contentReading) {
      _scene.value++;
      _update(() {});
    }
  }
}
