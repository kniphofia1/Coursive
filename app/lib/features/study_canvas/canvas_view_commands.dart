import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'canvas_ports.dart';

/// Called after the canvas has excluded text fields, material focus and
/// active gestures. Brackets without Command leave citation navigation intact.
bool canvasShortcut(
  CanvasScope scope,
  LogicalKeyboardKey key,
  HardwareKeyboard keys,
) {
  if (keys.isAltPressed || scope.edits.textCard != null) return false;
  final modified = keys.isControlPressed || keys.isMetaPressed;
  final shift = keys.isShiftPressed;
  if (modified) return false;
  final actions = CanvasViewActions(scope);
  if (shift && key == LogicalKeyboardKey.digit1) {
    scope.viewport.fit();
  } else if (!shift && key == LogicalKeyboardKey.keyF ||
      shift && key == LogicalKeyboardKey.digit2) {
    return actions.fitSelection();
  } else if (!shift &&
      (key == LogicalKeyboardKey.digit0 || key == LogicalKeyboardKey.numpad0)) {
    actions.actual();
  } else if (!shift &&
      (key == LogicalKeyboardKey.bracketLeft ||
          key == LogicalKeyboardKey.bracketRight)) {
    return actions.visit(key == LogicalKeyboardKey.bracketRight);
  } else {
    return false;
  }
  return true;
}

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
