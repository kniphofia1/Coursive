import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'study_card.dart';

/// One workspace owns these handles. The budget includes both resident
/// layers and the images left behind when a distant reader is culled.
class CanvasCardTextures {
  static const capacity = 192;
  static const edge = 160;
  static const byteLimit = 60 * 1024 * 1024;
  static const _nativePixels = 4 * 1024 * 1024;

  final _slots = <StudyCard, _CardTexture>{};
  final _live = <StudyCard>{};
  final _unbind = <StudyCard, VoidCallback>{};
  int _count = capacity, _reserve = edge;
  double _zoom = 1;
  int bytes = 0;
  double maxZoom = double.infinity;

  void begin(int cards) {
    clear();
    _count = cards.clamp(1, capacity);
    _reserve = math.min(512, math.sqrt(capacity * edge * edge / _count).floor());
  }

  bool cached(StudyCard card) => _zoom < (_slots[card]?.limit ?? 0);
  Object? allocation(StudyCard card) => _slots[card];
  bool frozen(StudyCard card) => cached(card) && _slots[card]!.limit <= 1;
  ui.Image? image(StudyCard card) => _slots[card]?.image;
  // A projected reader keeps its actual hit targets on re-entry.
  ui.Image? detachedFace(StudyCard card) => _slots[card]?.deferred == true ? null : image(card);
  int samples(StudyCard card) => _slots[card]!.samples;

  // A dormant texture can outlive its widget. Paper updates and programmatic
  // scrolling invalidate its handle even while it is outside the stage.
  void watch(StudyCard card, Listenable changes, VoidCallback refresh) {
    if (_unbind.containsKey(card)) return;
    void changed() {
      final resident = _slots[card]?.resident == true;
      activate(card);
      if (resident) refresh();
    }

    changes.addListener(changed);
    _unbind[card] = () => changes.removeListener(changed);
  }

  /// Sample at admission, never on each camera tick. A retained layer can
  /// grow when magnified, but cannot shrink until it leaves the stage.
  void layout(Iterable<StudyCard> cards, Set<String> active, {double pixelRatio = 1, double zoom = 1}) {
    final candidates = {
      for (final c in cards)
        if (!c.isSection && !c.collapsed && !c.importControl && (c.type == 'text' || c.generated)) c,
    };
    _zoom = zoom;
    _live.retainAll(candidates);
    final dormant = <StudyCard>[];
    final expired = <StudyCard, _CardTexture>{};
    final deferred = <StudyCard, _CardTexture>{};
    maxZoom = double.infinity;
    for (final card in _slots.keys.toList()) {
      final slot = _slots[card]!;
      slot.resident = candidates.contains(card);
      if (!slot.resident) {
        if (slot.image == null) {
          _release(card);
        } else {
          dormant.add(card);
        }
      } else if (active.contains(card.id) || (!slot.deferred && zoom >= slot.limit)) {
        expired[card] = slot;
        _release(card);
      } else if (zoom < slot.limit) {
        maxZoom = math.min(maxZoom, slot.limit);
      }
    }
    final total = candidates.fold(0.0, (sum, c) => sum + c.rect.width * c.rect.height);
    final crowded = candidates.length > 24 || total * pixelRatio * pixelRatio > _nativePixels;
    final reserve = _reserve * _reserve * 4;
    for (final card in candidates) {
      if (_live.contains(card) || _slots.containsKey(card)) continue;
      if (!crowded || active.contains(card.id) || zoom > 1 || card.text.contains('![')) {
        _live.add(card);
        continue;
      }

      // Guarantee space for the remaining cards, then spend the surplus on
      // the physical resolution of this face. Keep the limits in bytes.
      final size = CanvasCardSnapshot.size(card);
      final side = size.longestSide * (pixelRatio * card.contentScale);
      final ratio = size.shortestSide / size.longestSide;
      if (side <= 0 || !side.isFinite || ratio <= 0 || !ratio.isFinite) {
        _live.add(card);
        continue;
      }
      final desired = side * zoom >= 1024 || zoom == 1
          ? side.ceil()
          : math.min(512, math.max(_reserve, (side * zoom * 1.4).ceil()));
      final target = math.min(side.ceil(), desired);
      int cost(int n) => n * (n * ratio).ceil() * 4;
      // Evict only to admit a new card. Discarding a smaller, dormant face
      // cannot free its reserved allowance and would force a cold re-entry.
      if (_slots.length >= _count && dormant.isNotEmpty) _release(dormant.removeLast());
      final remaining = math.max(0, _count - _slots.length - 1);
      final room = byteLimit - bytes - remaining * reserve;
      final fit = math.sqrt(math.max(0, room) / (4 * ratio)).floor() - 1;
      final samples = math.min(target, math.max(_reserve, fit));
      final full = samples == side.ceil();
      // Reuse only this card's guaranteed allowance. Spending the surplus
      // here would reduce the resolution of cards admitted on the next pan.
      if (zoom == 1 && !full && _count < capacity && _slots.length < _count && room >= reserve) {
        final fit = math.sqrt(reserve / (4 * ratio)).floor() - 1;
        final pixels = math.min(2048, math.max(_reserve, fit));
        if (cost(pixels) <= reserve) {
          final limit = math.min(1.0, 2 * (pixels - 1) / side);
          _slots[card] = _CardTexture(pixels, reserve, limit, deferred: true);
          bytes += reserve;
          continue;
        }
      }
      // A group of small returning faces can free less than the reserve.
      // Keep each denied reader native until its old budget covers every pixel.
      final old = expired[card];
      if (old != null && cost(samples) > room && old.bytes < reserve &&
          cost(old.samples) <= old.bytes) {
        final limit = math.min(1.0, (old.samples - 1) / side);
        deferred[card] = _CardTexture(old.samples, old.bytes, limit, deferred: true);
        continue;
      }
      if (_slots.length >= _count || samples > 2048 || cost(samples) > room || (!full && zoom == 1)) {
        _live.add(card);
        continue;
      }
      final detail = samples * 2 / side;
      final limit = full ? 1 + precisionErrorTolerance : (detail > zoom ? math.min(1.0, detail) : 1.0);
      _slots[card] = _CardTexture(samples, cost(samples), limit);
      bytes += cost(samples);
      maxZoom = math.min(maxZoom, limit);
    }
    // Let normal admissions finish before recycling a returned slot.
    for (final entry in deferred.entries) {
      final slot = entry.value;
      if (_slots.length < _count && bytes + slot.bytes <= byteLimit) {
        _slots[entry.key] = slot;
        bytes += slot.bytes;
      } else {
        _live.add(entry.key);
      }
    }
  }

