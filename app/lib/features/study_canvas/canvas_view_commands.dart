import 'package:flutter/material.dart';

import 'canvas_ports.dart';

class CanvasViewActions {
  CanvasViewActions(this.scope);
  final CanvasScope scope;
  ViewportBase get viewport => scope.viewport;
  bool visit(bool forward) {
    final d = scope.document!;
    final moved = viewport.motion.visit(
      d,
      forward: forward,
      reduceMotion: MediaQuery.disableAnimationsOf(scope.context),
      isCurrent: () => identical(d, scope.document),
    );
    if (moved) viewport.visibility.clearSearchHit();
    return moved;
  }

  bool fitSelection() {
    final r = scope.edits.boundsOfSelection() ?? scope.edits.regionSelection;
    if (r == null ||
        !r.isFinite ||
        scope.evidence.openArea(mayDismiss: false).isEmpty) {
      return false;
    }
    viewport.fitBounds(r);
    return true;
  }

  void actual() {
    final area = scope.evidence.openArea(mayDismiss: false);
    if (area.isEmpty) return;
    final center = area.center;
    viewport.flyTo(center - viewport.toWorld(center), 1);
  }
}
