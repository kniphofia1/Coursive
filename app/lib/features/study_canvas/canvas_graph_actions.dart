import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/study_reference.dart';
import '../../core/clipboard_files.dart';
import '../../l10n/l10n.dart';
import 'canvas_action_registry.dart';
import 'canvas_ports.dart';
import 'canvas_portal.dart';
import 'study_document.dart';
import 'study_transform.dart';

/// The OS clipboard is untrusted. It can describe a copy but never authorize
/// removing the source. Only the originating app instance can consume a cut.
const _prefix = 'coursive-clipboard/v1\n';
String? _liveCut;

void registerGraphActions(CanvasActionRegistry r, StudyCard? card) {
  final scope = r.scope, s = r.selection, d = r.document, e = scope.edits;
  final selected = s.ids.isNotEmpty || s.strokes.isNotEmpty;
  final busy = s.busy ? l10n.canvasBusy : null;
  final move = busy ?? (s.locked ? l10n.studyLocked : null);
  final reason = selected ? null : l10n.studySelectionEmpty;
  final write = busy ?? (!s.writable ? l10n.studyLocked : null);
  void add(
    String name,
    String label,
    IconData icon,
    FutureOr<void> Function() run, {
    String? disabled,
    String shortcut = '',
    CanvasGroup group = CanvasGroup.edit,
    int primary = 0,
  }) {
    r.register(
      CanvasAction(
        'canvas/$name',
        label,
        icon,
        run,
        group: group,
        shortcut: shortcut,
        disabled: disabled ?? reason,
        menu: selected,
        primary: primary,
      ),
    );
  }

  add('copy', l10n.commonCopy, Icons.copy, () => _copy(r, false), shortcut: '⌘C', disabled: busy);
  add('cut', l10n.canvasCut, Icons.cut, () => _copy(r, true), shortcut: '⌘X', disabled: move);
  add(
    'copy-to',
    l10n.canvasCopyTo,
    Icons.drive_file_move_outline,
    () => _send(r, false),
    disabled: busy,
    group: CanvasGroup.organize,
  );
  add(
    'move-to',
    l10n.canvasMoveTo,
    Icons.drive_file_move,
    () => _send(r, true),
    disabled: move,
    group: CanvasGroup.organize,
  );
  if (card != null) {
    add(
      'portal',
      l10n.canvasCreatePortal,
      Icons.open_in_new,
      () {
        insertPortal(scope, CanvasRef(s.canvasId, card.id), beside: card);
      },
      disabled: write,
      group: CanvasGroup.learn,
    );
  }
  if (card?.isSection == true) {
    final frame = card!;
    add(
      'toggle-section',
      frame.collapsed ? l10n.canvasSectionOpen : l10n.canvasSectionClose,
      frame.collapsed ? Icons.unfold_more : Icons.unfold_less,
      () {
        d.checkpoint();
        frame.collapsed = !frame.collapsed;
        d.changed();
        e.refreshSelection();
      },
      primary: 96,
      disabled: move,
      group: CanvasGroup.organize,
    );
  }
  if (s.ids.isEmpty) return;
  if (s.sections.isEmpty) {
    add(
      'section',
      l10n.canvasSection,
      Icons.dashboard_outlined,
      () async {
        final title = await scope.scene.askCardTitle(l10n.canvasNewSection);
        if (title == null || !s.matches(scope, d)) return;
        final frame = createSection(d, s.ids, title);
        e.clearSelection();
        e.selection.add(frame.id);
        e.refreshSelection();
        scope.viewport.fitBounds(frame.rect);
      },
      disabled: move ?? write,
      group: CanvasGroup.organize,
      primary: s.multiple ? 89 : 0,
    );
  }
  add(
    'split',
    l10n.canvasSplit,
    Icons.call_split,
    () async {
      final title = await scope.scene.askCardTitle(
        card == null ? l10n.canvasNewSection : scope.scene.cardHeader(card),
      );
      if (title == null || !s.matches(scope, d)) return;
      await _transfer(scope, {...await _selection(r), 'child': title, 'move': true});
    },
    disabled: move,
    group: CanvasGroup.organize,
  );
}

