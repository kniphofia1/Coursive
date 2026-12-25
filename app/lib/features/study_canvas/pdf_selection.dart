import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../plugins/selection_context.dart';

typedef _Word = ({int start, int end, Rect rect});

/// Page-local coordinates so the render tree inverts camera zoom and card
/// rotation exactly once. The parent sizes this surface to the original sheet.
class PdfTextGeometry {
  PdfTextGeometry(this.text, List boxes) {
    for (final b in boxes.whereType<Map>()) {
      final start = b['start'], end = b['end'];
      if (start is! int ||
          end is! int ||
          start < 0 ||
          end <= start ||
          end > text.length) {
        continue;
      }
      if ([
        b['x'],
        b['y'],
        b['w'],
        b['h'],
      ].any((v) => v is! num || !v.isFinite)) {
        continue;
      }
      final r = Rect.fromLTWH(
        (b['x'] as num).toDouble(),
        (b['y'] as num).toDouble(),
        (b['w'] as num).toDouble(),
        (b['h'] as num).toDouble(),
      );
      if (r.isEmpty || r.left < 0 || r.top < 0 || r.right > 1 || r.bottom > 1) {
        continue;
      }
      _words.add((start: start, end: end, rect: r));
    }
  }
  final String text;
  final _words = <_Word>[];
  bool get isEmpty => _words.isEmpty;

  _Word? _nearest(Offset point, Size size, {required bool initial}) {
    _Word? best;
    var distance = initial ? 12.0 * 12 : double.infinity;
    for (final word in _words) {
      final r = word.rect;
      final dx =
          point.dx - point.dx.clamp(r.left * size.width, r.right * size.width);
      final dy =
          point.dy -
          point.dy.clamp(r.top * size.height, r.bottom * size.height);
      final d = dx * dx + dy * dy;
      if (d < distance) {
        best = word;
        distance = d;
      }
      if (d == 0) break;
    }
    return best;
  }

  SelectionContext? select(
    String cardId,
    int page,
    Size size,
    Offset from,
    Offset to,
  ) {
    final sheet = Offset.zero & size;
    if (size.isEmpty || !sheet.contains(from) || !sheet.contains(to)) return null;
    final a = _nearest(from, size, initial: true),
        b = _nearest(to, size, initial: false);
    if (a == null || b == null) return null;
    final start = math.min(a.start, b.start), end = math.max(a.end, b.end);
    if (end - start > 8192) return null;
    return SelectionContext.parse({
      'kind': 'pdf',
      'card_id': cardId,
      'page': page,
      'utf16_range': [start, end],
      'quote': text.substring(start, end),
      'rects': [
        for (final w in _words)
          if (w.start < end && w.end > start)
            [w.rect.left, w.rect.top, w.rect.width, w.rect.height],
      ],
    });
  }
}

class PdfTextSurface extends StatefulWidget {
  const PdfTextSurface({
    super.key,
    required this.cardId,
    required this.page,
    required this.load,
    required this.toolbar,
    required this.unavailable,
  });
  final String cardId;
  final int page;
  final Future<PdfTextGeometry> Function() load;
  final Widget Function(
    SelectionContext selection,
    Offset global,
    VoidCallback dismiss,
  )
  toolbar;
  final void Function(bool empty) unavailable;
  @override
  State<PdfTextSurface> createState() => _PdfTextSurfaceState();
}

class _PdfTextSurfaceState extends State<PdfTextSurface> {
  late final _menu = ContextMenuController(
    onRemove: () {
      if (mounted && !_closing && _value != null) setState(() => _value = null);
    },
  );
  bool _closing = false;
  @override
  void dispose() {
    _closing = true;
    _menu.remove();
    super.dispose();
  }

  int _epoch = 0;
  Offset? _from, _to;
  PdfTextGeometry? _geometry;
  SelectionContext? _value;
  bool _ended = false;

  void _cancel() {
    _menu.remove();
    _epoch++;
    _from = null;
    if (_value != null) setState(() => _value = null);
  }

