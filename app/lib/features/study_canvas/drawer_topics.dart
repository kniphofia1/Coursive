import 'dart:convert';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import 'canvas_ports.dart';
import 'study_citations.dart';
import 'study_document.dart';

// Compare stable source coordinates. The same selection may acquire a new
// temporary chip ID or a different field order after a save and reload.
String _focus(Iterable items) => jsonEncode([
  for (final c in items.whereType<Map>())
    [
      c['kind'],
      c['object_id'],
      c['path'],
      c['quote'],
      if (c['anchor'] case final Map anchor)
        for (final key in [
          'objectId',
          'document_id',
          'quote',
          'page',
          'start',
          'end',
          'region',
          'time_start_ms',
          'time_end_ms',
        ])
          anchor[key],
      if (c['kind'] == 'region') c['id'],
    ],
]);

String topicFor(List<Map<String, dynamic>> history, List selection, Object? ambient, String question, String id) {
  if (history.isEmpty ||
      RegExp(r'^(换个话题|另一个问题|新问题|换个问题|new topic\b)', caseSensitive: false).hasMatch(question.trimLeft())) {
    return id;
  }
  final prev = history.last;
  final topic = prev['topicId'] ?? prev['id'];
  for (final t in history.reversed) {
    if ((t['topicId'] ?? t['id']) != topic) break;
    final chips = t['chips'] as List? ?? const [];
    if (selection.isNotEmpty && chips.isNotEmpty) return _focus(selection) == _focus(chips) ? topic : id;
    if (selection.isEmpty && ambient != null && t['ambient_focus'] != null) {
      return _focus([ambient]) == _focus([t['ambient_focus']]) ? topic : id;
    }
  }
  if (selection.isNotEmpty) return id;
  return topic;
}

List<Map<String, dynamic>> topicTurns(List<Map<String, dynamic>> history) {
  final topic = history.lastOrNull?['topicId'];
  if (topic == null) return [];
  return history
      .where(
        (t) =>
            t['topicId'] == topic &&
            t['state'] == 'done' &&
            t['digest'] != true &&
            t['result']?['recovery_action'] == null,
      )
      .toList();
}

String archiveMarkdown(Iterable<Map> selected) => selected
    .map(
      (t) =>
          '<details>\n<summary>${const HtmlEscape().convert(t['question'])}</summary>\n\n${t['answer']}\n\n</details>',
    )
    .join('\n\n');

mixin DrawerTopics<W extends StatefulWidget> on CanvasDrawerBase<W> {
  @override
  Widget topicActions() {
    final group = topicTurns(turns);
    if (group.length < 2 || busy) return const SizedBox.shrink();
    final passage = group
        .expand((t) => (t['chips'] as List? ?? []).whereType<Map>())
        .any((c) => c['kind'] == 'passage');
    return Align(
      alignment: Alignment.centerLeft,
      child: PopupMenuButton<String>(
        onSelected: (action) => _extract(group, action),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'card', child: Text(l10n.drawerDigestCard)),
          if (passage) PopupMenuItem(value: 'note', child: Text(l10n.drawerDigestNote)),
          PopupMenuItem(value: 'archive', child: Text(l10n.drawerArchive)),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Text(l10n.drawerExtract(group.length), style: Theme.of(context).textTheme.labelMedium),
        ),
      ),
    );
  }

  Future<void> _extract(List<Map<String, dynamic>> group, String action) async {
    final doc = owner.document;
    if (doc == null || busy || !doc.editable(doc.activeLayer) || group.first['topicId'] != turns.lastOrNull?['topicId']) {
      return;
    }
    final selected = group.toSet();
    String body;
    final sources = <Map>[...group];
    if (action == 'archive') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, refresh) => AlertDialog(
            title: Text(l10n.drawerArchive),
            content: SizedBox(
              width: 420,
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final t in group)
                    CheckboxListTile(
                      value: selected.contains(t),
                      title: Text(t['question']),
                      onChanged: (v) => refresh(() {
                        if (v == true) {
                          selected.add(t);
                        } else {
                          selected.remove(t);
                        }
                      }),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
              FilledButton(
                onPressed: selected.isEmpty ? null : () => Navigator.pop(ctx, true),
                child: Text(l10n.commonSave),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;
      sources.removeWhere((t) => !selected.contains(t));
      body = archiveMarkdown(sources);
    } else {
      final count = turns.length;
      await send(preset: l10n.drawerExtractRequest, intent: 'digest');
      if (!mounted ||
          turns.length != count + 1 ||
          turns.last['state'] != 'done' ||
          turns.last['digest'] != true ||
          turns.last['result']?['recovery_action'] != null) {
        return;
      }
      sources.add(turns.last);
      body = studyCanvasAnswer(turns.last['answer']);
    }
    if (!mounted ||
        doc != owner.document ||
        !doc.editable(doc.activeLayer) ||
        !doc.canAddObjects() ||
        body.trim().isEmpty ||
        owner.repository.persistence.remotePending) {
      return;
    }
    final anchors = <String, StudyAnchor>{
      for (final turn in sources)
        for (final a in studyAnswerSources(turn, doc.cards, canvas)) jsonEncode(a.json()): a,
    }.values.take(24).toList();
    final note = action == 'note';
    final original = anchors.isEmpty ? null : doc.cardById(anchors.first.objectId);
    if (note && original == null) {
      owner.toast(l10n.studyEvidenceMissing);
      return;
    }
    // The active drawer ID is reused by New chat. Record just the selected
    // questions and answers under a stable ID, excluding drafts and uploads.
    final archive = 'topic-${studyId()}';
    final history = sources.where((t) => t['digest'] != true).toList();
    final back = Uri(
      scheme: 'coursive',
      host: 'discussion',
      pathSegments: [canvas, archive, group.first['topicId']],
      queryParameters: {'turn': history.map((t) => t['id'] as String).toList()},
    );
    body += '\n\n[${l10n.drawerReturnTopic}]($back)';
    if (utf8.encode(body).length > 800000) {
      owner.toast(l10n.studyCardLimit);
      return;
    }
    try {
      await api.saveStudyConversation(workspace, archive, {
        'id': archive,
        'version': 2,
        'revision': 0,
        'context_scope': 'selected',
        'turns': [
          for (final t in history)
            {
              for (final key in ['id', 'topicId', 'question', 'answer', 'state']) key: t[key],
            },
        ],
      });
    } catch (error) {
      if (mounted) owner.toast(l10n.studyConversationSaveFailed('$error'));
      return;
    }
    if (!mounted ||
        doc != owner.document ||
        !doc.editable(doc.activeLayer) ||
        owner.repository.persistence.remotePending ||
        !doc.canAddObjects()) {
      return;
    }
    final title = (sources.first['question'] as String).characters.take(60).toString();
    final card = StudyCard(
      id: studyId(),
      type: 'text',
      layer: doc.activeLayer,
      title: title,
      rect: owner.drawer.placeNear(original?.visualBounds, Size(note ? 320 : 540, note ? 180 : 520)),
      format: 'markdown',
      text: body,
      sources: anchors,
      generation: note ? 'markdown-annotation' : '',
    );
    doc.checkpoint();
    doc.cards.add(card);
    if (note) owner.scene.setCardCollapsed(card, true);
    doc.changed();
    owner.drawer.revealCard(card);
    if (!await owner.mount.flush() && mounted) owner.toast(l10n.studySaveFailed);
  }
}
