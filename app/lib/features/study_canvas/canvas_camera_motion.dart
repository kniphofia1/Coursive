import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'canvas_dynamics.dart';
import 'study_document.dart';
import 'canvas_edge_scroll.dart';

/// The document holds the full precision input target for same-frame hit tests.
/// Only the frame callback publishes that target to the retained scene.
class CameraController {
  CameraController(this.vsync, this.publish);
  final TickerProvider vsync;
  final VoidCallback publish;
  final revision = ValueNotifier(0);
  final zoomPercent = ValueNotifier(100);

  // This display projection also needs seeding when a saved view is restored.
  void syncZoom(StudyDocument d) => zoomPercent.value = (d.zoom * 100).round();

  Size viewport = const Size(1000, 700);
  int? _frame;
  late final fly = AnimationController.unbounded(vsync: vsync)
    ..addListener(() => _flyStep?.call());
  void Function()? _flyStep;
  CameraFlight? _flight;
  final _trails = Expando<ViewTrail>();
  final _clock = Stopwatch()..start();
  ViewTrail _trail(StudyDocument d) => _trails[d] ??= ViewTrail();
  (StudyDocument, CameraView)? _visiting;

  // A contact is provisional until the last finger lifts. A palm takeover
  // or system cancel must keep both sides of the navigation trail intact.
  void finishGesture(StudyDocument d, CameraView origin) {
    if (d.zoom != origin.$2 || (d.camera - origin.$1).distanceSquared > 1e-16) {
      _trail(d).remember(origin);
    }
  }

  void _rememberWheel(StudyDocument d) =>
      _trail(d).remember((d.camera, d.zoom), continuous: _clock.elapsed);

  bool canVisit(StudyDocument d,bool forward) {
    final pending=_visiting;
    final current=pending!=null&&identical(pending.$1,d)?pending.$2:(d.camera,d.zoom);
    return _trail(d).canVisit(current,forward);
  }

  bool visit(
    StudyDocument d, {
    required bool forward,
    required bool reduceMotion,
    required bool Function() isCurrent,
  }) {
    if (!isCurrent()) return false;
    // A second navigation key can arrive before the first animation ticks.
    // Exchange whole stops, never a frame between two stops.
    final pending = _visiting;
    final current = pending != null && identical(pending.$1, d)
        ? pending.$2
        : (d.camera, d.zoom);
    final next = _trail(d).visit(current, forward: forward);
    if (next == null) return false;
    flyTo(
      d,
      next.$1,
      next.$2,
      reduceMotion: reduceMotion,
      isCurrent: isCurrent,
      record: false,
    );
    if (_flight != null) _visiting = (d, next);
    return true;
  }

  double? _wheelTarget;
  Offset? _wheelFocus;
  double _wheelDirection = 0;
  VelocityTracker? _velocity;
  Duration? _lastSample;
  void Function(Duration)? _glide;

  void queueFrame() {
    _frame ??= WidgetsBinding.instance.scheduleFrameCallback((time) {
      _frame = null;
      _glide?.call(time);
      final move = _edge;
      if (move != null) {
        final dt = _edgeTime == null
            ? 0.0
            : ((time - _edgeTime!).inMicroseconds / 1e6).clamp(0.0, .032);
        _edgeTime = time;
        if (move(dt)) {
          queueFrame();
        } else {
          stopEdge();
        }
      }
      publish();
    });
  }

  bool Function(double dt)? _edge;
  Duration? _edgeTime;
  void stopEdge() {
    _edge = null;
    _edgeTime = null;
  }

  void trackEdge(
    StudyDocument d,
    Offset local, {
    required bool Function() active,
    required VoidCallback reproject,
  }) {
    if (edgeVelocity(local, viewport) == Offset.zero) {
      stopEdge();
      return;
    }
    _edge = (dt) {
      if (!active()) return false;
      final speed = edgeVelocity(local, viewport);
      if (speed == Offset.zero) return false;
      if (dt > 0) {
        d.camera += speed * dt;
        reproject();
      }
      return true;
    };
    queueFrame();
  }

  void interrupt() {
    stopEdge();
    fly.stop();
    _visiting = null;
    _flight = null;
    _wheelFocus = null;
    _wheelTarget = null;
    _flyStep = null;
    _glide = null;
    _velocity = null;
    _lastSample = null;
  }

  void position(StudyDocument d, Offset camera) {
    if (!camera.isFinite) return;
    d.camera = camera;
    queueFrame();
  }

  void anchor(StudyDocument d, Offset world, Offset screen, double zoom) {
    if (!zoom.isFinite || !world.isFinite || !screen.isFinite) return;
    final scale = zoom.clamp(.05, 8.0);
    final at = screen - world * scale;
    if (!at.isFinite || (d.zoom == scale && at == d.camera)) return;
    d.zoom = scale;
    position(d, at);
  }

  void zoomBy(StudyDocument d, Offset screen, double factor) {
    if (!screen.isFinite || !factor.isFinite || factor <= 0) return;
    final target = (d.zoom * factor).clamp(.05, 8.0);
    if (target == d.zoom) return;
    interrupt();
    _trail(d).remember((d.camera, d.zoom));
    anchor(d, ViewportTransform.of(d).world(screen), screen, target);
  }

  // Wheel and PanZoom streams carry native momentum. Only a raw, one-finger
  // Android drag can seed a fling. A pinch, cancellation or pause clears it.
  void beginPan(PointerDownEvent e, TargetPlatform platform) {
    interrupt();
    if (e.kind != PointerDeviceKind.touch ||
        platform != TargetPlatform.android) {
      return;
    }
    _velocity = VelocityTracker.withKind(e.kind);
    sample(e);
  }

