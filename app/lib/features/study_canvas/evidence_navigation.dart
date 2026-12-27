import 'package:flutter/material.dart';

import 'study_document.dart';

/// Where a citation points on the canvas, in world coordinates.
class EvidenceView {
  const EvidenceView(this.card, this.rects, {this.page = 0}) : problem = null;
  const EvidenceView.invalid(this.problem)
    : card = null,
      rects = const [],
      page = 0;
  final StudyCard? card;

  /// Text lines, a region or ink bounds; empty means the whole card.
  final List<Rect> rects;

  /// A PDF page the card is not showing.
  final int page;

  /// Why the citation cannot be followed; null when it can.
  final String? problem;

  Rect? get bounds =>
      rects.isEmpty ? card?.rect : rects.reduce((a, b) => a.expandToInclude(b));
}

/// Retains the reading position when viewport culling unmounts a card.
class MarkdownScroll extends ScrollController {
  MarkdownScroll() : super(keepScrollOffset: false);
  double _saved = 0;
  bool hadScrollRange = false;
  // Replacing the card wrapper can attach its new position in the same
  // frame, before the old position has detached and saved its pixels.
  @override
  double get initialScrollOffset =>
      hasClients && positions.last.hasPixels ? positions.last.pixels : _saved;
  double get readingOffset => initialScrollOffset;
  @override
  void detach(ScrollPosition position) {
    if (position.hasPixels) _saved = position.pixels;
    if (position.hasContentDimensions) hadScrollRange = position.maxScrollExtent > position.minScrollExtent;
    super.detach(position);
  }

  void restore(double offset) {
    _saved = offset;
    if (hasClients && position.hasContentDimensions) {
      jumpTo(offset.clamp(position.minScrollExtent, position.maxScrollExtent));
    }
  }
}

/// A view left by following a citation.
class EvidenceReturnPoint {
  EvidenceReturnPoint({
    required this.camera,
    required this.zoom,
    required this.selection,
    required this.reading,
    this.focus,
    this.thread,
    this.readerId,
    this.scroll,
    this.region,
    this.origin,
  });
  /// In-canvas navigation retains the source canvas, card, link and quote.
  final StudyAnchor? origin;
  final Offset camera;
  final double zoom;
  final Set<String> selection;
  final Map<String, double> reading;

  /// The conversation and reader to restore after following a source.
  final String? thread, readerId;
  final double? scroll;

  /// A lassoed region, kept so the learner can ask about it again.
  final ({
    Rect region,
    Rect? bounds,
    List<Offset> polygon,
    StudySelection detail,
  })?
  region;

  /// What had keyboard focus, such as the outline item being edited.
  final FocusNode? focus;

  /// The PDF page a card showed before navigation turned it, and the page
  /// navigation turned it to.
  String? card;
  int shownPage = 0;
  ({int page, String path, String text, List<Map> boxes, double aspect})? page;

  /// The video navigation paused, its earlier time and the time it went to.
  String? video;
  int videoBefore = 0, videoAt = 0;
}
