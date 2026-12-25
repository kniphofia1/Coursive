import 'package:flutter/widgets.dart';

import '../chat/chat_canvas_actions.dart';
import 'canvas_ports.dart';
import 'study_ui_fabric_bridge.dart';
import 'study_card.dart';
import 'study_content.dart';
import 'study_evidence.dart';

class CanvasChatActions implements ChatCanvasActions {
  const CanvasChatActions(this.owner);
  final CanvasScope owner;

  @override
  void placeChatCards(List objects) => owner.bars.placeChatCards(objects);

  @override
  bool hasChatCard(String path) => owner.bars.hasChatCard(path);

  @override
  String attachmentUrl(String id) =>
      owner.widget.api.studyAttachmentUrl(owner.widget.apiWorkspace, id);

  @override
  String? deskDraftState(String taskId) => owner.desk.deskDrafts
      .where((d) => d['id'] == taskId)
      .firstOrNull?['decision']?['state'] as String?;

  @override
  bool hasCard(Object? cardId) =>
      owner.document?.cards.any((c) => c.id == cardId) ?? false;

  @override
  void decideDesk(String taskId, String decision) =>
      owner.desk.decideDesk(taskId, decision);

  @override
  void revealCardById(Object? cardId) {
    final card = owner.document?.cards.where((c) => c.id == cardId).firstOrNull;
    if (card != null) owner.drawer.revealCard(card);
  }

  @override
  StudyCard? pinnedCard(Map turn, String conversation, List history) =>
      owner.drawer.pinnedCard(turn, conversation, history);

  @override
  void pinAnswer(Map turn, String conversation) =>
      owner.drawer.pinAnswer(turn, conversation);

  @override
  void revealCard(StudyCard card) => owner.drawer.revealCard(card);

  @override
  Widget? resolveFabricRef(String kind, String id) => canvasFabricRef(owner, kind, id);

  @override
  void seekRecording(int seconds) {
    final lecture = owner.widget.player?.lectureId;
    if (lecture != null) owner.evidence.showCanvasRecording(lecture, seconds * 1000, play: true);
  }

  @override
  void followEvidence(Map ref) => owner.evidence.followEvidence(ref);

  @override
  void focusSource(StudyAnchor anchor) => owner.evidence.focusSource(anchor);

  @override
  Widget citationMark(Map evidence, int number) =>
      CanvasCitationMark(owner: owner, evidence: evidence, number: number);

  @override
  Widget provenance({
    required List<Map> evidence,
    required List suggestions,
    Widget? trailing,
    required ValueChanged<String> onFollowup,
  }) => CanvasProvenance(
    owner: owner,
    evidence: evidence,
    suggestions: suggestions,
    trailing: trailing,
    onFollowup: onFollowup,
  );
}
