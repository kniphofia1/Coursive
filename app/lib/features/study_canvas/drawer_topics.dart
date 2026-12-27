import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import 'drawer_topic_panel.dart';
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

String topicFor(
  List<Map<String, dynamic>> history,
  List selection,
  Object? ambient,
  String question,
  String id,
) {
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
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        style: TextButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: Space.md),
          minimumSize: const Size(0, 36),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: Theme.of(context).textTheme.labelMedium,
        ),
        onPressed: () => _openPanel(group),
        icon: const Icon(Icons.auto_awesome_outlined, size: 16),
        label: Text(l10n.drawerExtract(group.length)),
      ),
    );
  }

  Future<void> _openPanel(List<Map<String, dynamic>> group) async {
    final doc = owner.document;
    if (doc == null || busy) return;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => DrawerTopicPanel(
        group: group,
        doc: doc,
        canvas: canvas,
        stop: () {
          if (mounted && busy) stop();
        },
        save: (target, rows, saving) => _extract(doc, rows, target, saving),
      ),
    );
    if (mounted && saved != null) {
      owner.toast(
        saved ? l10n.drawerPanelSaved : l10n.studySaveFailed,
        kind: saved ? ToastKind.success : ToastKind.warning,
      );
    }
  }

  Future<bool> _extract(
    StudyDocument doc,
    List<Map<String, dynamic>> group,
    TopicTarget target,
    VoidCallback saving,
  ) async {
    final layer = doc.activeLayer;
    void checkDestination() {
      if (!mounted ||
          doc != owner.document ||
          layer != doc.activeLayer ||
          !doc.editable(layer) ||
          owner.repository.persistence.remotePending ||
          !group.every(turns.contains) ||
          group.first['topicId'] != turns.lastOrNull?['topicId']) {
        throw UserFacingError(l10n.studySelectionChanged);
      }
      if (!doc.canAddObjects()) throw UserFacingError(l10n.studyCardLimit);
    }

    checkDestination();
    if (busy) throw UserFacingError(l10n.drawerBusy);
    final sources = <Map>[...group];
    String body;
    if (target == TopicTarget.archive) {
      body = archiveMarkdown(sources);
    } else {
      final count = turns.length;
      await send(preset: l10n.drawerExtractRequest, intent: 'digest');
      if (!mounted ||
          turns.length != count + 1 ||
          turns.last['state'] != 'done' ||
          turns.last['digest'] != true ||
          turns.last['result']?['recovery_action'] != null) {
        throw UserFacingError(l10n.drawerPanelFailed);
      }
      sources.add(turns.last);
      body = studyCanvasAnswer(turns.last['answer']);
    }
    checkDestination();
    if (body.trim().isEmpty) throw UserFacingError(l10n.drawerPanelFailed);
    final anchors = topicSources(sources, doc, canvas);
    final note = target == TopicTarget.note;
    final original = note
        ? topicPassage(group, doc)
        : anchors.isEmpty
        ? null
        : doc.cardById(anchors.first.objectId);
    if (note && original == null) throw UserFacingError(l10n.studyEvidenceMissing);
    saving();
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
      throw UserFacingError(l10n.studyCardLimit);
    }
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
    checkDestination();
    if (note && topicPassage(group, doc) != original) throw UserFacingError(l10n.studyEvidenceMissing);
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
    return owner.mount.flush();
  }
}
