import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Matrix4, MatrixUtils;

import 'study_document.dart';
import 'study_history.dart' show captureTransform;

double studyAngle(double radians) =>
    math.atan2(math.sin(radians), math.cos(radians));

/// Hysteresis is measured against the unsnapped pointer angle, never the preview.
class StudyAngleSnap {
  double? locked;
  double update(double angle, {bool enabled = true}) {
    if (!enabled) {
      locked = null;
      return angle;
    }
    if (locked != null && (angle - locked!).abs() <= 7 * math.pi / 180) {
      return locked!;
    }
    final nearest = (angle / (math.pi / 4)).round() * math.pi / 4;
    locked = (angle - nearest).abs() <= 4 * math.pi / 180 ? nearest : null;
    return locked ?? angle;
  }
}

/// Shared geometry for rendering, title hit testing and rotated corner grips.
class StudyCardTransform {
  StudyCardTransform(this.card);
  final StudyCard card;
  double get angle => card.rotation + card.quarterTurns * math.pi / 2;
  Size get layoutSize => card.contentRect.size / card.contentScale;
  Offset toWorld(Offset local) {
    final p =
        local * card.contentScale - card.contentRect.size.center(Offset.zero);
    return card.rect.center +
        Offset(
          p.dx * math.cos(angle) - p.dy * math.sin(angle),
          p.dx * math.sin(angle) + p.dy * math.cos(angle),
        );
  }

  Offset toLocal(Offset world) {
    final p = world - card.rect.center;
    return (Offset(
              p.dx * math.cos(angle) + p.dy * math.sin(angle),
              -p.dx * math.sin(angle) + p.dy * math.cos(angle),
            ) +
            card.contentRect.size.center(Offset.zero)) /
        card.contentScale;
  }

  List<Offset> get corners => [
    toWorld(Offset.zero),
    toWorld(Offset(layoutSize.width, 0)),
    toWorld(Offset(layoutSize.width, layoutSize.height)),
    toWorld(Offset(0, layoutSize.height)),
  ];

  StudyCardEdge nearestEdge(Offset point) => StudyCardEdge.values.reduce(
    (a, b) =>
        (edgeCenter(a) - point).distanceSquared <=
            (edgeCenter(b) - point).distanceSquared
        ? a
        : b,
  );

  Offset edgeCenter(StudyCardEdge edge) {
    final size = layoutSize;
    return toWorld(switch (edge) {
      StudyCardEdge.top => Offset(size.width / 2, 0),
      StudyCardEdge.right => Offset(size.width, size.height / 2),
      StudyCardEdge.bottom => Offset(size.width / 2, size.height),
      StudyCardEdge.left => Offset(0, size.height / 2),
    });
  }

  /// Only an explicit change to an open aside's local height overrides auto-fit.
  double expandedHeightForFrame(Rect frame) {
    if (!card.derivedAsideCard || card.collapsed) return card.expandedH;
    final height = card.quarterTurns.isEven ? frame.height : frame.width;
    return (height - card.contentRect.height).abs() > .5
        ? height
        : card.expandedH;
  }

  /// Changes the local height while leaving the top edge in place.
  Rect withLayoutHeight(double height) {
    final worldHeight = math.max(24.0, height * card.contentScale);
    return Rect.fromCenter(
      center: toWorld(
        Offset(layoutSize.width / 2, worldHeight / card.contentScale / 2),
      ),
      width: card.quarterTurns.isEven ? card.rect.width : worldHeight,
      height: card.quarterTurns.isEven ? worldHeight : card.rect.height,
    );
  }
}

Set<String> sectionGraph(StudyDocument d,Set<String> ids) {
  if(!d.hasSections || !ids.any((id)=>d.cardById(id)?.isSection==true))return ids;
  return {...ids,for(final c in d.cards)if(ids.contains(c.sectionId))c.id};
}

/// Selected geometry is previewed from one snapshot. No edit or history entry
/// is published until commit; PDF-native annotations are not part of this data.
class StudyTransformSession extends ChangeNotifier {
  factory StudyTransformSession(StudyDocument document, Set<String> cards, Set<String> ink,
      {required Offset pivot, bool nudge=false}) {
    final group=sectionGraph(document,cards);
    return StudyTransformSession._(document,group,ink,pivot:pivot,nudge:nudge);
  }
  StudyTransformSession._(
    this.document,
    Set<String> cards,
    Set<String> ink, {
    required this.pivot,
    this.nudge = false,
  }) : singleCard = cards.length == 1 && ink.isEmpty,
       originals = [
         for (final c in document.cardsById(cards)) captureTransform(c),
       ],
       originalInk = document.selectedInk(cards, ink) {
    allowed = document.canRotateSelection(cards, ink);
  }
  final bool singleCard, nudge;
  final StudyDocument document;
  final List<StudyCard> originals;
  final List<StudyStroke> originalInk;