  Future<void> _start(Offset p) async {
    final epoch = ++_epoch;
    _from = _to = p;
    _ended = false;
    try {
      final page = _geometry ?? await widget.load();
      if (!mounted || epoch != _epoch) return;
      _geometry = page;
      _update();
    } catch (_) {
      if (mounted && epoch == _epoch) widget.unavailable(false);
    }
  }

  void _update([Offset? to]) {
    if (to != null) _to = to;
    final geometry = _geometry;
    if (geometry == null || _from == null) return;
    final box = context.findRenderObject() as RenderBox;
    final selection = geometry.select(
      widget.cardId,
      widget.page,
      box.size,
      _from!,
      _to!,
    );
    final before = _value?.toJson()['utf16_range'] as List<int>?;
    final after = selection?.toJson()['utf16_range'] as List<int>?;
    if (before?.first != after?.first || before?.last != after?.last) {
      setState(() => _value = selection);
    }
    if (!_ended) return;
    _from = null;
    if (geometry.isEmpty) widget.unavailable(true);
    if (selection != null) {
      final at = box.localToGlobal(_to!);
      _menu.show(
        context: context,
        contextMenuBuilder: (_) => TapRegion(
          onTapOutside: (_) => _menu.remove(),
          child: widget.toolbar(selection, at, _menu.remove),
        ),
      );
    }
  }

  void _finish() {
    _ended = true;
    _update();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        if (isStylus(e.kind) || _value != null) _cancel();
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          PanGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
                () => PanGestureRecognizer(
                  supportedDevices: const {PointerDeviceKind.mouse},
                ),
                (r) {
                  r.dragStartBehavior = DragStartBehavior.down;
                  r.onStart = (d) => unawaited(_start(d.localPosition));
                  r.onUpdate = (d) => _update(d.localPosition);
                  r.onEnd = (_) => _finish();
                  r.onCancel = _cancel;
                },
              ),
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(
                  supportedDevices: const {PointerDeviceKind.touch},
                ),
                (r) {
                  r.onLongPressStart = (d) =>
                      unawaited(_start(d.localPosition));
                  r.onLongPressMoveUpdate = (d) => _update(d.localPosition);
                  r.onLongPressEnd = (_) => _finish();
                  r.onLongPressCancel = _cancel;
                },
              ),
        },
        child: IgnorePointer(
          child: CustomPaint(
            painter: _SelectionPaint(
              _value,
              Theme.of(context).colorScheme.primary.withValues(alpha: .24),
            ),
          ),
        ),
      ),
    );
  }

  bool isStylus(PointerDeviceKind k) =>
      k == PointerDeviceKind.stylus || k == PointerDeviceKind.invertedStylus;
}

class _SelectionPaint extends CustomPainter {
  const _SelectionPaint(this.value, this.color);
  final SelectionContext? value;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (value == null) return;
    final paint = Paint()..color = color;
    for (final r in value!.toJson()['rects'] as List) {
      canvas.drawRect(
        Rect.fromLTWH(
          r[0] * size.width,
          r[1] * size.height,
          r[2] * size.width,
          r[3] * size.height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SelectionPaint old) =>
      value != old.value || color != old.color;
}

/// Use native glyphs only when their non-space sequence matches the daemon
/// text in full. Repeated words then retain the correct occurrence.
List<Map> alignPdfBoxes(String text, List glyphs) {
  final out = <Map>[];
  var offset = 0;
  for (final raw in glyphs) {
    if (raw is! Map || raw['text'] is! String) return const [];
    final value = raw['text'] as String;
    if (value.trim().isEmpty) continue;
    while (offset < text.length && text[offset].trim().isEmpty) {
      offset++;
    }
    if (!text.startsWith(value, offset)) return const [];
    out.add({...raw, 'start': offset, 'end': offset + value.length});
    offset += value.length;
  }
  return text.substring(offset).trim().isEmpty ? out : const [];
}
