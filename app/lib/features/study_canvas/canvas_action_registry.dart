import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart' show errorText;
import '../../core/clipboard_files.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_document.dart';
import '../../l10n/l10n.dart';

enum CanvasGroup { edit, organize, learn, extra }

/// A menu may outlive a document save, a plugin reload or another selection.
@immutable
class SelectionContext {
  SelectionContext(
    CanvasScope scope,
    StudyDocument d, {
    required this.clipboard,
  }) : canvasId = scope.widget.canvasId,
       revision = d.revision,
       edit = d.edit,
       ids = Set.unmodifiable(scope.edits.selection),
       strokes = Set.unmodifiable(scope.edits.detail.strokeIds),
       types = Set.unmodifiable(
         d.cardsById(scope.edits.selection).map((c) => c.type),
       ),
       sections = Set.unmodifiable({
         for (final c in d.cardsById(scope.edits.selection))
           if (c.isSection) c.id else if (c.sectionId.isNotEmpty) c.sectionId,
       }),
       locked =
           d
               .cardsById(scope.edits.selection)
               .any((c) => !d.canTransformCard(c)) ||
           scope.edits.detail.strokeIds.any(
             (id) => !d.editable(d.strokeById(id)?.layer ?? ''),
           ),
       tool = scope.tools.activeTool,
       writable = d.editable(d.activeLayer),
       busy = scope.edits.selectionBusy || scope.repository.importing,
       region = scope.edits.regionSelection;
  final String canvasId;
  final int revision, edit;
  final Set<String> ids, strokes, types, sections;
  final StudyTool tool;
  final bool writable, locked, busy, clipboard;
  final Rect? region;
  bool get empty => ids.isEmpty && strokes.isEmpty && region == null;
  bool get single => ids.length == 1 && strokes.isEmpty;
  bool get multiple => ids.length > 1;
  bool matches(CanvasScope scope, StudyDocument d) =>
      scope.mounted &&
      identical(scope.document, d) &&
      canvasId == scope.widget.canvasId &&
      // A successful save of exactly this edit promotes its provisional
      // revision. Any other revision transition invalidates the action.
      (d.revision == revision || d.localSave == (d.revision,edit)) &&
      d.edit == edit &&
      tool == scope.tools.activeTool &&
      region == scope.edits.regionSelection &&
      setEquals(ids, scope.edits.selection) &&
      setEquals(strokes, scope.edits.detail.strokeIds) &&
      writable == d.editable(d.activeLayer) &&
      busy == (scope.edits.selectionBusy || scope.repository.importing);
}

enum ActionOutcome { unchanged, committed, stale, disabled, failed }

class CanvasAction {
  CanvasAction(
    this.id,
    this.label,
    this.icon,
    this.run, {
    this.group = CanvasGroup.edit,
    this.disabled,
    this.primary = 0,
    this.shortcut = '',
    this.menu = true,
    this.global = false,
    this.extension = false,
    this.current,
  });
  final String id, label, shortcut;
  final IconData icon;
  final CanvasGroup group;
  final int primary;
  final String? disabled;
  final bool menu, global, extension;
  final bool Function()? current;
  final FutureOr<void> Function() run;
  bool get enabled => disabled == null && (current?.call() ?? true);
}

class CanvasActionRegistry {
  CanvasActionRegistry(this.scope, {bool? clipboard})
    : document = scope.document!,
      selection = SelectionContext(
        scope,
        scope.document!,
        clipboard: clipboard ?? ClipboardAvailability.available,
      );
  final CanvasScope scope;
  final StudyDocument document;
  final SelectionContext selection;
  final _byId = <String, CanvasAction>{};
  Iterable<CanvasAction> get actions => _byId.values;
  CanvasAction? operator [](String id) => _byId[id];
  static final _qualified = RegExp(r'^[^/\s]+/[^/\s]+$');
  bool register(CanvasAction action) {
    if (!_qualified.hasMatch(action.id) ||
        _byId.containsKey(action.id) ||
        action.extension == action.id.startsWith('canvas/')) {
      return false;
    }
    _byId[action.id] = action;
    return true;
  }

  static List<CanvasAction> primary(Iterable<CanvasAction> all, double width) {
    final available =
        all.where((a) => a.enabled && !a.extension && a.primary > 0).toList()
          ..sort((a, b) => b.primary.compareTo(a.primary));
    return available.take(((width - 58) / 44).floor().clamp(0, 5)).toList();
  }

  static Map<CanvasGroup, List<CanvasAction>> menu(
    Iterable<CanvasAction> all, {
    int pluginLimit = 4,
  }) {
    final groups = <CanvasGroup, List<CanvasAction>>{};
    var plugins = 0;
    for (final a in all) {
      if (!a.menu || a.extension && plugins++ >= pluginLimit) continue;
      (groups[a.extension ? CanvasGroup.extra : a.group] ??= []).add(a);
    }
    return {
      for (final g in CanvasGroup.values)
        if (groups.containsKey(g)) g: groups[g]!,
    };
  }

  Future<ActionOutcome> execute(String id) async {
    final action = _byId[id];
    if (action == null || !action.enabled) return ActionOutcome.disabled;
    if (!selection.matches(scope, document)) {
      if (scope.mounted) scope.toast(l10n.studySelectionChanged);
      return ActionOutcome.stale;
    }
    try {
      final committed = await document.runAction(action.run);
      return committed ? ActionOutcome.committed : ActionOutcome.unchanged;
    } catch (e) {
      if (scope.mounted) scope.toast(l10n.studySelectionError(errorText(e)));
      return ActionOutcome.failed;
    }
  }
}
