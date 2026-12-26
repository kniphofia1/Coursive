import 'dart:async';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'canvas_action_registry.dart';
import 'canvas_actions.dart';
import 'canvas_ports.dart';
import 'study_document.dart';
import 'study_interaction_widgets.dart';

List<Widget> primaryCanvasActions(CanvasScope scope, {StudyCard? directCard}) {
  final r = canvasActions(scope);
  final items = CanvasActionRegistry.primary(
    r.actions,
    scope.viewport.size.width - 24,
  );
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
            key: ValueKey(
              directCard == null
                  ? 'study-selection-actions'
                  : 'study-card-selection-more',
            ),
            tooltip: l10n.studySelectionMore,
            style: actionBarButtonStyle(anchor),
            onPressed: more,
            icon: const Icon(Icons.more_horiz, size: 17),
          ),
        );
      },
    ),
  ];
}

void selectCanvasCard(CanvasScope scope, StudyCard card) {
  final e=scope.edits;
  e.clearSelection();
  e.selection.add(card.id);
  e.refreshSelection();
}

Future<void> openCanvasMenu(
  CanvasScope scope, {
  BuildContext? anchor,
  Offset? at,
  StudyCard? card,
}) async {
  final e = scope.edits;
  if (card != null && !e.selection.contains(card.id)) {
    selectCanvasCard(scope,card);
  }
  final registry = canvasActions(scope);
  final groups = CanvasActionRegistry.menu(registry.actions);
  final labels = [
    l10n.canvasEdit,
    l10n.canvasOrganize,
    l10n.canvasLearn,
    l10n.canvasExtra,
  ];
  final overlay =
      Overlay.of(scope.context).context.findRenderObject()! as RenderBox;
  final box = anchor?.findRenderObject() as RenderBox?;
  final position = overlay.globalToLocal(
    at ?? box!.localToGlobal(Offset(0, box.size.height)),
  );
  final choice = await showMenu<String>(
    context: scope.context,
    position: RelativeRect.fromRect(
      position & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      for (final group in groups.entries) ...[
        PopupMenuItem<String>(
          enabled: false,
          height: 32,
          child: Text(
            labels[group.key.index],
            style: Theme.of(scope.context).textTheme.labelSmall,
          ),
        ),
        for (final a in group.value)
          PopupMenuItem<String>(
            value: a.id,
            enabled: a.enabled,
            height: 40,
            child: Row(
              children: [
                Icon(a.icon, size: 17),
                const SizedBox(width: 12),
                Flexible(child: Text(a.label)),
              ],
            ),
          ),
      ],
      if (registry.actions.where((a) => a.extension).length > 4)
        PopupMenuItem<String>(
          value: 'canvas/plugins',
          child: Text(l10n.canvasPluginMore),
        ),
    ],
  );
  if (choice != null) await registry.execute(choice);
}
