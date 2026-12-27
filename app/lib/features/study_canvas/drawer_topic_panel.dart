import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'study_citations.dart';
import 'study_document.dart';

enum TopicTarget { card, note, archive }

List<StudyAnchor> topicSources(Iterable<Map> rows, StudyDocument doc, String canvas) {
  final seen = <String>{};
  final anchors = <StudyAnchor>[];
  for (final row in rows) {
    for (final anchor in studyAnswerSources(row, doc.cards, canvas)) {
      // A selected quote and its citation can carry different temporary IDs.
      final key = anchor.end > anchor.start
          ? jsonEncode([anchor.objectId, anchor.page, anchor.start, anchor.end, anchor.quote])
          : jsonEncode(anchor.json());
      if (seen.add(key)) anchors.add(anchor);
      if (anchors.length == 24) return anchors;
    }
  }
  return anchors;
}

StudyCard? topicPassage(Iterable<Map> rows, StudyDocument doc) {
  for (final turn in rows) {
    for (final chip in (turn['chips'] as List? ?? const []).whereType<Map>()) {
      if (chip['kind'] != 'passage') continue;
      final card = doc.cardById('${chip['object_id'] ?? chip['anchor']?['objectId'] ?? ''}');
      if (card != null && doc.visible(card.layer)) return card;
    }
  }
  return null;
}

/// The host summarizes the full topic. Only a verbatim local archive can
/// filter turns; switching to summary mode always previews the full set.
class DrawerTopicPanel extends StatefulWidget {
  const DrawerTopicPanel({
    super.key,
    required this.group,
    required this.doc,
    required this.canvas,
    required this.save,
    required this.stop,
  });

  final List<Map<String, dynamic>> group;
  final StudyDocument doc;
  final String canvas;
  final Future<bool> Function(TopicTarget target, List<Map<String, dynamic>> rows, VoidCallback saving) save;
  final VoidCallback stop;

  @override
  State<DrawerTopicPanel> createState() => _DrawerTopicPanelState();
}

class _DrawerTopicPanelState extends State<DrawerTopicPanel> {
  TopicTarget _target = TopicTarget.card;
  late final _selected = widget.group.toSet();
  bool _busy = false, _saving = false;
  String? _error;

  void _toggle(Map<String, dynamic> row) {
    setState(() {
      if (!_selected.remove(row)) _selected.add(row);
      _error = null;
    });
  }

