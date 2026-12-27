import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/stylus_contact.dart';

enum CanvasGesture {
  idle,
  guardedTouch,
  cameraPan,
  cameraPinch,
  objectDragging,
  objectTransform,
  marqueeSelecting,
  connectionDragging,
  contentReading,
  textEditing,
  inkDrawing,
  inkErasing,
}

enum ContactDecision { route, blocked, pinch }

/// Owns the camera contact sequence and its right to displace a nested reader.
/// Suppressed contacts never rejoin a stroke. Pen takeover commits navigation
/// but discards provisional object edits.
class CanvasGestureArbiter implements GestureArenaMember {
  CanvasGestureArbiter({required this.editing, this.onCommitView});
  final void Function((Offset, double) origin)? onCommitView;
  final bool Function() editing;
  final controlPointers = <int>{};
  final _pointers = <int, Offset>{};
  PointerDeviceKind? _device;
  bool get touching => _device == PointerDeviceKind.touch;
  Iterable<int> get pointerIds => _pointers.keys;
  Offset? positionOf(int id) => _pointers[id];
  final pinching = ValueNotifier(false);
  final _arenas = <int, GestureArenaEntry>{};

  CanvasGesture _role = CanvasGesture.idle;
  CanvasGesture get role => _role == CanvasGesture.idle && editing()
      ? CanvasGesture.textEditing
      : _role;
  Offset? _waiting;
  int? get drawingPointer =>
      role == CanvasGesture.inkDrawing ? _pointers.keys.firstOrNull : null;
  Timer? _guard;
  ({int pointer, Set<Axis> axes})? _surface;
  ({Offset origin, Set<Axis> axes})? _readerDrag;
  bool get canPanReader => _readerDrag != null;

  void readerAxes(PointerDownEvent event, Set<Axis> axes) {
    _surface = (pointer: event.pointer, axes: axes);
  }

  void beginReading(PointerDownEvent event, {required bool allowPan}) {
    final axes = _surface?.pointer == event.pointer ? _surface!.axes : const <Axis>{};
    _readerDrag = allowPan ? (origin: event.localPosition, axes: axes) : null;
    claim(CanvasGesture.contentReading);
  }

  bool get active => _pointers.isNotEmpty || _trackpad != null;
  bool owns(int id) => _pointers.containsKey(id) || _trackpad?.pointer == id;
  Offset? worldStart, last, blankTapStart;
  Offset? _panOffset;
  Offset get pan => _panOffset! + _pointers.values.single;
  bool _temporaryHand = false;
  bool _listeningForSpace = false;
  bool _releaseHand(KeyEvent e) {
    if (e is KeyUpEvent &&
        e.logicalKey == LogicalKeyboardKey.space &&
        _temporaryHand) {
      // Keep the camera where the user left it and discard the rest of this
      // mouse sequence. No tool change and no new stroke under a held button.
      reset();
    }
    return false;
  }

  void holdHand() {
    if (_temporaryHand || role != CanvasGesture.cameraPan) return;
    _temporaryHand = true;
    if (!_listeningForSpace) {
      HardwareKeyboard.instance.addHandler(_releaseHand);
      _listeningForSpace = true;
    }
  }

  void beginPan(Offset camera) {
    _panOffset = camera - _pointers.values.single;
    claim(CanvasGesture.cameraPan);
  }

  ({Offset world, double zoom, double span})? _pinch;
  (Offset, double)? initialView;
  VoidCallback? restoreSelection;
  (ScrollableState, double)? _scroll;

  /// Only a contact the size of a resting hand is a palm. Android reports
  /// the tool's diameter as its "radius" (MotionEvent.getToolMajor), so an
  /// ordinary fingertip there reads 50–80 logical pixels; iOS reports a true
  /// radius. `size` is normalised per device and says nothing on its own.
  static bool _large(PointerDownEvent e) {
    final span = defaultTargetPlatform == TargetPlatform.android ? e.radiusMajor : e.radiusMajor * 2;
    return span >= palmSpan;
  }

  /// About 24 mm: wider than a flattened thumb, narrower than a palm edge.
  static const palmSpan = 150.0;

  Offset? _hover, _liftedNib;
  void hover(PointerHoverEvent e) {
    if (!isPen(e) || isPenKind(_device)) return;
    // A tablet can report hover immediately after up. Do not convert the
    // short, local lift guard into an indefinite hover guard mid-drag.
    if (_guard != null && _liftedNib != null) return;
    _hover = e.localPosition;
    _protect();
  }