StudyCard createSection(StudyDocument d, Set<String> ids, String title) {
  final cards = d.cardsById(ids).toList();
  if (ids.isEmpty ||
      cards.length != ids.length ||
      cards.any((c) => c.isSection || c.sectionId.isNotEmpty || !d.canTransformCard(c)) ||
      !d.editable(d.activeLayer)) {
    throw StateError(l10n.studyLocked);
  }
  if (!d.canAddObjects()) throw StateError(l10n.studyCardLimit);
  final bounds = cards.map((c) => c.visualBounds).reduce((a, b) => a.expandToInclude(b));
  if (bounds.width > 99940 || bounds.height > 99900) {
    throw StateError(l10n.studyCardLimit);
  }
  final frame = StudyCard(
    id: studyId(),
    layer: d.activeLayer,
    type: 'text',
    title: title,
    sectionColor: const [
      0xff5386b2,
      0xff5a9279,
      0xff9a71b5,
      0xffb88440,
    ][d.cards.where((c) => c.isSection).length % 4],
    rect: bounds.inflate(28),
  );
  d.checkpoint();
  for (final c in cards) {
    c.sectionId = frame.id;
  }
  d.cards.insert(0, frame);
  d.changed();
  return frame;
}

Future<Map<String, dynamic>> _selection(CanvasActionRegistry r) async {
  final scope = r.scope, d = r.document, s = r.selection;
  if (!s.matches(scope, d) || !await scope.mount.flush() || !s.matches(scope, d) || d.baseHash.isEmpty) {
    throw StateError(l10n.studySelectionChanged);
  }
  final cards = sectionGraph(d, s.ids);
  return {
    'library': scope.widget.api.session.libraryId,
    'source': s.canvasId,
    'source_base': d.baseHash,
    'cards': cards.toList(),
    'ink': [
      for (final id in s.strokes)
        if (d.strokeById(id)?.anchor.isEmpty == true) id,
    ],
  };
}

Future<void> _copy(CanvasActionRegistry r, bool cut) async {
  final data = await _selection(r);
  final text = _prefix + jsonEncode({...data, 'token': studyId()});
  await Clipboard.setData(ClipboardData(text: text));
  ClipboardAvailability.copied();
  _liveCut = cut ? text : null;
  if (r.scope.mounted) {
    r.scope.toast(cut ? l10n.canvasPendingCut : l10n.canvasCopyDone);
  }
}

Future<void> _send(CanvasActionRegistry r, bool move) async {
  final scope = r.scope;
  final target = await showDialog<String>(context: scope.context, builder: (_) => _Destination(scope, move));
  if (target == null || !r.selection.matches(scope, r.document)) return;
  final request = await _selection(r);
  await _transfer(scope, {...request, 'target': target, 'move': move});
}

/// Returns false only for ordinary text so malformed internal bundles are
/// never pasted into a note or interpreted as an instruction to move cards.
Future<bool> pasteGraph(CanvasScope scope, String text, Offset? at) async {
  if (!text.startsWith(_prefix)) return false;
  if (text.length > 5 << 20) throw const FormatException();
  final data = jsonDecode(text.substring(_prefix.length)) as Map;
  if (data['library'] != scope.widget.api.session.libraryId) {
    throw StateError(l10n.studySelectionChanged);
  }
  final d = scope.document!;
  final target = scope.widget.canvasId;
  final edit = d.edit;
  if (!await scope.mount.flush() || !scope.mounted || d != scope.document || edit != d.edit) {
    throw StateError(l10n.studySelectionChanged);
  }
  final cards = (data['cards'] as List).cast<String>().toSet(),
      ink = (data['ink'] as List).cast<String>().toSet();
  final move = _liveCut == text;
  final center = at ?? scope.viewport.visibleWorld.center;
  if (data['source'] == target) {
    if (d.baseHash != data['source_base']) {
      throw StateError(l10n.studySelectionChanged);
    }
    final e = scope.edits;
    e.clearSelection();
    e.selection.addAll(cards);
    e.detail.strokeIds.addAll(ink);
    if (move) {
      final bounds = e.boundsOfSelection();
      if (bounds == null || !d.canRotateSelection(cards, ink)) {
        throw StateError(l10n.studyLocked);
      }
      final session = StudyTransformSession(d, cards, ink, pivot: bounds.center)
        ..preview(translation: center - bounds.center);
      session.commit();
      session.dispose();
    } else {
      e.duplicateSelection(offset: at == null ? null : center - e.boundsOfSelection()!.center);
    }
    e.refreshSelection();
  } else {
    await _transfer(scope, {
      'source': data['source'],
      'source_base': data['source_base'],
      'target': target,
      'target_base': d.baseHash,
      'cards': cards.toList(),
      'ink': ink.toList(),
      'move': move,
      'layer': d.activeLayer,
      'at': {'x': center.dx, 'y': center.dy},
    });
  }
  if (move) _liveCut = null;
  return true;
}

