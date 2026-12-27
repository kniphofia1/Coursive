import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../theme/glass.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'canvas_action_registry.dart';
import 'canvas_actions.dart';
import 'canvas_ports.dart';
import 'canvas_toolbar_layout.dart';
import 'study_document.dart';
import 'study_interaction_widgets.dart';

List<Widget> primaryCanvasActions(CanvasScope scope, {StudyCard? directCard}) {
  final r = canvasActions(scope);
  final items = CanvasActionRegistry.primary(r.actions, scope.viewport.size.width - Space.xl);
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
          onPressed: () => unawaited(r.execute(action.id)),
        ),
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
  e.clearSelection();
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
  final labels = [l10n.canvasEdit, l10n.canvasOrganize, l10n.canvasLearn, l10n.canvasExtra];
  final overlay = Overlay.of(scope.context).context.findRenderObject()! as RenderBox;
  final box = anchor?.findRenderObject() as RenderBox?;
  final position = overlay.globalToLocal(at ?? box!.localToGlobal(Offset(0, box.size.height)));
  final choice = await showMenu<String>(
    context: scope.context,
    color: canvasMenuFill(scope.context),
    shape: canvasMenuShape(scope.context),
    elevation: 0,
    clipBehavior: Clip.antiAlias,
    constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
    position: RelativeRect.fromRect(position & Size.zero, Offset.zero & overlay.size),
    items: [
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
Color canvasMenuFill(BuildContext context) => Color.alphaBlend(
  GlassSurface.fillOf(context, depth: GlassDepth.float),
  Theme.of(context).colorScheme.surface,
);

ShapeBorder canvasMenuShape(BuildContext context) => RoundedSuperellipseBorder(
  borderRadius: Corners.all(Corners.lg),
  side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
);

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
              if (reason != null)
                Text(reason, style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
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