  void sample(PointerEvent e) {
    if (_velocity == null) return;
    _lastSample = e.timeStamp;
    _velocity!.addPosition(e.timeStamp, e.localPosition);
  }

  void endPan(StudyDocument d, PointerEvent e, {required bool reduceMotion}) {
    final tracker = _velocity, last = _lastSample;
    _velocity = null;
    _lastSample = null;
    if (tracker == null ||
        e is! PointerUpEvent ||
        reduceMotion ||
        last == null ||
        e.timeStamp - last > const Duration(milliseconds: 50)) {
      return;
    }
    final estimate = tracker.getVelocityEstimate();
    if (estimate == null ||
        estimate.duration.inMilliseconds < 30 ||
        estimate.offset.distance < 24) {
      return;
    }
    final velocity = estimate.pixelsPerSecond;
    if (!velocity.isFinite || velocity.distance < 420) return;
    final initial =
        velocity / velocity.distance * math.min(velocity.distance, 5000);
    final origin = d.camera;
    Duration? start;
    _glide = (time) {
      final seconds = (time - (start ??= time)).inMicroseconds / 1e6;
      final decay = math.exp(-6 * seconds);
      d.camera = origin + initial * ((1 - decay) / 6);
      if (initial.distance * decay > 10) {
        queueFrame();
      } else {
        _glide = null;
      }
    };
    queueFrame();
  }

  void wheel(
    StudyDocument d,
    Offset focus,
    Offset delta, {
    required bool windows,
    required bool zooming,
    required bool reduceMotion,
    required bool Function() isCurrent,
  }) {
    if (!delta.isFinite ||
        !focus.isFinite ||
        delta == Offset.zero ||
        (zooming && delta.dy == 0)) {
      return;
    }
    final steps = windows ? wheelSteps(delta) : 0.0;
    if (!zooming) {
      _rememberWheel(d);
      interrupt();
      position(d, d.camera - (steps == 0 ? delta : Offset(0, steps * 72)));
      return;
    }
    final world = ViewportTransform.of(d).world(focus);
    if (steps == 0) {
      final target = (d.zoom * math.exp((-delta.dy * .002).clamp(-6.0, 6.0)))
          .clamp(.05, 8.0);
      if (target == d.zoom) return;
      _rememberWheel(d);
      interrupt();
      anchor(d, world, focus, target);
      return;
    }
    final base = _wheelFocus == focus && _wheelDirection == steps.sign
        ? _wheelTarget ?? d.zoom
        : d.zoom;
    final target = (base * math.pow(1.14, -steps)).clamp(.05, 8.0);
    if (target == d.zoom) return;
    _rememberWheel(d);
    // Apply part of the step on dispatch. Only the remainder is animated.
    final first = math.exp(math.log(d.zoom) * .65 + math.log(target) * .35);
    interrupt();
    anchor(d, world, focus, first);
    flyTo(
      d,
      focus - world * target,
      target,
      focus: focus,
      record: false,
      reduceMotion: reduceMotion,
      isCurrent: isCurrent,
    );
    _wheelTarget = target;
    _wheelFocus = focus;
    _wheelDirection = steps.sign;
  }

  void flyTo(
    StudyDocument d,
    Offset camera,
    double zoom, {
    required bool reduceMotion,
    required bool Function() isCurrent,
    bool record = true,
    Offset? focus,
  }) {
    if (!camera.isFinite || !zoom.isFinite || zoom <= 0 || !isCurrent()) return;
    zoom = zoom.clamp(.05, 8.0);
    final centre = focus ?? viewport.center(Offset.zero);
    final previous = _flight;
    final time = fly.value;
    final carry = previous != null && previous.focus == centre;
    final path = CameraFlight(
      origin: (centre - d.camera) / d.zoom,
      target: (centre - camera) / zoom,
      zoom: d.zoom,
      targetZoom: zoom,
      focus: centre,
      frequency: focus == null ? 31 : 70,
      velocity: carry ? previous.velocity(time) : Offset.zero,
      logVelocity: carry ? previous.logVelocity(time) : 0,
    );
    interrupt();
    if (record && (camera != d.camera || zoom != d.zoom)) {
      _trail(d).remember((d.camera, d.zoom));
    }
    void land() {
      _visiting = null;
      _flight = null;
      _flyStep = null;
      d.zoom = zoom;
      position(d, camera);
    }

    if (reduceMotion || path.isDone(0)) return land();
    _flight = path;
    _flyStep = () {
      if (!isCurrent()) return interrupt();
      final t = fly.value;
      if (path.isDone(t)) return land();
      d.zoom = path.zoom(t);
      position(d, centre - path.world(t) * d.zoom);
    };
    fly.animateWith(path);
  }

  void dispose() {
    interrupt();
    fly.dispose();
    if (_frame case final frame?) {
      WidgetsBinding.instance.cancelFrameCallbackWithId(frame);
    }
    zoomPercent.dispose();
    revision.dispose();
  }
}

/// Immutable snapshot of camera translation and uniform scale for one frame.
class ViewportTransform {
  const ViewportTransform(this.camera, this.zoom) : assert(zoom > 0);
  factory ViewportTransform.of(DocumentModel model) =>
      ViewportTransform(model.camera, model.zoom);
  final Offset camera;
  final double zoom;
  Offset world(Offset screen) => (screen - camera) / zoom;
  Offset screen(Offset point) => camera + point * zoom;
  Rect visible(Size size) => world(Offset.zero) & (size / zoom);
  Matrix4 matrix(Offset origin) {
    final at = screen(origin);
    return Matrix4.identity()
      ..translateByDouble(at.dx, at.dy, 0, 1)
      ..scaleByDouble(zoom, zoom, 1, 1);
  }
}