Future<void> _transfer(CanvasScope scope, Map<String, dynamic> request) async {
  final e = scope.edits;
  if (e.selectionBusy) return;
  final d = scope.document!, active = scope.widget.canvasId, edit = d.edit;
  scope.update(() => e.selectionBusy = true);
  try {
    request.remove('library');
    final result = await scope.widget.api.transferSelection(active, request);
    if (!scope.mounted || scope.document != d) return;
    if (result['retained'] == true) scope.toast(l10n.canvasMovePartial);
    final key = request['undo'] ?? result['receipt'];
    if (d.edit != edit) throw StateError(l10n.studySelectionChanged);
    if (result['target'] == active || request['move'] == true || request['undo'] != null) {
      final data = await scope.widget.load() as Map;
      if (!scope.mounted || scope.document != d || d.edit != edit) {
        throw StateError(l10n.studySelectionChanged);
      }
      e.clearSelection();
      await scope.repository.loadDocument(
        synced: data,
        targeted: true,
        replacingSeed: edit,
        preserveHistory: true,
      );
      if (!scope.mounted) return;
      if (result['target'] == active && request['undo'] == null) {
        e.selection.addAll((result['cards'] as List).cast<String>());
        e.refreshSelection();
      }
    }
    final current = scope.document!;
    if (request['undo'] != null) {
      current.removeReceiptUndo(key);
    } else {
      current.addReceiptUndo(key, DateTime.now().microsecondsSinceEpoch, () async {
        if (!scope.mounted || !await scope.mount.flush() || !scope.mounted) {
          return;
        }
        try {
          await _transfer(scope, {'undo': key});
        } catch (_) {
          if (scope.mounted) scope.toast(l10n.studySelectionChanged);
        }
      });
      if (result['target'] != active && result['retained'] != true) {
        scope.toast(l10n.commonSaved);
      }
    }
    scope.update(() {});
  } finally {
    if (scope.mounted) scope.update(() => e.selectionBusy = false);
  }
}

class _Destination extends StatefulWidget {
  const _Destination(this.scope, this.move);
  final CanvasScope scope;
  final bool move;
  @override
  State<_Destination> createState() => _DestinationState();
}

class _DestinationState extends State<_Destination> {
  final rows = <Map>[];
  bool loading = false, more = true, failed = false;
  int version = 0;
  String query = '';
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final token = ++version;
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final page =
          await widget.scope.widget.api.listCanvases(query: query, offset: rows.length, limit: 40) as List;
      if (!mounted || token != version) return;
      rows.addAll(page.cast<Map>());
      more = page.length == 40;
    } catch (_) {
      if (token == version) failed = true;
    } finally {
      if (mounted && token == version) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final results = rows.where((r) => r['id'] != widget.scope.widget.canvasId);
    return Dialog(
      insetPadding: const EdgeInsets.all(Space.lg),
      child: SizedBox(
        width: 440,
        height: 480,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.sm, 0),
              child: Row(
                children: [
                  FabricBadge(
                    widget.move ? Icons.drive_file_move : Icons.copy,
                    cs.secondaryContainer,
                    cs.onSecondaryContainer,
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Text(
                      widget.move ? l10n.canvasMoveTo : l10n.canvasCopyTo,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(Space.md),
              child: TextField(
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search, size: 18),
                  hintText: l10n.canvasJump,
                ),
                onChanged: (v) {
                  query = v;
                  rows.clear();
                  _load();
                },
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                children: [
                  for (final row in results)
                    ListTile(
                      leading: const Icon(Icons.dashboard_outlined, size: 16),
                      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
                      title: Text(row['title'] as String, maxLines: 2, overflow: TextOverflow.ellipsis),
                      onTap: () => Navigator.pop(context, row['id']),
                    ),
                  if (loading)
                    const LinearProgressIndicator()
                  else if (more || failed)
                    TextButton(
                      onPressed: _load,
                      child: Text(failed ? l10n.commonRetry : l10n.studySelectionMore),
                    )
                  else if (results.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(Space.xl),
                      child: Text(
                        l10n.canvasNoDestination,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
