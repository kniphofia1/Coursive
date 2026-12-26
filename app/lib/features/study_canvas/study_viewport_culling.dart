import 'dart:async';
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
  Timer? _settle, _detail, _decelerating, _restore;
  double? _lastScale;
  final _coversOnly = <String>{};
  String? _focus;
  int _mounted = 0;

  // Only a crowded, rapidly changing stage may temporarily substitute
  // outer readers. Restore a few at a time, starting nearest the center.
  void _restoreReaders() {
    _decelerating?.cancel();
    _decelerating = null;
    if (_coversOnly.isEmpty || _restore != null) return;
    _restore = Timer.periodic(const Duration(milliseconds: 16), (timer) {
      _coversOnly.removeAll(_coversOnly.take(4).toList());
      if (_coversOnly.isEmpty) {
        timer.cancel();
        _restore = null;
      }
      revision.value++;
    });
  }

  bool _updateDetail(Rect view, double zoom, bool pinching) {
    final ratio = zoom / (_lastScale ?? _zoom);
    _lastScale = zoom;
    final doc = _document;
    final fast = pinching && _mounted >= 24 && (doc?.cards.length ?? 0) >= 128 &&
        (ratio > 1.08 || ratio < .92);
    var changed = false;
    if (fast) {
      changed = _decelerating == null;
      _restore?.cancel();
      _restore = null;
      _decelerating?.cancel();
      _decelerating = Timer(const Duration(milliseconds: 64), _restoreReaders);
    }
    if (overview || _coversOnly.isNotEmpty) {
      final focus = doc?.cardAt(view.center)?.id;
      if (_focus != focus) changed = true;
    }
    return changed;
  }
  Offset _ahead = Offset.zero;
  Offset? _lastCenter;
  bool _dense = false;
  Rect? _stage;
  double _stageZoom = 0;
  Rect _inner = Rect.zero;
  final _large = <String>{};
  Set<String> _previous = const {};
  double _zoom = 1;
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
    _settle?.cancel();
    _settle = null;
    _decelerating?.cancel();
    _decelerating = null;
    _restore?.cancel();
    _restore = null;
    _coversOnly.clear();
    _lastScale = null;
    _focus = null;
    _mounted = 0;
    _cancelDetail();
    _ahead = Offset.zero;
    _lastCenter = null;
    _dense = false;
    _stage = null;
    _stageZoom = 0;
    _zoom = 1;
    _unbind?.call();
    _unbind = null;
    _document = null;
    _searchHit = null;
    pictures.clear();
    _large.clear();
    _previous = const {};
    _inner = Rect.zero;
    overview = false;
    capture = null;
  }

  bool overview = false;
  Rect? capture;

  void dispose() {
    reset();
    pictures.dispose();
    revision.dispose();
  }

  static bool _covers(Rect? area, Rect view) =>
      area != null &&
      area.contains(view.topLeft) &&
      area.contains(view.bottomRight);

  void _cancelDetail() {
    _detail?.cancel();
    _detail = null;
  }

  void endPinch() {
    _restoreReaders();
    if (_detail == null) return;
    _cancelDetail();
    // Keep the cheap overview for four frames after release, then rebuild
    // rich readers when the camera has settled.
    _detail = Timer(const Duration(milliseconds: 64), () {
      _detail = null;
      revision.value++;
    });
  }

  void cameraMoved(Rect view, double zoom, {bool pinching = false}) {
    final covered = _covers(_inner, view) && _covers(_stage, view);
    // A fast reversal at 36% should not open every reader for a single
    // frame. Only defer replacing an already valid thumbnail stage. The
    // camera itself, uncovered areas and pointer release are never delayed.
    if (_dense && pinching && covered && overview && zoom >= .36) {
      _detail ??= Timer(
        const Duration(milliseconds: 48),
        () => revision.value++,
      );
    } else {
      _cancelDetail();
    }

    // At traversal speed use up to half a viewport of forward overscan,
    // shared by card and ink queries. Keep ordinary pan margins unchanged.
    final delta = view.center - (_lastCenter ?? view.center);
    _lastCenter = view.center;
    _ahead = Offset.zero;
    if (!covered &&
        _dense &&
        !overview &&
        _zoom == zoom &&
        delta.distance * zoom > 64) {
      final limit = math.min(768 / zoom, view.longestSide / 2);
      _ahead = delta * math.min(1.5, limit / delta.distance);
    }
    if (_updateDetail(view, zoom, pinching) || !covered || overview != _overviewAt(zoom)) {
      revision.value++;
    }
    _settle?.cancel();
    if (_zoom != zoom) {
      _settle = Timer(
        const Duration(milliseconds: 300),
        () => revision.value++,
      );
    }
  }

  /// Dense worlds keep a fixed compositor origin across nearby views. A
  /// changed resolution is applied after navigation, not per pointer event.
  Rect stageFor(
    Rect view,
    double zoom, {
    required bool dense,
    required bool pinching,
  }) {
    final compact = dense || overview;
    if (compact &&
        _covers(_stage, view) &&
        (pinching && zoom <= _stageZoom * 2.5 ||
            zoom >= _stageZoom * .72 && zoom <= _stageZoom * 1.45) &&
        _covers(_stage, view.shift(_ahead))) {
      return _stage!;
    }
    _stageZoom = zoom;
    // In overview, bound the ink query to the thumbnail overscan. A
    // proportion of a large display can otherwise include entire extra rows.
    final margin = overview
        ? _cardMargin / zoom
        : view.longestSide * (dense ? .35 : 1);
    return _stage = _extend(view.inflate(margin));
  }

  Rect _extend(Rect area) =>
      _ahead == Offset.zero ? area : area.expandToInclude(area.shift(_ahead));

  bool _overviewAt(double zoom) =>
      overview ? zoom < .36 || (_detail?.isActive ?? false) : zoom < .30;

  /// Camera movement inside this rectangle needs no new readers.
  Rect get coverage => _inner;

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
    _previous = Set.of(_large);
    _large.clear();
    _zoom = document.zoom;
    overview = _overviewAt(_zoom);
    if (!overview) _cancelDetail();
    _lastCenter = view.center;
    _dense = studyDenseScene(document);
    if (overview || !_dense) _ahead = Offset.zero;
    final area = _extend(view.inflate(_cardMargin / _zoom));
    // Keep a 96 px head start for readers. Look one such strip beyond the
    // mount area in the same spatial query. Empty space can be crossed
    // without mounting a new row. Overview shares the ink boundary.
    final lead = overview ? 0.0 : 96 / _zoom;
    final query = area.inflate(lead);
    var safe = query;
    final cards = <StudyCard>[];
    for (final card in document.cardsIn(query, include: retain)) {
      if (!card.onCanvas || !document.visible(card.layer)) continue;
      final bounds = overview ? null : card.visualBounds;
      if (bounds == null || bounds.overlaps(area) || retain.contains(card.id)) {
        cards.add(card);
        continue;
      }
      safe = Rect.fromLTRB(
        bounds.right <= area.left
            ? math.max(safe.left, bounds.right)
            : safe.left,
        bounds.bottom <= area.top
            ? math.max(safe.top, bounds.bottom)
            : safe.top,
        bounds.left >= area.right
            ? math.min(safe.right, bounds.left)
            : safe.right,
        bounds.top >= area.bottom
            ? math.min(safe.bottom, bounds.top)
            : safe.bottom,
      );
    }
    _inner = safe.deflate(lead);
    _mounted = cards.length;
    _focus = document.cardAt(view.center)?.id;
    if (_decelerating != null || _coversOnly.isNotEmpty) {
      final center = Rect.fromCenter(center: view.center, width: view.width * .64, height: view.height * .64);
      final candidates = cards.where((c) =>
        !retain.contains(c.id) && c.id != _searchHit &&
        (c.markdownReader || c.generated || c.type == 'pdfdoc') &&
        !c.visualBounds.overlaps(center) &&
        (_decelerating != null || _coversOnly.contains(c.id))).toList();
      double distance(StudyCard card) => (card.visualBounds.center - view.center).distanceSquared;
      candidates.sort((a, b) => distance(a).compareTo(distance(b)));
      _coversOnly..clear()..addAll(candidates.map((c) => c.id));
    }
    if (_searchHit != null && document.cardById(_searchHit!) == null) _searchHit = null;
    if (_searchHit != null && capture == null) {
      final i = cards.indexWhere((c) => c.id == _searchHit);
      if (i >= 0 && i != cards.length - 1) cards.add(cards.removeAt(i));
    }
    return cards;
  }

  // A large, still-readable card can stay live inside a field of thumbnails.
  // The two sets hold only the current and previous mounted stage.
  bool showCard(StudyCard card) {
    final bounds = card.visualBounds;
    if ((capture?.overlaps(bounds) ?? false) || _focus == card.id || _searchHit == card.id) return true;
    if (_coversOnly.contains(card.id)) return false;
    if (!overview) return true;
    final threshold = _previous.contains(card.id) ? 200 : 240;
    if (card.contentRect.shortestSide * _zoom < threshold) return false;
    _large.add(card.id);
    return true;
  }

  bool showsDetail(StudyCard card) =>
      _focus == card.id || _searchHit == card.id ||
      (capture?.overlaps(card.visualBounds) ?? false) ||
      (!_coversOnly.contains(card.id) && (!overview || _large.contains(card.id)));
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

  int? _pixels(Size size, double ratio) {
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
    final cost = _pixels(size, pixelRatio * zoom);
    return cost != null && cost <= (preview ? 2 : 4) * _mi;
  }

}