  final Offset pivot;
  late final bool allowed;
  late final cardIds = originals.map((c) => c.id).toSet();
  late final strokeIds = originalInk.map((e) => e.id).toSet();
  late final links = document.connectionsFor(cardIds).toList();
  late final edgeIds = links.map((link) => link.id).toSet();
  late final derived = {
    for (final child in document.derivedCards)
      if (cardIds.contains(child.id) ||
          child.sources.any(
            (a) =>
                cardIds.contains(a.objectId) ||
                a.strokeIds.any(strokeIds.contains),
          ))
        child.id,
  };
  double _scale = 1, _angle = 0;
  Offset _translation = Offset.zero;
  Offset get translation => _translation;
  final _matrix = Matrix4.identity();
  bool get _translationOnly =>
      _resizedFrame == null && _scale == 1 && _angle == 0;
  Offset project(Offset p) => MatrixUtils.transformPoint(_matrix, p);

  // An independent corner resize changes the frame while retaining ink
  // relative to the top left. Other operations share one world transform.
  Matrix4 localMatrix(Offset origin, {bool card = false}) {
    final result = Matrix4.translationValues(-origin.dx, -origin.dy, 0);
    final frame = _resizedFrame;
    if (card && frame != null) {
      final old = originals.single;
      result
        ..translateByDouble(frame.center.dx, frame.center.dy, 0, 1)
        ..rotateZ(old.rotation)
        ..scaleByDouble(
          frame.width / old.rect.width,
          frame.height / old.rect.height,
          1,
          1,
        )
        ..rotateZ(-old.rotation)
        ..translateByDouble(-old.rect.center.dx, -old.rect.center.dy, 0, 1);
    } else {
      result.multiply(_matrix);
    }
    return result..translateByDouble(origin.dx, origin.dy, 0, 1);
  }

  Rect? _resizedFrame;
  bool _closed = false;
  bool get changed =>
      (_resizedFrame != null && _resizedFrame != originals.single.rect) ||
      (_scale - 1).abs() > 1e-9 ||
      studyAngle(_angle).abs() > 1e-9 ||
      _translation.distance > 1e-9;

  late final _limits = _scaleLimits();
  double limitScale(double value) => value.clamp(_limits.$1, _limits.$2);

  (double, double) _scaleLimits() {
    var lo = .05, hi = 20.0;
    for (final c in originals) {
      lo = math.max(lo, math.max(24 / c.rect.width, 24 / c.rect.height));
      lo = math.max(lo, .05 / c.contentScale);
      hi = math.min(
        hi,
        math.min(100000 / c.rect.width, 100000 / c.rect.height),
      );
      hi = math.min(hi, 20 / c.contentScale);
      if (c.expandedH > 0) hi = math.min(hi, 100000 / c.expandedH);
      if (c.collapsed && c.unfoldedLayoutWidth != null) {
        final savedWidth = c.unfoldedLayoutWidth! * c.contentScale;
        lo = math.max(lo, 24 / savedWidth);
        hi = math.min(hi, 100000 / savedWidth);
      }
    }
    // Pick one feasible scale for the group so annotations stay registered.
    for (final stroke in originalInk) {
      lo = math.max(lo, stroke.minScale);
      hi = math.min(hi, stroke.maxScale);
    }
    return (math.min(lo, 1.0), math.max(hi, 1.0));
  }

  bool get resizesSingleCard => singleCard && originals.length == 1;

  void previewCorner(
    int corner,
    Offset delta, {
    bool centered = false,
    Size Function(Size raw, Size minimum)? resolve,
  }) {
    if (!delta.dx.isFinite || !delta.dy.isFinite) return;
    if (!resizesSingleCard) {
      throw StateError('Free resize requires one card');
    }
    final old = originals.single;
    final t = StudyCardTransform(old);
    final local =
        (t.toLocal(old.rect.center + delta) - t.toLocal(old.rect.center)) *
        old.contentScale;
    final dx = corner == 0 || corner == 3 ? -1.0 : 1.0;
    final dy = corner < 2 ? -1.0 : 1.0;
    final size = old.contentRect.size;
    final minimum = Size(
      math.max(24.0, math.min(size.width, 240 * old.contentScale)),
      math.max(24.0, math.min(size.height, 120 * old.contentScale)),
    );
    final raw = Size(
      (size.width + dx * local.dx * (centered ? 2 : 1)).clamp(
        minimum.width,
        100000.0,
      ),
      (size.height + dy * local.dy * (centered ? 2 : 1)).clamp(
        minimum.height,
        100000.0,
      ),
    );
    final resolved = resolve?.call(raw, minimum) ?? raw;
    final w = resolved.width, h = resolved.height;
    final dw = w - size.width, dh = h - size.height;
    Offset offset(double x, double y) => Offset(
      x * math.cos(t.angle) - y * math.sin(t.angle),
      x * math.sin(t.angle) + y * math.cos(t.angle),
    );
    final frame = Rect.fromCenter(
      center: centered
          ? old.rect.center
          : old.rect.center + offset(dx * dw / 2, dy * dh / 2),
      width: old.quarterTurns.isEven ? w : h,
      height: old.quarterTurns.isEven ? h : w,
    );
    // Canvas ink keeps its geometry relative to the card's top-left.
    _preview(
      resizedFrame: frame,
      translation: centered
          ? offset(-dw / 2, -dh / 2)
          : offset(dx < 0 ? -dw : 0, dy < 0 ? -dh : 0),
    );
  }