  void activate(StudyCard card) {
    _release(card);
    _live.add(card);
  }

  void _release(StudyCard card) {
    _unbind.remove(card)?.call();
    final slot = _slots.remove(card);
    if (slot == null) return;
    bytes -= slot.bytes;
    slot.image?.dispose();
  }

  void clear() {
    for (final card in _slots.keys.toList()) {
      _release(card);
    }
    _live.clear();
    maxZoom = double.infinity;
  }

  void store(StudyCard card, ui.Image image) {
    final slot = _slots[card];
    if (slot == null || slot.image != null || !frozen(card) || image.width * image.height * 4 > slot.bytes) {
      return;
    }
    slot.image = image.clone();
  }
}

class _CardTexture {
  _CardTexture(this.samples, this.bytes, this.limit, {this.deferred = false});
  final bool deferred;
  final int samples, bytes;
  final double limit;
  ui.Image? image;
  bool resident = true;
}

/// Capture a cold slot directly from the real reader. SnapshotWidget retains
/// the child through every matrix change. Re-entry can reuse the same texture
/// without reopening and laying out the reader.
class CanvasCardSnapshot extends StatefulWidget {
  const CanvasCardSnapshot({
    super.key,
    required this.pool,
    required this.card,
    required this.frozen,
    required this.child,
  });
  final CanvasCardTextures pool;
  final StudyCard card;
  final Widget child;
  final bool frozen;

  // Keep the real card shadow in the same texture, outside its hit bounds.
  static const _padding = EdgeInsets.all(28);
  static Size size(StudyCard card) => _padding.inflateSize(card.contentRect.size / card.contentScale);

  @override
  State<CanvasCardSnapshot> createState() => _CanvasCardSnapshotState();
}

class _CanvasCardSnapshotState extends State<CanvasCardSnapshot> {
  bool get capture => widget.frozen && widget.pool.image(widget.card) == null;
  late final controller = SnapshotController(allowSnapshotting: capture);
  late final painter = _CardPainter(widget.pool, widget.card);

  @override
  void didUpdateWidget(CanvasCardSnapshot oldWidget) {
    super.didUpdateWidget(oldWidget);
    controller.allowSnapshotting = capture;
    if (oldWidget.child != widget.child || oldWidget.frozen != widget.frozen) controller.clear();
  }

  @override
  void dispose() {
    controller.dispose();
    painter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final size = CanvasCardSnapshot.size(widget.card);
    // A fractional logical edge can round up in toImageSync.
    final ratio = widget.pool.frozen(widget.card)
        ? (widget.pool.samples(widget.card) - 1) / size.longestSide
        : media.devicePixelRatio * widget.card.contentScale;
    return MediaQuery(
      data: media.copyWith(devicePixelRatio: ratio),
      child: SnapshotWidget(
        controller: controller,
        painter: painter,
        mode: SnapshotMode.permissive,
        child: MediaQuery(
          data: media,
          child: Padding(padding: CanvasCardSnapshot._padding, child: widget.child),
        ),
      ),
    );
  }
}

class _CardPainter extends SnapshotPainter {
  _CardPainter(this.pool, this.card);
  final CanvasCardTextures pool;
  final StudyCard card;

  @override
  void paintSnapshot(
    PaintingContext context,
    Offset offset,
    Size size,
    ui.Image image,
    Size sourceSize,
    double ratio,
  ) {
    pool.store(card, image);
    _draw(context, offset, size, image, sourceSize);
  }

  void _draw(PaintingContext context, Offset offset, Size size, ui.Image image, Size sourceSize) {
    context.canvas.drawImageRect(
      image,
      Offset.zero & sourceSize,
      offset & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset, Size size, PaintingContextCallback painter) {
    final image = pool.frozen(card) ? pool.image(card) : null;
    if (image == null) return painter(context, offset);
    final ratio = (pool.samples(card) - 1) / size.longestSide;
    _draw(context, offset, size, image, size * ratio);
  }

  @override
  bool shouldRepaint(covariant _CardPainter old) => old.card != card || old.pool != pool;
}