  /// Explicit tool selection ends post-pen cooldown for new contacts only.
  void toolSelected() {
    if (_hover != null || active) return;
    _guard?.cancel();
    _guard = null;
    _liftedNib = null;
  }

  void _protect({Offset? lifted}) {
    _liftedNib = lifted;
    _guard?.cancel();
    _guard = Timer(const Duration(milliseconds: 140), () {
      _guard = null;
      _hover = _liftedNib = null;
      // A fresh finger resting still through cooldown can now navigate.
      if (_waiting != null) {
        _waiting = null;
        beginPan(initialView!.$1);
      }
    });
  }

  void claimInk(PointerEvent e, CanvasGesture role) {
    // An explicit mouse brush competes with selectable text just like a pen.
    // Fingers still belong to the reader when the brush is selected.
    GestureBinding.instance.gestureArena
        .add(e.pointer, this)
        .resolve(GestureDisposition.accepted);
    claim(role);
  }

  void _capture(int pointer) {
    _arenas.remove(pointer)?.resolve(GestureDisposition.accepted);
  }

  @override
  void acceptGesture(int pointer) => _arenas.remove(pointer);
  @override
  void rejectGesture(int pointer) => _arenas.remove(pointer);

  ContactDecision begin(PointerDownEvent e, Offset camera, double zoom) {
    final finger = e.kind == PointerDeviceKind.touch;
    final id = e.pointer;
    final palm = finger && _large(e);
    // End the old sequence before enrolling the new finger in the arena.
    if (!palm && _trackpad != null) reset();
    if (finger) {
      _arenas[id] = GestureBinding.instance.gestureArena.add(id, this);
    }
    if (palm ||
        (_pointers.isNotEmpty &&
            (!finger || !touching || _pointers.length != 1))) {
      _capture(id);
      return ContactDecision.blocked;
    }
    _device = e.kind;
    if (isPen(e)) {
      _hover = _liftedNib = null;
      _guard?.cancel();
      _guard = null;
    }
    initialView ??= (camera, zoom);
    _pointers[id] = e.localPosition;
    if (!finger) return ContactDecision.route;
    if (_pointers.length == 2) {
      _capture(id);
      _capture(_pointers.keys.first);
      _waiting = null;
      _guard?.cancel();
      _guard = null;
      _readerDrag = null;
      _stopReader(rollback: false);
      _promote(camera, zoom);
      return ContactDecision.pinch;
    }
    // Only a nearby touch is provisional. Hover has a wider palm footprint.
    final nib = _hover ?? _liftedNib;
    if (_guard != null && nib != null &&
        (nib - e.localPosition).distance <= (_hover == null ? 120 : 360)) {
      _capture(id);
      _waiting = e.localPosition;
      claim(CanvasGesture.guardedTouch);
      return ContactDecision.blocked;
    }
    return ContactDecision.route;
  }

  ({int pointer, Offset world})? _trackpad;
  Offset _readerPan = Offset.zero;
  bool beginTrackpad(
    PointerPanZoomStartEvent e,
    Offset camera,
    double zoom, {
    required bool reading,
  }) {
    if (active) return false;
    initialView = (camera, zoom);
    _readerPan = Offset.zero;
    _trackpad = (pointer: e.pointer, world: (e.localPosition - camera) / zoom);
    // Compete with nested Scrollables at contact time. Otherwise they can
    // start a second drag and animate their overscroll during a camera pan.
    _arenas[e.pointer] = GestureBinding.instance.gestureArena.add(e.pointer, this);
    if (!reading) _capture(e.pointer);
    claim(reading ? CanvasGesture.contentReading : CanvasGesture.cameraPan);
    return true;
  }

  // A refused or superseded sequence can still deliver updates and an end.
  (Offset, Offset, double)? updateTrackpad(PointerPanZoomUpdateEvent e) {
    final pad = _trackpad;
    if (pad == null || pad.pointer != e.pointer) return null;
    if (e.scale != 1 && role != CanvasGesture.cameraPinch) {
      _capture(e.pointer);
      _stopReader(rollback: false);
      claim(CanvasGesture.cameraPinch);
    }
    if (role == CanvasGesture.contentReading) {
      // A pinch can start after the reader has consumed part of this pan.
      _readerPan = e.pan;
      return null;
    }
    return (
      pad.world,
      e.localPosition + e.pan - _readerPan,
      initialView!.$2 * e.scale,
    );
  }

  void endTrackpad(PointerPanZoomEndEvent e) {
    if (_trackpad?.pointer == e.pointer) reset();
  }

