import 'canvas_ports.dart';
import '../../l10n/l10n.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'study_document.dart';
import 'study_paper_reader.dart';

mixin StudyPaperFocus on MaterialReaderBase {
  @override
  Widget paperReader(StudyDocument d, StudyCard card, Widget body) {
    final paged = card.type == 'pdfdoc';
    final native = paged && inlinePDF;
    final page = paged ? math.max(1, card.page) : 1;
    final count = paged ? math.max(page, card.pageCount) : 1;

    Future<Map> read(int number) async {
      if (!paged) return {'text': card.text};
      return await canvasScope.edits.loadPDFPage(card, number) as Map;
    }

    bool active() => mounted && document == d && d.cards.contains(card) && focusedMaterial?.id == card.id;

    return StudyPaperReader(
      key: ValueKey('study-paper-reader/${card.id}'),
      body: body,
      page: page,
      count: count,
      read: (number) async => (await read(number))['text'] as String? ?? '',
      navigation: (query, first) async {
        if (native) {
          final state = pdfBodies[card.id]?.currentState;
          if (state == null) throw FormatException(l10n.pdfDockChanged);
          return (await state.opening).navigation(query, first);
        }
        if (query.isEmpty) return {'items': [], 'next': 0};
        final text = (await read(first))['text'] as String? ?? '';
        final match = RegExp(RegExp.escape(query), caseSensitive: false).firstMatch(text);
        return {
          'items': [
            if (match != null)
              {
                'page': first,
                'title': text.substring(math.max(0, match.start - 36), math.min(text.length, match.end + 60)),
              },
          ],
          'next': first < count ? first + 1 : 0,
        };
      },
      jump: (number) async {
        if (!active() || !paged) return;
        if (native) {
          final dock = pdfBodies[card.id]?.currentState?.reader.currentState;
          if (dock == null || !dock.jumpToPage(number)) {
            throw FormatException(l10n.pdfDockChanged);
          }
        } else {
          final data = await read(number);
          if (!active() || card.page != page) return;
          card
            ..path = data['file'] as String
            ..text = data['text'] as String
            ..textBoxes = (data['boxes'] as List? ?? const []).cast<Map>()
            ..pageAspect = (data['width'] as num) / (data['height'] as num);
        }
        if (card.page != number) {
          card.page = number;
          d.changed();
        }
      },
      useSelection: (number, range, quote, ask) async {
        if (quote.length > 1500) {
          throw FormatException(l10n.studyPaperExcerptLimit);
        }
        final actualPage = paged ? number : math.max(1, card.page);
        final query = <String, dynamic>{
          'objects': [card.id],
          'object_pages': {card.id: actualPage},
          'include_video': false,
          'selection': {'object_id': card.id, 'start': range.start, 'end': range.end},
        };
        final anchors = await canvasScope.edits.selectionSources(query);
        final a = anchors.singleOrNull;
        if (!active() ||
            (paged && card.page != number) ||
            !d.editable(card.layer) ||
            a == null ||
            a.objectId != card.id ||
            a.kind != 'pdf' ||
            a.page != actualPage ||
            a.start != range.start ||
            a.end != range.end ||
            a.quote != quote) {
          throw FormatException(l10n.studySelectionChanged);
        }
        if (ask) {
          await canvasScope.drawer.startConversation(beside: card, passageAnchor: a, sourceQuery: query);
          return;
        }
        if (!d.canAddObjects()) throw FormatException(l10n.studyCardLimit);
        d.checkpoint();
        d.cards.add(
          StudyCard(
            id: studyId(),
            type: 'text',
            layer: card.layer,
            rect: canvasScope.drawer.placeNear(card.visualBounds, const Size(360, 200)),
            title: l10n.studyExcerpt,
            text: quote,
            sources: [a],
          ),
        );
        d.changed();
      },
    );
  }
}
