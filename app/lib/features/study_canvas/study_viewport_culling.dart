import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'canvas_ink_pictures.dart';
import 'study_document.dart';

const _richTextWeightLimit = 16000;

/// Short-circuit on string lengths so estimating typesetting work never parses Markdown.
bool studyDenseScene(StudyDocument document) {
  if (document.cards.length >= 32 || document.strokes.length >= 512) {
    return true;
  }
  var weight = 0;
  for (final card in document.cards) {
    if (card.collapsed || !document.visible(card.layer)) continue;
    if (card.markdownReader) {
      weight += card.text.length;
    } else if (card.generated) {
      for (final block in card.blocks) {
        weight += block.text.length;
        if (block.type == 'table') weight += 96 * block.rows.length;
        if (block.type == 'math') weight += 256;
        if (weight >= _richTextWeightLimit) return true;
      }
    }
    if (weight >= _richTextWeightLimit) return true;
  }
  return false;
}

/// The camera transforms the existing scene until the viewport approaches its
/// edge. A smaller inner margin triggers layout before new cards enter view.
class StudyViewportCulling {
  static const _cardMargin = 288.0;
  final pictures = CanvasInkPictures();
  StudyDocument? _document;
  VoidCallback? _unbind;
  final revision = ValueNotifier(0);
  final _resident = <StudyCard>{};
  Rect _stage = Rect.zero, _coverage = Rect.zero;
  // Extremes of the resident edges let us detect the first departure in
  // constant time, independent of the number of cards under the transform.
  double _west = double.infinity, _north = double.infinity;
  double _east = double.negativeInfinity, _south = double.negativeInfinity;

  void _resetEdges() {
    _west = _north = double.infinity;
    _east = _south = double.negativeInfinity;
  }

  double maxTextureZoom = double.infinity;
  Rect? capture;
  String? _searchHit;

  /// A search may reveal a card hidden behind a later one. Keep this in the
  /// viewport so no layer, export or document history entry changes.
  void revealSearchHit(StudyDocument document, StudyCard target) {
    final above = document
        .cardsIn(target.visualBounds)
        .skipWhile((c) => c != target)
        .skip(1);
    final next = above.any((c) => c.onCanvas && document.visible(c.layer))
        ? target.id
        : null;
    if (next == _searchHit) return;
    _searchHit = next;
    revision.value++;
  }

  bool clearSearchHit({String? except}) {
    if (_searchHit == null || _searchHit == except) return false;
    _searchHit = null;
    revision.value++;
    return true;
  }

  StudyCard? cardAt(StudyDocument document, Offset point) {
    final id = _searchHit;
    if (id != null && capture == null && identical(document, _document)) {
      final card = document.cardById(id);
      if (card != null &&
          card.onCanvas &&
          document.visible(card.layer) &&
          card.containsWorld(point)) {
        return card;
      }
    }
    return document.cardAt(point);
  }

  void reset() {
    _unbind?.call();
    _unbind = null;
    _document = null;
    _searchHit = null;
    pictures.clear();
    _resident.clear();
    _resetEdges();
    _coverage = _stage = Rect.zero;
    maxTextureZoom = double.infinity;
    capture = null;
  }

  void dispose() {
    reset();
    pictures.dispose();
    revision.dispose();
  }

  Rect get stage => _stage;
  Rect get coverage => _coverage;
  String? get searchHit => _searchHit;

  // To see this card without another layout, the gap to the opposite
  // resident edge must fit within the viewport plus one buffer margin.
  // Otherwise cameraMoved evicts the opposite card first.
  double visibleZoomBeforeLayout(Rect bounds, Size viewport) {
    double limit(double size, double gap) => gap > 0 ? (size + _cardMargin) / gap : double.infinity;
    final x = limit(viewport.width, math.max(_east - bounds.right, bounds.left - _west));
    final y = limit(viewport.height, math.max(_south - bounds.bottom, bounds.top - _north));
    return math.min(maxTextureZoom, math.min(x, y));
  }

  // Movement within the buffered stage needs no layout. Also release outgoing
  // cards on zoom-in, when the new viewport can fit entirely inside the old one.
  void cameraMoved(Rect view, double zoom) {
    if (zoom < maxTextureZoom && _coverage.contains(view.topLeft) && _coverage.contains(view.bottomRight)) {
      final buffer = view.inflate(_cardMargin / zoom);
      if (buffer.left < _west && buffer.top < _north &&
          buffer.right > _east && buffer.bottom > _south) {
        return;
      }
    }
    revision.value++;
  }

