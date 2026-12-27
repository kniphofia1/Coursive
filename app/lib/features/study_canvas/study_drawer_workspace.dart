import 'canvas_config.dart';
import '../../theme/prefs.dart';

import 'package:provider/provider.dart';

import 'canvas_ports.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';

import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'study_document.dart';
import 'drawer_shortcuts.dart';
import 'study_attachment.dart';
import 'study_ink_cluster.dart';
import 'study_snapshot_capture.dart' show captureInk;

mixin CanvasDrawerWorkspace<W extends StatefulWidget> on CanvasDrawerBase<W> {
  @override
  bool get visuals => context.read<UiPrefs?>()?.drawerVisuals ?? localVisuals;
  @override
  bool get autoApply => context.read<UiPrefs?>()?.drawerAutoApply ?? localAutoApply;
  @override
  void setVisuals(bool on) {
    context.read<UiPrefs?>()?.update((p) => p.drawerVisuals = on);
    setState(() => localVisuals = on);
  }

  @override
  void toggleDelivery() {
    final on = !autoApply;
    context.read<UiPrefs?>()?.update((p) => p.drawerAutoApply = on);
    setState(() => localAutoApply = on);
  }

  @override
  InkCluster? previewInk;
  @override
  void resizeInk(InkCluster? value) => setState(() => previewInk = value);

  List<StudyCard> get _candidates {
    final d = owner.document;
    if (d == null ||
        owner.reader.focusedMaterial != null ||
        owner.edits.detail.objectId != null ||
        owner.edits.selection.isNotEmpty ||
        chips.any((c) => c['object_id'] != null)) {
      return [];
    }
    return nearbyMaterial(d, owner.viewport.visibleWorld, InkJournal.of(d).recent(d)?.last);
  }

  Future<void> _addInk(InkCluster ink) async {
    final d = owner.document;
    if (d == null) return;
    try {
      final shot = await captureInk(d, ink);
      if (!mounted || owner.document != d || previewInk != ink) return;
      final id = studyId();
      attach([
        {
          'id': id,
          'kind': 'region',
          'label': l10n.drawerRecentInk,
          'anchor': StudyAnchor(id: id, objectId: '', kind: 'ink', region: ink.bounds).json(),
        },
      ], shot);
      if (snapshots.containsKey(id)) resizeInk(null);
    } catch (_) {
      if (mounted) owner.toast(l10n.drawerCaptureFailure);
    }
  }

  @override
  Future<void> fairCopySelection(InkCluster ink) async {
    final d = owner.document;
    if (d == null || busy) return;
    final edit = d.edit;
    final StudySnapshot shot;
    try {
      shot = await captureInk(d, ink);
    } catch (_) {
      if (mounted) owner.toast(l10n.drawerCaptureFailure);
      return;
    }
    if (!mounted || d != owner.document || !context.mounted) return;
    if (chips.any((c) => c['kind'] == 'region') ||
        snapshots.isNotEmpty ||
        core.files.isNotEmpty ||
        !visuals) {
      open();
      owner.toast(l10n.inkCopyExisting);
      return;
    }
    final chosen = ambientFocus;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.inkFairCopy),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.memory(shot.bytes, height: 160, fit: BoxFit.contain),
              Text(l10n.inkCopyConsent),
              for (final c in [...chips, ?chosen]) Text('${c['label']}'),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.inkFairCopy)),
        ],
      ),
    );
    if (!mounted || allowed != true || busy || d != owner.document || d.edit != edit) return;
    open();
    final id = studyId();
    attach([
      {
        'id': id,
        'kind': 'region',
        'label': l10n.inkFairCopy,
        'anchor': StudyAnchor(id: id, objectId: '', kind: 'ink', region: ink.bounds).json(),
      },
    ], shot);
    if (!snapshots.containsKey(id)) return;
    allowImage(id, true);
    await send(preset: l10n.inkFairCopy, intent: 'transcribe');
  }

  (StudyCard, List<StudyStroke>)? _copiedInk;

  void placeFairCopy(StudyDocument d, StudySnapshot shot, String text) {
    if (d != owner.document ||
        text.trim().isEmpty ||
        text.length > 60000 ||
        !d.canAddObjects() ||
        !d.editable(d.activeLayer)) {
      owner.toast(l10n.studySelectionChanged);
      return;
    }
    final source = StudyAnchor.fromJson(shot.selection['sources'].first as Map);
    final r = source.region;
    final card = StudyCard(
      id: studyId(),
      type: 'text',
      format: 'markdown',
      layer: d.activeLayer,
      rect: owner.drawer.placeNear(r, const Size(480, 320)),
      title: l10n.inkFairCopy,
      text: text.trim(),
      sources: [source],
    );
    final originals = source.strokeIds.map(d.strokeById).whereType<StudyStroke>().toList();
    final canReplace =
        shot.query?['local_ink_edit'] == d.edit &&
        r != null &&
        originals.every((s) => r.contains(s.bounds.topLeft) && r.contains(s.bounds.bottomRight));
    d.checkpoint();
    d.cards.add(card);
    d.changed();
    if (canReplace && originals.length == source.strokeIds.length && originals.isNotEmpty) {
      setState(() => _copiedInk = (card, originals));
    }
  }

  Future<void> _replaceOriginal() async {
    final d = owner.document, pair = _copiedInk;
    if (d == null || pair == null || d.cardById(pair.$1.id) != pair.$1) return;
    final edit = d.edit;
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.inkConfirmReplace),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.inkConfirm)),
        ],
      ),
    );
    if (!mounted || yes != true || owner.document != d || d.edit != edit || _copiedInk != pair) return;
    if (pair.$2.any((s) => d.strokeById(s.id) != s || !d.editable(s.layer) || !isLiveInk(d, s))) {
      owner.toast(l10n.studySelectionChanged);
      return;
    }
    final ids = pair.$2.map((s) => s.id).toSet();
    d.checkpoint();
    d.strokes.removeWhere((s) => ids.contains(s.id));
    d.changed();
    setState(() => _copiedInk = null);
    await owner.mount.flush();
  }

  Future<void> collectAnswer(
    StudyDocument doc,
    StudyCard? target,
    Map turn,
    List<Map> archived,
    Object? ambient,
    Map<String, StudySnapshot?> images,
  ) async {
    if (turn['result']?['recovery_action'] != null) return;
    final appended =
        !owner.repository.persistence.remotePending &&
        owner.edits.textCard == null &&
        owner.edits.selectionTransform.transformSession == null &&
        collectDrawerAnswer(
          doc,
          canvas,
          target,
          turn,
          [...archived, if (ambient is Map) ambient],
          [
            for (final chip in archived)
              if (chip['attachment_id'] != null)
                if (images[chip['id']] case final StudySnapshot shot)
                  ...(shot.selection['sources'] as List? ?? const []).whereType<Map>(),
          ],
        );
    if (!appended) {
      owner.toast(l10n.drawerShortcutUnavailable);
      return;
    }
    final saved = await owner.mount.flush();
    if (mounted) owner.toast(saved ? l10n.drawerShortcutSaved : l10n.studySaveFailed);
  }

  // Keep retries in this drawer only. Never put templates in saved turns.
  final shortcutRetries = <String, ({String intent, DrawerShortcut? shortcut})>{};
  void rememberShortcut(String id, String? intent, DrawerShortcut? shortcut) {
    if (intent == null || intent == 'digest') return;
    shortcutRetries.removeWhere((key, _) => !turns.any((t) => t['id'] == key));
    shortcutRetries[id] = (intent: intent, shortcut: shortcut);
  }

  @override
  bool shortcutsHidden = false;
  List<DrawerShortcut> _shortcuts = [];
  @override
  Future<void> shortcutAction(String key) async {
    final doc = owner.document;
    if (doc == null) return;
    if (key == 'manage') return _manageShortcuts(doc);
    try {
      if (key == 'reset' && !await writeShortcuts(canvas, restoredShortcuts(_shortcuts))) {
        if (mounted) owner.toast(l10n.drawerShortcutError);
        return;
      }
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setBool('canvas.shortcuts.hidden.$canvas', key == 'hide')) {
        if (mounted) owner.toast(l10n.drawerShortcutError);
      }
      if (mounted) await loadShortcuts();
    } catch (_) {
      if (mounted) owner.toast(l10n.drawerShortcutError);
    }
  }

  Future<void> _shortcutMenu(DrawerShortcut row, Offset where) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final op = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(overlay.globalToLocal(where) & Size.zero, Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
          value: 'delete',
          child: Text(l10n.commonDelete, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
        PopupMenuItem(value: 'hide', child: Text(l10n.commonHide)),
      ],
    );
    if (!mounted || op == null) return;
    if (op == 'hide') return shortcutAction(op);
    final next = List.of(_shortcuts)..remove(row);
    await _saveShortcuts(next);
  }

  Future<void> loadShortcuts() async {
    try {
      final rows = await readShortcuts(canvas);
      final prefs = await SharedPreferences.getInstance();
      if (mounted) {
        setState(() {
          shortcutsHidden = prefs.getBool('canvas.shortcuts.hidden.$canvas') ?? false;
          _shortcuts = rows;
        });
      }
    } catch (_) {
      // The drawer remains usable if preference storage is unavailable.
    }
  }

  Future<void> _manageShortcuts(StudyDocument doc) async {
    final rows = await showDialog<List<DrawerShortcut>>(
      context: context,
      builder: (_) => DrawerShortcutManager(rows: _shortcuts, doc: doc),
    );
    if (!mounted || rows == null || owner.document != doc) return;
    await _saveShortcuts(rows);
  }

  Future<void> _saveShortcuts(List<DrawerShortcut> rows) async {
    try {
      final saved = await writeShortcuts(canvas, rows);
      if (!mounted) return;
      if (saved) {
        setState(() => _shortcuts = rows);
        return;
      }
    } catch (_) {
      // Keep the prior set when a local write fails.
    }
    if (mounted) owner.toast(l10n.drawerShortcutError);
  }

  @override
  Widget suggestions() {
    final d = owner.document;
    if (d == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([d, owner.viewport.cameraRevision]),
      builder: (context, _) {
        final recent = InkJournal.of(d).recent(d);
        final candidates = _candidates;
        final chip = chips.lastOrNull ?? ambientFocus;
        final type = d.cardById(chip?['object_id'] as String? ?? '')?.type;
        final ink = chips.any((c) => c['kind'] == 'region');
        final video = type == 'lecture' || type == 'video' || chip?['kind'] == 'lesson';
        final quote = chip?['kind'] == 'passage' || const {'text', 'pdf', 'pdfdoc'}.contains(type);
        final scope = ink
            ? 'ink'
            : video
            ? 'video'
            : quote
            ? 'quote'
            : '';
        final preview = previewInk;
        final theme = Theme.of(context);
        Widget button(String label, VoidCallback tap, [DrawerShortcut? row]) => GestureDetector(
          onSecondaryTapUp: row == null ? null : (e) => _shortcutMenu(row, e.globalPosition),
          onLongPressStart: row == null ? null : (e) => _shortcutMenu(row, e.globalPosition),
          child: TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.standard,
              foregroundColor: theme.colorScheme.onSurfaceVariant,
              textStyle: theme.textTheme.labelMedium,
            ),
            onPressed: busy ? null : tap,
            child: row?['outputMode'] == 'widget'
                ? Row(
                    spacing: Space.xs,
                    children: [const Icon(Icons.widgets_outlined, size: 16), Text(label, maxLines: 1)],
                  )
                : Text(label, maxLines: 1),
          ),
        );
        final items = <Widget>[
          if (preview != null) ...[
            button(l10n.drawerConfirmInk, () => _addInk(preview)),
            button(l10n.drawerLasso, () {
              resizeInk(null);
              owner.edits.lassoRectangle = false;
              owner.tools.chooseTool(StudyTool.region);
              dismiss();
            }),
            button(l10n.commonCancel, () => resizeInk(null)),
          ] else if (!shortcutsHidden && _shortcuts.isNotEmpty) ...[
            if (_copiedInk != null && d.cardById(_copiedInk!.$1.id) == _copiedInk!.$1)
              button(l10n.inkReplace, _replaceOriginal),
            if (recent != null && !ink) button('+ ${l10n.drawerRecentInk}', () => resizeInk(recent)),
            if (candidates.length > 1)
              for (final card in candidates)
                button(_cardFocus(card)['label'] as String, () => attach([_cardFocus(card)], null)),
            for (final row in _shortcuts)
              if ((row['scope'] == 'all' || row['scope'] == scope) &&
                  (row['outputMode'] != 'widget' || studyMode == 'propose' || studyMode == 'handout'))
                button(row['label'], () {
                  if (ink && (!visuals || snapshots.keys.any((id) => !approvedImages.contains(id)))) {
                    owner.toast(l10n.drawerApproveInk);
                    return;
                  }
                  final intent = row['intent'];
                  if (const {
                    'translate',
                    'parse',
                    'logic',
                    'hint',
                    'check',
                    'solve',
                    'explain',
                    'example',
                    'quiz',
                  }.contains(intent)) {
                    send(preset: row['label'], intent: intent as String);
                  } else if (row['outputMode'] == 'transcribe') {
                    send(preset: row['label'], intent: 'transcribe');
                  } else {
                    send(preset: row['label'], intent: 'custom', shortcut: row);
                  }
                }, row),
          ],
        ];
        if (items.isEmpty) return const SizedBox.shrink();
        return SizedBox(
          key: const ValueKey('drawer-shortcuts'),
          height: 40,
          child: FabricSideScroll(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.xs),
              child: Row(
                spacing: Space.xs,
                children: [
                  ...items,
                  if (preview == null)
                    PopupMenuButton<String>(
                      key: const ValueKey('drawer-shortcuts-options'),
                      tooltip: l10n.drawerManageShortcuts,
                      onSelected: shortcutAction,
                      icon: const Icon(Icons.tune_rounded, size: 18),
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'manage', child: Text(l10n.drawerManageShortcuts)),
                        PopupMenuItem(value: 'reset', child: Text(l10n.drawerDefaults)),
                      ],
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Map<String, dynamic> _cardFocus(StudyCard card, {int? selectedPage, bool followSelection = false}) {
    final detail = owner.edits.detail, body = card.contentText;
    final passage =
        followSelection &&
        detail.objectId == card.id &&
        detail.end > detail.start &&
        detail.start >= 0 &&
        detail.end <= body.length;
    final page = selectedPage ?? (card.type == 'pdfdoc' ? card.page : 0);
    final title = owner.scene.cardHeader(card);
    final quote = passage ? body.substring(detail.start, detail.end).characters.take(1800).toString() : '';
    final id = drawerHash('${card.id}/$page/${passage ? detail.start : 0}/${passage ? detail.end : 0}');
    return {
      'id': id,
      'object_id': card.id,
      'kind': passage ? 'passage' : 'card',
      'label': (page > 0 ? '$title · P$page' : title).characters.take(100).toString(),
      if (quote.isNotEmpty) 'quote': quote,
      if (page > 0 || passage)
        'anchor': StudyAnchor(
          id: 'object-${card.id}',
          objectId: card.id,
          kind: page > 0 ? 'pdf' : 'text',
          page: page,
          start: passage ? detail.start : 0,
          end: passage ? detail.start + quote.length : 0,
          quote: quote,
        ).json(),
    };
  }

  @override
  Map<String, dynamic>? get ambientFocus {
    final d = owner.document;
    final id =
        owner.reader.focusedMaterial?.id ??
        owner.edits.detail.objectId ??
        owner.edits.selection.singleOrNull ??
        _candidates.singleOrNull?.id;
    final card = d?.cards.where((c) => c.id == id && c.onCanvas && d.visible(c.layer)).firstOrNull;
    final focus = card == null ? null : _cardFocus(card, followSelection: true);
    if (ignoredFocus != null && ignoredFocus != focus?['id']) {
      ignoredFocus = null;
    }
    if (focus == null || ignoredFocus == focus['id'] || chips.any((c) => c['object_id'] == id)) {
      return null;
    }
    return focus;
  }

  void _finishMention(Map<String, dynamic> chip) {
    attach([chip], null);
    input.text = input.text.replaceFirst(RegExp(r'@[^@\n]*$'), '');
    input.selection = TextSelection.collapsed(offset: input.text.length);
    search(input.text);
  }

  Future<void> _choosePage(StudyCard card) async {
    final page = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(l10n.workspacePage),
        children: [
          SizedBox(
            width: 240,
            height: 260,
            child: ListView.builder(
              itemCount: card.pageCount,
              itemBuilder: (_, i) => ListTile(
                title: Text('P${i + 1}'),
                selected: card.page == i + 1,
                onTap: () => Navigator.pop(dialog, i + 1),
              ),
            ),
          ),
        ],
      ),
    );
    if (mounted && page != null) {
      _finishMention(_cardFocus(card, selectedPage: page));
    }
  }

  @override
  Widget resourceMenu() {
    final style = Theme.of(context).textTheme.labelSmall;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: math.min(196, MediaQuery.sizeOf(context).height * .24)),
      child: Material(
        shape: fabricSurface(context, radius: Corners.md).shape,
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          children: [
            if (cardMatches.isNotEmpty) Text(l10n.workspaceCards, style: style),
            for (final c in cardMatches)
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.dashboard_outlined, size: 16),
                title: Text(owner.scene.cardHeader(c), maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: c.type == 'pdfdoc'
                    ? TextButton(onPressed: () => _choosePage(c), child: Text('P${c.page}'))
                    : null,
                onTap: () => _finishMention(_cardFocus(c)),
              ),
            if (matches.isNotEmpty || lessonMatches.isNotEmpty) Text(l10n.workspaceMaterials, style: style),
            for (final path in matches)
              ListTile(
                dense: true,
                visualDensity: VisualDensity.compact,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.description_outlined, size: 16),
                title: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => chooseFile(path),
              ),
            for (final row in lessonMatches)
              ListTile(
                dense: true,
                leading: Icon(
                  row['kind'] == 'lesson' ? Icons.ondemand_video : Icons.picture_as_pdf_outlined,
                  size: 16,
                ),
                title: Text('${row['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                onTap: () => _finishMention({
                  'id': studyId(),
                  'kind': row['kind'],
                  'object_id': row['lecture_id'],
                  if (row['path'] != null) 'path': row['path'],
                  'label': row['title'],
                }),
              ),
          ],
        ),
      ),
    );
  }
}
