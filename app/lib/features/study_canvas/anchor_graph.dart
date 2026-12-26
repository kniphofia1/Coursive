import 'dart:convert';
import 'dart:ui';
import '../../core/locator.dart';
export '../../core/locator.dart';

import 'study_card.dart';
import 'study_content.dart';

abstract interface class PassageView {
  Locator? passageAt(Offset world);
  Rect? passageRect(Locator point);
}

class AnchorGraph {
  final _out = <String, List<AnchorLink>>{}, _in = <String, List<AnchorLink>>{};
  Iterable<AnchorLink> outgoing(String id) => _out[id] ?? const [];
  Iterable<AnchorLink> backlinks(String id) => _in[id] ?? const [];

  AnchorGraph(Iterable<StudyCard> cards, {String canvasId = '',Iterable<StudyConnection> connections=const []}) {
    final ids = cards.map((c) => c.id).toSet();
    bool local(Locator l) => l.canvasId.isEmpty || l.canvasId == canvasId;
    void add(AnchorLink edge) {
      if (local(edge.source) && ids.contains(edge.source.card)) {
        (_out[edge.source.card] ??= []).add(edge);
      }
      if (local(edge.target) && ids.contains(edge.target.card)) {
        (_in[edge.target.card] ??= []).add(edge);
      }
    }

    for(final link in connections){
      if(link.anchorLink case final edge?)add(edge);
    }
    for (final card in cards) {
      for (final raw in card.anchorLinks) {
        final edge = AnchorLink.read(raw);
        if (edge != null && edge.source.card == card.id && local(edge.source)) {
          add(edge);
        }
      }
    }
    for (final card in cards.where((c) => c.derivedAsideCard)) {
      for (final a in card.sources) {
        if (a.objectId.isEmpty || a.objectId == card.id) continue;
        final from = Locator.legacy(a);
        if (backlinks(card.id).any(
          (e) =>
              e.source.card == from.card &&
              e.source.start == from.start &&
              e.source.page == from.page,
        )) {
          continue;
        }
        final title = card.title.isEmpty ? card.text : card.title;
        add(
          AnchorLink(
            'legacy:${jsonEncode([card.id, a.id])}',
            from,
            Locator.read({'kind': 'card', 'card': card.id})!,
            AnchorRelation.expand,
            title.split('\n').first,
            legacy: true,
          ),
        );
      }
    }
  }
}