  List<StudyCard> layout(
    Rect view,
    StudyDocument document, {
    Set<String> retain = const {},
  }) {
    if (document != _document) {
      if (_document != null) reset();
      _document = document;
      _unbind = document.listenForRetiredInk(pictures.retire);
    }
    _resetEdges();
    final margin = _cardMargin / document.zoom;
    final area = view.inflate(margin);
    final shared = area.intersect(_stage);
    // A translating edge can bring a whole column in at once. Round only
    // the incoming strip. Nested stages have no strip crossing the scene.
    final sweeping = !shared.isEmpty && shared != _stage && shared != area;
    _stage = area;
    // Inspect the next strip in the same spatial query. Approaching readers
    // arrive before they become visible, empty margins cost no extra builds.
    final lead = 96 / document.zoom;
    final query = area.inflate(lead);
    var west = area.left, east = area.right, north = area.top, south = area.bottom;
    double reach(double gap, double span) {
      if (!sweeping) return lead;
      // Taper to the minimum lead at the corners. Every incoming reader
      // is eligible before it can become visible, even on a diagonal.
      final t = ((lead - gap) / (lead + span / 2)).clamp(0.0, 1.0);
      return lead + (margin - lead) * t * t;
    }

    final cards = <StudyCard>[];
    for (final card in document.cardsIn(query, include: retain)) {
      if (!card.onCanvas || !document.visible(card.layer)) continue;
      if (retain.contains(card.id)) {
        cards.add(card);
        continue;
      }
      final bounds = card.visualBounds;
      final x = math.max(view.left - bounds.right, bounds.left - view.right);
      final y = math.max(view.top - bounds.bottom, bounds.top - view.bottom);
      final rx = reach(y, view.height), ry = reach(x, view.width);
      if (bounds.overlaps(area) &&
          (!sweeping || _resident.contains(card) || x < rx && y < ry)) {
        _west = math.min(_west, bounds.right);
        _north = math.min(_north, bounds.bottom);
        _east = math.max(_east, bounds.left);
        _south = math.max(_south, bounds.top);
        cards.add(card);
        continue;
      }
      // One separating axis is enough. Panning along that edge shouldn't
      // trigger another layout while the card is still out of reach.
      if (x - rx >= y - ry) {
        if (bounds.right <= view.left) {
          west = math.max(west, bounds.right + rx);
        } else {
          east = math.min(east, bounds.left - rx);
        }
      } else if (bounds.bottom <= view.top) {
        north = math.max(north, bounds.bottom + ry);
      } else {
        south = math.min(south, bounds.top - ry);
      }
    }
    _resident
      ..clear()
      ..addAll(cards);
    _coverage = Rect.fromLTRB(west, north, east, south);
    if (_searchHit != null && document.cardById(_searchHit!) == null) _searchHit = null;
    if (_searchHit != null && capture == null) {
      final i = cards.indexWhere((c) => c.id == _searchHit);
      if (i >= 0 && i != cards.length - 1) cards.add(cards.removeAt(i));
    }
    return cards;
  }
}

/// Only stored ink can use a bounded, full-resolution raster cache.
class CanvasRasterBudget {
  CanvasRasterBudget(TargetPlatform platform, this.pixelRatio)
    : enabled = const {
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      }.contains(platform);
  final bool enabled;
  final double pixelRatio;
  static const _mi = 1024 * 1024;

  int inkLimit({required bool preview}) => (preview ? 2 : 4) * _mi;

  int? inkPixels(Size size, double zoom) {
    final ratio = pixelRatio * zoom;
    if (!enabled ||
        size.isEmpty ||
        !size.isFinite ||
        !ratio.isFinite ||
        ratio <= 0 ||
        size.longestSide * ratio > 4096) {
      return null;
    }
    return (size.width * ratio).ceil() * (size.height * ratio).ceil();
  }

  bool fullResolutionInk(Size size, double zoom, {required bool preview}) {
    final cost = inkPixels(size, zoom);
    return cost != null && cost <= inkLimit(preview: preview);
  }

}
