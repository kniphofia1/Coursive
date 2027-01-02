import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/glass.dart';
import '../../../theme/tokens.dart';
import '../../../widgets/ui_fabric/fabric_chrome.dart';
import '../camera/canvas_snap.dart';
import '../model/study_card.dart';
import '../model/study_document.dart';
import '../model/study_geometry.dart';
import '../readers/reference_picker.dart';
import '../scope/canvas_config.dart';
import '../scope/canvas_ports.dart';
import '../scope/canvas_tool_widgets.dart';
import '../scope/canvas_toolbar_layout.dart';
import 'canvas_actions.dart';
import 'canvas_commands.dart';

/// A shortcut to the same decision as the canvas history dialog. The
/// selected card can change while a pointer is down on the bar.
class BatchUndoPill extends StatelessWidget {
  const BatchUndoPill(this.scope, this.task, {super.key});

  final CanvasScope scope;
  final String task;
  static const width = Space.huge + Space.xxxl;

  @override
  Widget build(BuildContext context) => CanvasAppear(
    child: SizedBox(
      key: const ValueKey('study-undo-batch'),
      width: width,
      child: TextButton(
        style: actionBarButtonStyle(context, color: scope.chrome.accent),
        onPressed: () {
          if (scope.desk.selectedBatch == task) unawaited(scope.desk.decideDesk(task, 'undone'));
        },
        child: DecoratedBox(
          decoration: BoxDecoration(color: scope.chrome.accentWash, borderRadius: Corners.all(Corners.full)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.undo_rounded, size: Space.lg),
                  const SizedBox(width: Space.xs),
                  Text(
                    l10n.deskUndoBatch,
                    style: Theme.of(context).textTheme.labelSmall?.copyWith(color: scope.chrome.accent),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

List<Widget> primaryCanvasActions(CanvasScope scope, {StudyCard? directCard, double reserved = 0}) {
  final r = canvasActions(scope);
  final expected = r.selection;
  final refCard = directCard ?? (expected.single ? r.document.cardById(expected.ids.single) : null);
  final showRef = refCard != null && !refCard.derivedAsideCard && !refCard.isSection && scope.edits.textCard == null;
  final ms = scope.media.localVideoTimes[refCard?.id] ?? (refCard?.type == 'lecture' ? scope.widget.playheadMs : 0);
  final width = scope.viewport.size.width - Space.xl - reserved - (showRef ? 44 : 0);
  final items = CanvasActionRegistry.primary(r.actions, width);
  return [
    for (final action in items)
      if (action.id == 'canvas/snapshot')
        scope.transfer.snapshotDragHandle()
      else
        CanvasBarAction(
          key: ValueKey(action.id.replaceFirst('canvas/', 'canvas-')),
          icon: action.icon,
          label: action.id == 'canvas/ask' ? l10n.studyAskAI : null,
          tooltip: action.label,
          color: action.id == 'canvas/delete' ? scope.chrome.danger : null,
          onPressed: () {
            if (!identical(scope.document, r.document) ||
                expected.tool != scope.tools.activeTool ||
                expected.region != scope.edits.regionSelection ||
                !setEquals(expected.ids, scope.edits.selection) ||
                !setEquals(expected.strokes, scope.edits.detail.strokeIds)) {
              if (scope.mounted) scope.toast(l10n.studySelectionChanged);
              return;
            }
            unawaited(canvasActions(scope).execute(action.id));
          },
        ),
    if (showRef) ReferenceHandle(cardLink(scope.widget.canvasId, refCard, region: expected.region, ms: ms)),
    Builder(
      builder: (anchor) {
        void more() => openCanvasMenu(scope, anchor: anchor);
        return GestureDetector(
          onLongPress: more,
          child: IconButton(
            key: ValueKey(directCard == null ? 'study-selection-actions' : 'study-card-selection-more'),
            tooltip: l10n.studySelectionMore,
            style: actionBarButtonStyle(anchor),
            onPressed: more,
            icon: const Icon(Icons.more_horiz, size: 16),
          ),
        );
      },
    ),
  ];
}

void selectCanvasCard(CanvasScope scope, StudyCard card) {
  final e = scope.edits;
  e.resetSelection();
  e.selection.add(card.id);
  e.refreshSelection();
}

Future<void> openCanvasMenu(CanvasScope scope, {BuildContext? anchor, Offset? at, StudyCard? card}) async {
  final e = scope.edits;
  if (card != null && !e.selection.contains(card.id)) {
    selectCanvasCard(scope, card);
  }
  final registry = canvasActions(scope);
  final groups = CanvasActionRegistry.menu(registry.actions);
  final original =
      card ?? (registry.selection.single ? registry.document.cardById(registry.selection.ids.single) : null);
  final labels = [l10n.canvasEdit, l10n.canvasOrganize, l10n.canvasLearn, l10n.canvasExtra];
  final overlay = Overlay.of(scope.context).context.findRenderObject()! as RenderBox;
  final box = anchor?.findRenderObject() as RenderBox?;
  final position = overlay.globalToLocal(at ?? box!.localToGlobal(Offset(0, box.size.height)));
  final choice = await showMenu<String>(
    context: scope.context,
    color: canvasMenuFill(scope.context),
    shape: canvasMenuShape(scope.context),
    elevation: 0,
    clipBehavior: canvasOverlayClip,
    constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
    position: RelativeRect.fromRect(position & Size.zero, Offset.zero & overlay.size),
    items: [
      // Opening another application requires a direct choice in the local menu.
      if (original != null && original.officeSource)
        PopupMenuItem<String>(
          height: CanvasToolbarLayout.hitSize,
          onTap: () => scope.transfer.openOffice(original),
          child: Row(
            children: [
              const Icon(Icons.open_in_new, size: 16),
              const SizedBox(width: Space.md),
              Expanded(child: Text(l10n.coursewareOpenOriginal)),
            ],
          ),
        ),
      for (final group in groups.entries) ...[
        PopupMenuItem<String>(
          enabled: false,
          height: Space.xl,
          child: Text(labels[group.key.index], style: Theme.of(scope.context).textTheme.labelSmall),
        ),
        for (final a in group.value) canvasMenuItem(scope.context, a),
      ],
      if (registry.actions.where((a) => a.extension).length > 4)
        PopupMenuItem<String>(value: 'canvas/plugins', child: Text(l10n.canvasPluginMore)),
    ],
  );
  if (choice != null) await registry.execute(choice);
}

// Popup routes do not perform a backdrop blur. Pre-composite the glass tint
// so text on the paper cannot bleed through a menu.
Color canvasMenuFill(BuildContext context) =>
    Color.alphaBlend(GlassSurface.fillOf(context, depth: GlassDepth.float), Theme.of(context).colorScheme.surface);

ShapeBorder canvasMenuShape(BuildContext context) =>
    canvasShape(Corners.lg, side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant));

/// Context and overflow menus use the same shortcut and availability labels.
PopupMenuItem<String> canvasMenuItem(BuildContext context, CanvasAction action, {Key? key}) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final enabled = action.enabled;
  final reason = enabled ? null : action.disabled ?? l10n.commonDisabled;
  final foreground = !enabled
      ? cs.onSurfaceVariant
      : action.id == 'canvas/delete'
      ? cs.error
      : cs.onSurface;
  final mac = theme.platform == TargetPlatform.macOS || theme.platform == TargetPlatform.iOS;
  final shortcut = mac ? action.shortcut : action.shortcut.replaceAll('⌘', 'Ctrl+');
  return PopupMenuItem<String>(
    value: action.id,
    key: key,
    enabled: enabled,
    height: CanvasToolbarLayout.hitSize,
    child: Row(
      children: [
        Icon(action.icon, size: 16, color: foreground),
        const SizedBox(width: Space.md),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(action.label, style: theme.textTheme.bodyMedium?.copyWith(color: foreground)),
              if (reason != null) Text(reason, style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            ],
          ),
        ),
        if (shortcut.isNotEmpty) ...[
          const SizedBox(width: Space.sm),
          DecoratedBox(
            decoration: fabricSurface(context, radius: Corners.xs),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
              child: Text(
                shortcut,
                style: fabricFigures(theme.textTheme.labelSmall!.copyWith(color: cs.onSurfaceVariant)),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

mixin StudySelectionOverlay on EditingBase {
  bool get _showSelectionControls =>
      selectionTransform.transformSession == null &&
      !selectionDragging &&
      (selectionReady ||
          ((canvasScope.tools.activeTool == StudyTool.select || canvasScope.tools.activeTool == StudyTool.region) &&
              wholeCardSelected));

  @override
  void measureSelectionControls() {
    if (selectionMeasurePending || !_showSelectionControls) return;
    selectionMeasurePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      selectionMeasurePending = false;
      if (!mounted || !_showSelectionControls) return;
      final surface = canvasScope.input.inputSurface.currentContext?.findRenderObject() as RenderBox?;
      if (surface == null || !surface.hasSize) return;
      final obstacles = <Rect>[];
      for (final key in [canvasScope.bars.dockKey, canvasScope.bars.zoomKey, canvasScope.bars.shelfKey]) {
        final box = key.currentContext?.findRenderObject() as RenderBox?;
        if (box != null && box.hasSize && box.attached) {
          obstacles.add(surface.globalToLocal(box.localToGlobal(Offset.zero)) & box.size);
        }
      }
      if (!listEquals(obstacles, selectionObstacles)) {
        selectionObstacles = obstacles;
        if (selectionReady) {
          refreshSelection();
        } else {
          selectionTransform.controls.value++;
        }
      }
    });
  }

  Rect? get _selectionMenuAnchor {
    final crop = selectionBounds;
    if (crop == null) return null;
    final ink = document!.linkedInkBounds(detail.strokeIds);
    var anchor = crop;
    if (regionCanTransform && (groupTransform || singleFrameCard != null)) {
      anchor = Rect.fromLTRB(crop.left, crop.top - 54 / document!.zoom, crop.right, crop.bottom);
    }
    return ink == null ? anchor : anchor.expandToInclude(ink);
  }

  @override
  Rect? selectionMenuRect() {
    final r = _selectionMenuAnchor;
    if (r == null) return null;
    final d = document!;
    final viewport = Rect.fromLTRB(
      12,
      canvasScope.bars.topBarsBottom + 12,
      math.max(12, canvasScope.viewport.size.width - 12),
      math.max(canvasScope.bars.topBarsBottom + 12, canvasScope.viewport.size.height - 12),
    );
    final size = Size(math.min(_actionBarWidth(primaryCanvasActions(canvasScope).length), viewport.width), _actionSize);
    final position = studyFloatingPosition(
      Rect.fromPoints(r.topLeft * d.zoom + d.camera, r.bottomRight * d.zoom + d.camera),
      viewport,
      selectionObstacles,
      size,
    );
    return position == null ? null : position & size;
  }

  @override
  Widget selectionToolbar({bool docked = false}) {
    if (canvasScope.tools.activeTool != StudyTool.region ||
        !selectionReady ||
        selectionBounds == null ||
        (selectionDragging || selectionTransform.transformSession != null)) {
      return const SizedBox.shrink();
    }
    final r = _selectionMenuAnchor!;
    return AnimatedBuilder(
      animation: canvasScope.viewport.cameraRevision,
      builder: (context, _) {
        final d = document!;
        final anchor = Rect.fromPoints(r.topLeft * d.zoom + d.camera, r.bottomRight * d.zoom + d.camera);
        final child = CanvasAppear(key: selectionMenuKey, child: selectionBar());
        // No room beside the selection: the bar waits below the canvas.
        if (docked) return Center(child: child);
        return Positioned.fill(
          child: CustomSingleChildLayout(
            delegate: CanvasFloatingLayout(anchor, canvasScope.bars.topBarsBottom, selectionObstacles),
            child: child,
          ),
        );
      },
    );
  }

  static const _actionSize = 44.0;
  static const _firstActionWidth = 58.0;
  double _actionBarWidth(int count) => (count - 1) * _actionSize + _firstActionWidth;

  @override
  Widget selectionBar({StudyCard? directCard}) {
    final task = directCard == null ? null : canvasScope.desk.selectedBatch;
    final reserved = task == null ? 0.0 : BatchUndoPill.width;
    final actions = primaryCanvasActions(canvasScope, directCard: directCard, reserved: reserved);
    return SizedBox(
      key: ValueKey(directCard == null ? 'study-selection-bar' : 'study-card-selection-bar'),
      height: _actionSize,
      width: math.min(
        _actionBarWidth(actions.length) + reserved,
        math.max(0, canvasScope.viewport.size.width - Space.xl),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            height: Space.xxl,
            width: double.infinity,
            child: const GlassSurface(depth: GlassDepth.float, radius: Corners.full, child: SizedBox.expand()),
          ),
          Material(
            type: MaterialType.transparency,
            child: FabricSideScroll(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (task != null) BatchUndoPill(canvasScope, task),
                  for (final (i, action) in actions.indexed)
                    SizedBox(width: i == 0 ? _firstActionWidth : _actionSize, height: _actionSize, child: action),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

ButtonStyle actionBarButtonStyle(BuildContext context, {Color? color}) =>
    canvasToolFeedback(context, color: color, alert: color != null).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size.zero),
      padding: const WidgetStatePropertyAll(EdgeInsets.zero),
    );

/// One action in the floating selection bar.
class CanvasBarAction extends StatelessWidget {
  const CanvasBarAction({
    super.key,
    this.label,
    this.color,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });
  final String? label;
  final Color? color;
  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: TextButton(
      onPressed: onPressed,
      style: actionBarButtonStyle(
        context,
        color: color,
      ).copyWith(textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelSmall)),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16),
              if (label != null) ...[const SizedBox(width: Space.xs), Text(label!)],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Keeps selection controls next to the visible selection and clear of other docks.
/// Based on tldraw's contextual toolbar (https://tldraw.dev/examples/contextual-toolbar)
/// and Material 3's floating toolbar (https://m3.material.io/components/toolbars/guidelines).
class CanvasFloatingLayout extends SingleChildLayoutDelegate {
  CanvasFloatingLayout(this.anchor, this.topInset, this.obstacles, {this.keepAbove = false});
  final Rect anchor;
  final double topInset;
  final bool keepAbove;

  /// Docks, the sidebar and other fixed controls it must not cover.
  final List<Rect> obstacles;
  static const gap = 8.0, edge = 12.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints.loose(
    Size(math.max(0, constraints.maxWidth - 2 * edge), math.max(0, constraints.maxHeight - 2 * edge)),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final viewport = Rect.fromLTRB(edge, topInset + edge, size.width - edge, size.height - edge);
    final free = studyFloatingPosition(
      anchor,
      keepAbove
          ? Rect.fromLTRB(viewport.left, viewport.top, viewport.right, math.min(viewport.bottom, anchor.top - gap))
          : viewport,
      obstacles,
      childSize,
      gap: gap,
    );
    if (free != null) return free;
    final x = (anchor.center.dx - childSize.width / 2).clamp(edge, math.max(edge, size.width - childSize.width - edge));
    final top = viewport.top, bottom = viewport.bottom;
    if (keepAbove) {
      // Near the window edge, keep the actions next to the top controls.
      final row = Rect.fromLTRB(viewport.left, top, viewport.right, math.min(bottom, top + childSize.height));
      return studyFloatingPosition(anchor, row, obstacles, childSize, gap: gap) ??
          Offset(x.toDouble(), math.min(top, math.max(0.0, size.height - childSize.height)));
    }
    var y = anchor.top - gap - childSize.height;
    if (y < top) y = anchor.bottom + gap;
    // Neither side has room: stay inside the window over the selection.
    if (y + childSize.height > bottom) {
      y = (anchor.top - gap - childSize.height).clamp(top, math.max(top, bottom - childSize.height));
    }
    return Offset(x.toDouble(), y);
  }

  @override
  bool shouldRelayout(CanvasFloatingLayout old) =>
      old.anchor != anchor ||
      old.topInset != topInset ||
      old.keepAbove != keepAbove ||
      !listEquals(old.obstacles, obstacles);
}

/// A short scale-and-fade as a floating control appears or changes mode.
class CanvasAppear extends StatelessWidget {
  const CanvasAppear({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    key: ValueKey(child.key),
    tween: Tween(begin: 0, end: 1),
    duration: Motion.durationOf(context, Motion.short4),
    curve: Motion.emphasizedDecelerate,
    builder: (_, t, child) => Opacity(
      opacity: t,
      child: Transform.scale(scale: .96 + .04 * t, alignment: Alignment.bottomRight, child: child),
    ),
    child: child,
  );
}

class CanvasInteractionFeedback extends CustomPainter {
  CanvasInteractionFeedback(this.state, Listenable repaint)
    : badgeStyle = Theme.of(state.context).textTheme.labelMedium!,
      super(repaint: repaint);
  final TextStyle badgeStyle;
  final CanvasScope state;
  @override
  void paint(Canvas canvas, Size size) {
    final s = state, d = s.document!;
    Offset screen(Offset p) => p * d.zoom + d.camera;
    final accent = state.chrome.accent;
    final line = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    void dash(Path path) {
      for (final metric in path.computeMetrics()) {
        for (var start = 0.0; start < metric.length; start += 10) {
          canvas.drawPath(metric.extractPath(start, math.min(start + 6, metric.length)), line);
        }
      }
    }

    void badge(String text, Offset at) {
      final label = TextPainter(
        text: TextSpan(
          text: text,
          style: badgeStyle.copyWith(
            color: state.chrome.paper,
            fontWeight: FontWeight.w600,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      const padding = EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs);
      final width = label.width + padding.horizontal, height = label.height + padding.vertical;
      final start = Offset(
        (at.dx - width / 2).clamp(0.0, math.max(0.0, size.width - width)),
        at.dy.clamp(0.0, math.max(0.0, size.height - height)),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(start & Size(width, height), const Radius.circular(Corners.sm)),
        Paint()..color = accent,
      );
      label.paint(canvas, start + padding.topLeft);
      label.dispose();
    }

    final shape = s.input.handleShape;
    if (shape != null && !s.transfer.snapshotting) {
      if (s.input.movingShapeHandle) {
        canvas.drawPath(Path()..addPolygon(shape.points.map(screen).toList(), false), line);
      }
      final fill = Paint()..color = state.chrome.paper;
      for (final point in shape.handles) {
        canvas.drawCircle(screen(point), 4, fill);
        canvas.drawCircle(screen(point), 4, line);
      }
    }
    final preview = s.edits.selectionTransform.boxPreview;
    if (preview != null && s.input.marquee != null) {
      final r = s.input.marquee!;
      final wash = Paint()..color = accent.withValues(alpha: .08);
      canvas.drawRect(Rect.fromPoints(screen(r.topLeft), screen(r.bottomRight)), wash);
      final visible = s.viewport.visibleWorld;
      for (final c in d.cardsById(preview.cards)) {
        if (!c.visualBounds.overlaps(visible)) continue;
        final outline = Path()..addPolygon(c.corners.map(screen).toList(), true);
        canvas.drawPath(outline, wash);
        canvas.drawPath(outline, line);
      }
      final gestures = <String>{};
      for (final id in preview.ink) {
        final stroke = d.strokeById(id);
        if (stroke == null) continue;
        gestures.add(stroke.gesture);
        final b = stroke.bounds;
        if (b.overlaps(visible)) {
          canvas.drawRect(Rect.fromPoints(screen(b.topLeft), screen(b.bottomRight)), wash);
        }
      }
      badge('${preview.cards.length + gestures.length}', screen(r.bottomRight) + const Offset(18, 8));
    }
    final drag = s.edits.selectionTransform.drag;
    if (drag != null) {
      if (drag.operation == DragOperation.copy) {
        dash(Path()..addRect(Rect.fromPoints(screen(drag.frame.topLeft), screen(drag.frame.bottomRight))));
      }
    }
    final guides = s.edits.selectionTransform;
    final alpha = guides.opacity;
    if (alpha > 0 && guides.guides.isNotEmpty) {
      final pen = Paint()
        ..color = accent.withValues(alpha: alpha)
        ..strokeWidth = 1.2;
      for (final guide in guides.guides) {
        final a = screen(guide.from), b = screen(guide.to);
        canvas.drawLine(a, b, pen);
        if (guide.length case final distance? when alpha >= .4) {
          final cap = a.dy == b.dy ? const Offset(0, 4) : const Offset(4, 0);
          canvas.drawLine(a - cap, a + cap, pen);
          canvas.drawLine(b - cap, b + cap, pen);
          final at = (a + b) / 2;
          if ((Offset.zero & size).contains(at)) badge('${distance.round()}', at + const Offset(0, -11));
        }
      }
    }
    final loop = s.input.erasing ? s.input.eraserLasso : s.input.lasso;
    if (loop.length > 1 && !(s.edits.lassoRectangle && !s.input.erasing)) {
      final path = Path()..addPolygon(loop.map(screen).toList(), s.input.erasing);
      if (s.input.erasing) {
        canvas.drawPath(path, Paint()..color = state.chrome.accentWash);
      }
      dash(path);
    } else {
      final r = s.input.marquee ?? (s.edits.selectionReady ? null : s.edits.sourceHighlight);
      if (r != null) {
        dash(Path()..addRect(Rect.fromPoints(screen(r.topLeft), screen(r.bottomRight))));
      }
    }
    if (s.edits.groupSelected && !s.edits.groupTransform && !s.transfer.snapshotting) {
      final points = s.edits.selectionPolygon.isEmpty
          ? s.edits.rectCorners(s.edits.selectionBounds!)
          : s.edits.selectionPolygon;
      final session = s.edits.selectionTransform.transformSession;
      dash(Path()..addPolygon([for (final point in points) screen(session?.project(point) ?? point)], true));
    }
    final cursor = s.input.eraserCursor;
    if (cursor != null &&
        (s.tools.activeTool == StudyTool.eraser || s.input.usingTemporaryEraser) &&
        s.tools.eraserMode != 'lasso') {
      canvas.drawCircle(cursor, s.input.cursorRadius, Paint()..color = state.chrome.paper.withValues(alpha: .24));
      canvas.drawCircle(
        cursor,
        s.input.cursorRadius,
        Paint()
          ..color = state.chrome.paper
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
      canvas.drawCircle(
        cursor,
        s.input.cursorRadius,
        Paint()
          ..color = state.chrome.inkSoft
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.3,
      );
      if (s.input.usingTemporaryEraser) {
        canvas.drawCircle(cursor, 2, Paint()..color = accent);
      }
    }
  }

  @override
  bool shouldRepaint(CanvasInteractionFeedback old) => old.state != state || old.badgeStyle != badgeStyle;
}
