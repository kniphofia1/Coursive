import 'dart:math' as math;
import 'dart:ui';

import 'study_card.dart';
import 'study_content.dart';

/// Shared geometry for rendering, title hit testing and rotated corner grips.
class StudyCardTransform {
  StudyCardTransform(this.card);
  final StudyCard card;
  double get angle => card.rotation + card.quarterTurns * math.pi / 2;
  Size get layoutSize => card.contentRect.size / card.contentScale;
  Offset toWorld(Offset local) {
    final p = local * card.contentScale - card.contentRect.size.center(Offset.zero);
    return card.rect.center +
        Offset(p.dx * math.cos(angle) - p.dy * math.sin(angle), p.dx * math.sin(angle) + p.dy * math.cos(angle));
  }

  Offset toLocal(Offset world) {
    final p = world - card.rect.center;
    return (Offset(p.dx * math.cos(angle) + p.dy * math.sin(angle), -p.dx * math.sin(angle) + p.dy * math.cos(angle)) +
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
    (a, b) => (edgeCenter(a) - point).distanceSquared <= (edgeCenter(b) - point).distanceSquared ? a : b,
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
    return (height - card.contentRect.height).abs() > .5 ? height : card.expandedH;
  }

  /// Changes the local height while leaving the top edge in place.
  Rect withLayoutHeight(double height) {
    final worldHeight = math.max(24.0, height * card.contentScale);
    return Rect.fromCenter(
      center: toWorld(Offset(layoutSize.width / 2, worldHeight / card.contentScale / 2)),
      width: card.quarterTurns.isEven ? card.rect.width : worldHeight,
      height: card.quarterTurns.isEven ? worldHeight : card.rect.height,
    );
  }
}
