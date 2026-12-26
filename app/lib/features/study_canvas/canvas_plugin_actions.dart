import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/ui_slots.dart';
import '../../core/plugins.dart';
import '../../l10n/l10n.dart';
import '../plugins/plugin_contributions.dart';
import 'canvas_action_registry.dart';
import 'canvas_ports.dart';
import 'study_document.dart';

void registerPluginActions(
  CanvasActionRegistry r,
  StudyCard? card, {
  StudyPluginObject? object,
}) {
  final scope = r.scope;
  final slots = scope.context.read<UiSlotRegistry?>();
  final store = scope.context.read<PluginStore?>();
  final d = r.document;
  if (slots != null) {
    final targets = [
      if (object == null) ...['canvas.toolbar.tools', 'canvas.overlay'],
      if (card != null || object != null) 'canvas.card.actions',
    ];
    for (final target in targets) {
      for (final slot in slots.contributions(target)) {
        final id = slot.pluginId;
        final overlay = target == 'canvas.overlay';
        final name = store?.byId(id)?['title'] ?? id;
        bool current() =>
            slots.current(slot) &&
            (store == null || store.byId(id)?['state'] == 'enabled');
        if (!current()) continue;
        final action = CanvasAction(
          slot.registrationKey,
          '$name · ${slot.id}',
          overlay ? Icons.picture_in_picture_alt : Icons.extension_outlined,
          () async {
            if (overlay) {
              scope.update(() => scope.bars.openOverlay = slot.registrationKey);
              return;
            }
            await _open(r, slots, slot, card, object);
          },
          extension: true,
          current: current,
          group: CanvasGroup.extra,
        );
        r.register(action);
      }
    }
    for (final id in slots.failures) {
      r.register(
        CanvasAction(
          '$id/retry',
          '$id · ${l10n.canvasPluginError}',
          Icons.warning_amber,
          () => showDialog<void>(
            context: scope.context,
            builder: (ctx) => AlertDialog(content: _failure(ctx, id, slots)),
          ),
          current: () => slots.failures.contains(id),
          extension: true,
        ),
      );
    }
  }
  for (final o in object == null ? d.pluginObjects : [object]) {
    void entry(
      String verb,
      String label,
      IconData icon,
      FutureOr<void> Function() run,
    ) {
      r.register(
        CanvasAction(
          'canvas/$verb-${Uri.encodeComponent(o.id)}',
          object == null ? '$label · ${o.title}' : label,
          icon,
          run,
          menu: object != null,
          group: CanvasGroup.extra,
        ),
      );
    }

    entry(
      'locate',
      l10n.studyCenterCard,
      Icons.center_focus_strong,
      () => scope.viewport.flyTo(
        scope.viewport.size.center(Offset.zero) - o.rect.center * d.zoom,
        d.zoom,
      ),
    );
    entry(
      'download',
      l10n.studyPluginObjectExport,
      Icons.download,
      () => scope.scene.exportPluginObject(o),
    );
    if (o.mode == 'edit') {
      entry('rename', l10n.commonRename, Icons.edit_outlined, () async {
        final title = await scope.scene.askCardTitle(o.title);
        if (title != null &&
            r.selection.matches(scope, d) &&
            d.pluginById(o.id) == o) {
          d.renamePluginObject(o, title);
        }
      });
    }
    entry(
      'remove',
      object == null ? l10n.studyPluginObjectRemove : l10n.studyCardDelete,
      Icons.delete_outline,
      () {
        d.removePluginObject(o.id);
      },
    );
  }
}

List<PopupMenuEntry<String>> pluginObjectMenu(
  CanvasScope scope,
  StudyPluginObject o,
) {
  final r = CanvasActionRegistry(scope);
  registerPluginActions(r, null, object: o);
  return [
    for (final a in CanvasActionRegistry.menu(
      r.actions,
    ).values.expand((g) => g))
      PopupMenuItem<String>(
        onTap: () => unawaited(r.execute(a.id)),
        child: Text(a.label),
      ),
  ];
}

Widget _failure(BuildContext context, String id, UiSlotRegistry slots) {
  final store = context.read<PluginStore?>();
  return Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(l10n.canvasPluginError),
      Wrap(
        children: [
          TextButton(
            onPressed: () async {
              slots.retry(id);
              if (store != null) {
                try {
                  await store.load();
                } catch (_) {
                  slots.fail(id);
                }
              }
              if (context.mounted) Navigator.pop(context);
            },
            child: Text(l10n.commonRetry),
          ),
          TextButton(
            onPressed: () async {
              try {
                if (store != null) await store.update(id, {'enabled': false});
                slots.removePlugin(id);
                if (context.mounted) Navigator.pop(context);
              } catch (_) {
                slots.fail(id);
              }
            },
            child: Text(l10n.commonDisable),
          ),
        ],
      ),
    ],
  );
}

Future<void> _open(
  CanvasActionRegistry r,
  UiSlotRegistry slots,
  UiSlotContribution slot,
  StudyCard? card,
  StudyPluginObject? object,
) async {
  final scope = r.scope,
      scene = scope.scene,
      d = r.document,
      id = slot.pluginId;
  final revision = d.revision, edit = d.edit;
  bool current() =>
      scope.mounted &&
      scope.document == d &&
      d.edit == edit &&
      d.revision == revision &&
      slots.current(slot);
  final bounds = card?.rect ?? object?.rect;
  final data = slot.target == 'canvas.card.actions'
      ? <String, dynamic>{
          'card_id': card?.id ?? object!.id,
          'scope': scene.studyScope,
          'type': card?.type ?? object!.type,
          'title': card != null ? scene.cardHeader(card) : object!.title,
          'text': (card?.contentText ?? object!.text).characters
              .take(2000)
              .toString(),
          'edit': edit,
          'srs': (card?.srs ?? object?.srs)?.json(),
          'sources': card == null
              ? object!.anchors
              : [for (final a in card.sources.take(32)) a.json()],
          'canvas_revision': d.pluginRevision,
        }
      : scene.pluginContext(id);
  await showDialog<void>(
    context: scope.context,
    builder: (ctx) => AlertDialog(
      title: Text(slot.id),
      content: SingleChildScrollView(
        child: ListenableBuilder(
          listenable: slots,
          builder: (ctx, _) {
            if (slots.failures.contains(id)) return _failure(ctx, id, slots);
            if (!slots.current(slot)) return Text(l10n.commonDisabled);
            return PluginViewPatchScope(
              current: current,
              onFailure: () {
                if (slots.current(slot)) slots.fail(id);
              },
              inkPreview: bounds == null
                  ? null
                  : () => scene.inkPreview(bounds),
              onPatch: (owner, patch) async {
                if (!ctx.mounted || owner != id || !current()) return;
                await d.runAction(
                  () => scene.pluginPatch(owner, patch, current: current),
                );
                if (ctx.mounted &&
                    d.edit != edit &&
                    ModalRoute.isCurrentOf(ctx) == true) {
                  Navigator.pop(ctx);
                }
              },
              child: Builder(
                builder: (ctx) {
                  try {
                    return slot.builder(ctx, Map.unmodifiable(data));
                  } catch (_) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (ctx.mounted && slots.current(slot)) slots.fail(id);
                    });
                    return _failure(ctx, id, slots);
                  }
                },
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: Text(l10n.commonClose),
        ),
      ],
    ),
  );
}