  void _promote(Offset camera, double zoom) {
    final a = _pointers.values.first, b = _pointers.values.last;
    _pinch = (
      world: ((a + b) / 2 - camera) / zoom,
      zoom: zoom,
      span: (a - b).distance,
    );
    _panOffset = blankTapStart = null;
    claim(CanvasGesture.cameraPinch);
  }

  void claim(CanvasGesture role) {
    _role = role;
    pinching.value = role == CanvasGesture.cameraPinch;
  }

  bool move(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return false;
    _pointers[e.pointer] = e.localPosition;
    if (_waiting != null) {
      final start = _waiting!;
      if ((e.localPosition - start).distance <= kTouchSlop) return false;
      _waiting = null;
      if (_hover != null) return false;
      _guard?.cancel();
      _guard = null;
      _panOffset = initialView!.$1 - start;
      claim(CanvasGesture.cameraPan);
    }
    if (_role == CanvasGesture.guardedTouch) return false;
    if (_role == CanvasGesture.contentReading && _readerDrag != null) {
      final drag = _readerDrag!;
      final delta = e.localPosition - drag.origin;
      if (delta.distance < 6) return false;
      _readerDrag = null;
      final axis = delta.dx.abs() > delta.dy.abs() ? Axis.horizontal : Axis.vertical;
      if (!drag.axes.contains(axis)) {
        _capture(e.pointer);
        _stopReader(rollback: true);
        _panOffset = initialView!.$1 - drag.origin;
        claim(CanvasGesture.cameraPan);
      }
    }
    return true;
  }

  (Offset, Offset, double) get pinch {
    final a = _pointers.values.first, b = _pointers.values.last;
    final start = _pinch!;
    final center = (a + b) / 2, span = (a - b).distance;
    // Each finger can drift by one slop radius. Keep panning until the
    // first sample outside both radii can serve as the scale denominator.
    const minSpan = 2 * kScaleSlop;
    if (start.span < minSpan) {
      if (span >= minSpan) {
        _pinch = (world: start.world, zoom: start.zoom, span: span);
      }
      return (start.world, center, start.zoom);
    }
    return (start.world, center, start.zoom * span / start.span);
  }

  bool observeScroll(ScrollStartNotification event) {
    final context = event.context;
    if (role == CanvasGesture.contentReading &&
        context != null &&
        _scroll == null) {
      final scrollable = Scrollable.maybeOf(context);
      if (scrollable != null) _scroll = (scrollable, event.metrics.pixels);
    }
    return false;
  }

  void _stopReader({required bool rollback}) {
    // Promotion freezes the reader. Its origin survives until the last
    // finger lifts, so cancellation can still undo the entire sequence.
    final view = _scroll;
    if (view == null || !view.$1.mounted) return;
    final pos = view.$1.position;
    // Ends an already accepted ScrollDragController, including its ballistic.
    pos.jumpTo(rollback ? view.$2 : pos.pixels);
  }

  /// Returns true when the remaining finger has inherited the camera.
  bool lift(PointerEvent e, Offset camera) {
    if (_pointers.remove(e.pointer) == null) return false;
    if (isPenKind(_device)) _protect(lifted: e.localPosition);
    if (_pointers.isEmpty) _device = null;
    _arenas.remove(e.pointer)?.resolve(GestureDisposition.rejected);
    _readerDrag = null;
    if (_role != CanvasGesture.cameraPinch || _pointers.length != 1) {
      return false;
    }
    _pinch = null;
    beginPan(camera);
    return true;
  }

  void reset({bool rollback = false}) {
    _temporaryHand = false;
    if (rollback || _pointers.isNotEmpty) _stopReader(rollback: rollback);
    if (rollback) {
      restoreSelection?.call();
    } else if (_role == CanvasGesture.cameraPan ||
        _role == CanvasGesture.cameraPinch) {
      if (initialView case final origin?) onCommitView?.call(origin);
    }
    for (final pointer in _arenas.keys.toList()) {
      _capture(pointer);
    }
    _scroll = null;
    restoreSelection = null;
    _trackpad = null;
    initialView = null;
    if (isPenKind(_device)) _protect(lifted: _pointers.values.firstOrNull);
    _device = null;
    _waiting = null;
    _readerDrag = null;
    _pointers.clear();
    _panOffset = worldStart = last = blankTapStart = null;
    _pinch = null;
    claim(CanvasGesture.idle);
  }

  void dispose() {
    if (_listeningForSpace) HardwareKeyboard.instance.removeHandler(_releaseHand);
    initialView = null;
    reset();
    _guard?.cancel();
    pinching.dispose();
  }
}
