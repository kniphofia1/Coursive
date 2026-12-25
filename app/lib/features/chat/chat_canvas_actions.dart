import 'package:flutter/widgets.dart';

import '../study_canvas/study_card.dart';
import '../study_canvas/study_content.dart';

abstract interface class ChatCanvasActions {
  void placeChatCards(List objects);
  bool hasChatCard(String path);
  String attachmentUrl(String id);
  String? deskDraftState(String taskId);
  bool hasCard(Object? cardId);
  void decideDesk(String taskId, String decision);
  void revealCardById(Object? cardId);
  StudyCard? pinnedCard(Map turn, String conversation, List history);
  void pinAnswer(Map turn, String conversation);
  void revealCard(StudyCard card);
  Widget? resolveFabricRef(String kind, String id);
  void seekRecording(int seconds);
  void followEvidence(Map ref);
  void focusSource(StudyAnchor anchor);
  Widget citationMark(Map evidence, int number);
  Widget provenance({
    required List<Map> evidence,
    required List suggestions,
    Widget? trailing,
    required ValueChanged<String> onFollowup,
  });
}