  void preview({
    double scale = 1,
    double angle = 0,
    Offset translation = Offset.zero,
  }) => _preview(scale: scale, angle: angle, translation: translation);

  void _preview({
    double scale = 1,
    double angle = 0,
    Offset translation = Offset.zero,
    Rect? resizedFrame,
  }) {
    if (_closed ||
        !allowed ||
        !scale.isFinite ||
        !angle.isFinite ||
        !translation.dx.isFinite ||
        !translation.dy.isFinite) {
      return;
    }
    _resizedFrame = resizedFrame;
    _scale = scale == 1 ? 1 : limitScale(scale);
    _angle = angle;
    _translation = translation;
    _matrix.setIdentity();
    if (_scale == 1 && angle == 0) {
      _matrix.setTranslationRaw(translation.dx, translation.dy, 0);
    } else {
      _matrix
        ..setTranslationRaw(
          pivot.dx + translation.dx,
          pivot.dy + translation.dy,
          0,
        )
        ..rotateZ(angle)
        ..scaleByDouble(_scale, _scale, 1, 1)
        ..translateByDouble(-pivot.dx, -pivot.dy, 0, 1);
    }
    notifyListeners();
  }

  Rect inkBounds(StudyStroke stroke) => strokeIds.contains(stroke.id)
      ? MatrixUtils.transformRect(_matrix, stroke.bounds)
      : stroke.bounds;

  StudyCard projectedCard(StudyCard old) {
    final frame = _translationOnly
        ? old.rect.shift(_translation)
        : _resizedFrame ??
              Rect.fromCenter(
                center: project(old.rect.center),
                width: old.rect.width * _scale,
                height: old.rect.height * _scale,
              );
    return StudyCard(
      id: old.id,
      type: old.type,
      layer: old.layer,
      rect: frame,
      rotation: _angle == 0 ? old.rotation : studyAngle(old.rotation + _angle),
      quarterTurns: old.quarterTurns,
      contentScale: (old.contentScale * _scale).clamp(.05, 20.0),
      expandedH: _resizedFrame == null
          ? (old.expandedH * _scale).clamp(0.0, 100000.0)
          : StudyCardTransform(old).expandedHeightForFrame(frame),
    );
  }

  StudyStroke projectedStroke(StudyStroke old) =>
      old.withPoints(old.mappedPoints(project), width: old.scaledWidth(_scale));

  bool commit() {
    if (_closed) return false;
    _closed = true;
    if (!allowed ||
        !changed ||
        originalInk.any((e) => !identical(document.strokeById(e.id), e))) {
      return false;
    }
    var resolved = false;
    for (var i = 0; i < originals.length; i++) {
      final old = originals[i];
      final current = document.cardById(old.id);
      if (current == null || current.positionLocked) return false;
      // A paste can finish between press and release. Move the imported
      // frame and undo to its native size, never to the progress indicator.
      if (current.generation != old.generation &&
          (old.generation == 'import-pending' ||
              old.generation == 'audio-recording')) {
        originals[i] = captureTransform(current);
        resolved = true;
      }
    }
    if (resolved && _scale != 1) {
      final (min, max) = _scaleLimits();
      if (_scale < min || _scale > max) return false;
    }
    document.checkpointTransform(originals, originalInk, nudge: nudge);
    for (final old in originals) {
      final card = document.cardById(old.id)!;
      if (card.derivedAsideCard) card.settledPlacement = true;
      if (_translationOnly) {
        // Shift the four edges directly. Rebuilding from center/size can
        // change a fractional frame and trigger extra spatial updates.
        card.rect = old.rect.shift(_translation);
        continue;
      }
      final next = projectedCard(old);
      card.rect = next.rect;
      card.contentScale = next.contentScale;
      card.rotation = next.rotation;
      card.expandedH = next.expandedH;
    }
    for (final old in originalInk) {
      document.strokes[document.strokeSlot(old.id)] = projectedStroke(old);
    }
    if (originals.any((c) => (c.contentScale * _scale - 1).abs() > 1e-9)) {
      document.formatVersion = math.max(document.formatVersion, 7);
    } else if (_angle != 0 && originals.isNotEmpty) {
      document.formatVersion = math.max(document.formatVersion, 6);
    }
    document.changed();
    return true;
  }

  void cancel() => _closed = true;
}