  Future<void> _confirm(List<Map<String, dynamic>> rows) async {
    if (_busy || rows.isEmpty) return;
    setState(() {
      _busy = true;
      _saving = _target == TopicTarget.archive;
      _error = null;
    });
    try {
      final saved = await widget.save(_target, rows, () {
        if (mounted) setState(() => _saving = true);
      });
      if (mounted) Navigator.pop(context, saved);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = errorText(error, fallback: _saving ? l10n.drawerSaveFailed : l10n.drawerPanelFailed);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tt = theme.textTheme;
    final archive = _target == TopicTarget.archive;
    final rows = archive ? widget.group.where(_selected.contains).toList() : widget.group;
    final anchors = topicSources(rows, widget.doc, widget.canvas);
    final hasPassage = topicPassage(widget.group, widget.doc) != null;
    final labels = {
      TopicTarget.card: l10n.drawerPanelCard,
      TopicTarget.note: l10n.drawerPanelNote,
      TopicTarget.archive: l10n.drawerPanelArchive,
    };
    final hint = switch (_target) {
      TopicTarget.card => l10n.drawerPanelCardHint,
      TopicTarget.note => l10n.drawerPanelNoteHint,
      TopicTarget.archive => l10n.drawerPanelArchiveHint,
    };
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        key: const ValueKey('drawer-topic-panel'),
        insetPadding: const EdgeInsets.all(Space.lg),
        shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.xl)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 660),
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: Space.md,
              children: [
                Row(
                  spacing: Space.sm,
                  children: [
                    FabricBadge(Icons.auto_awesome_outlined, cs.primaryContainer, cs.onPrimaryContainer),
                    Expanded(child: Text(l10n.drawerExtract(widget.group.length), style: tt.titleMedium)),
                  ],
                ),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: Space.sm,
                      children: [
                        SegmentedButton<TopicTarget>(
                          showSelectedIcon: false,
                          expandedInsets: EdgeInsets.zero,
                          style: SegmentedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                            textStyle: tt.labelMedium,
                          ),
                          segments: [
                            for (final entry in labels.entries)
                              ButtonSegment(
                                value: entry.key,
                                enabled: entry.key != TopicTarget.note || hasPassage,
                                tooltip: entry.key == TopicTarget.note && !hasPassage
                                    ? l10n.drawerPanelNoteDisabled
                                    : entry.value,
                                label: Text(entry.value, maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                          ],
                          selected: {_target},
                          onSelectionChanged: _busy
                              ? null
                              : (selected) => setState(() {
                                  _target = selected.single;
                                  _error = null;
                                }),
                        ),
                        Text(hint, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                        Text('${l10n.drawerPanelPreview} · ${rows.length}', style: tt.labelLarge),
                        for (final row in widget.group) _preview(context, row, archive),
                        Text('${l10n.drawerPanelSources} · ${anchors.length}', style: tt.labelLarge),
                        if (anchors.isEmpty)
                          Text(
                            l10n.drawerPanelNoSources,
                            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        for (final anchor in anchors) _source(context, anchor),
                      ],
                    ),
                  ),
                ),
                if (_error != null) Text(_error!, style: tt.bodySmall?.copyWith(color: cs.error)),
                if (_busy) ...[
                  const LinearProgressIndicator(),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _saving ? l10n.drawerPanelSaving : l10n.drawerPanelProgress,
                          style: tt.labelLarge,
                        ),
                      ),
                      if (!_saving) TextButton(onPressed: widget.stop, child: Text(l10n.commonStop)),
                    ],
                  ),
                ] else
                  OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: Space.sm,
                    children: [
                      TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
                      FilledButton(
                        onPressed: rows.isEmpty ? null : () => _confirm(rows),
                        child: Text(switch (_target) {
                          TopicTarget.card => l10n.drawerDigestCard,
                          TopicTarget.note => l10n.drawerDigestNote,
                          TopicTarget.archive => l10n.commonSave,
                        }),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, Map<String, dynamic> row, bool archive) {
    final theme = Theme.of(context);
    final active = !archive || _selected.contains(row);
    final cs = theme.colorScheme;
    final answer = studyPlainAnswer('${row['answer'] ?? ''}')
        .replaceAll(RegExp(r'^~~~[^\n]*|^```[^\n]*', multiLine: true), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return Material(
      color: active ? cs.surfaceContainerLow : cs.surface,
      shape: fabricSurface(context, radius: Corners.md).shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: !archive || _busy ? null : () => _toggle(row),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
          child: Row(
            spacing: Space.sm,
            children: [
              if (archive)
                Checkbox(
                  key: ValueKey('drawer-archive-${row['id']}'),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  visualDensity: VisualDensity.compact,
                  value: active,
                  onChanged: _busy ? null : (_) => _toggle(row),
                ),
              Expanded(
                child: Column(
                  spacing: Space.xs,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '${row['question']}',
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: active ? cs.onSurface : cs.onSurfaceVariant,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      answer,
                      style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _source(BuildContext context, StudyAnchor anchor) {
    final theme = Theme.of(context);
    final title = widget.doc.cardById(anchor.objectId)?.title ?? '';
    final label = [
      title.isEmpty ? l10n.studySourceShow : title,
      if (anchor.page > 0) 'P${anchor.page}',
      if (anchor.quote.isNotEmpty) '“${anchor.quote}”',
    ].join(' · ');
    return Row(
      spacing: Space.sm,
      children: [
        Icon(Icons.link_rounded, size: 16, color: theme.colorScheme.primary),
        Expanded(
          child: Text(label, style: theme.textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }
}
