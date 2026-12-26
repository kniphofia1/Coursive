import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:pdf/pdf.dart';
// The pdf package exposes font dictionaries but its public barrel omits
// PdfObjectStream, required for a custom ToUnicode CMap. Keep this single
// dependency here and exercise it with an independent PDF reader.
// ignore: implementation_imports
import 'package:pdf/src/pdf/obj/object_stream.dart' show PdfObjectStream;

import 'export_snapshot.dart';

/// The raster and selection passes use identical spans, constraints and
/// baselines. No text is inferred from the pixels of an image.
class PaperText {
  const PaperText(this.text, this.rect, this.size, {this.bold = false});
  final String text;
  final Rect rect;
  final double size;
  final bool bold;

  static Iterable<PaperText> card(ExportCard c) sync* {
    final r = c.contentBounds ?? c.bounds;
    yield PaperText(
      c.title,
      Rect.fromLTWH(r.left + 14, r.top + 11, r.width - 28, 25),
      17,
      bold: true,
    );
    if(c.paperWidth>0){
      final ratio=r.width/c.paperWidth;
      yield PaperText(c.markdown,Rect.fromLTWH(r.left+18*ratio,r.top+36+18*ratio,r.width-36*ratio,r.height-36),16*ratio);
      return;
    }
    yield PaperText(
      c.markdown,
      Rect.fromLTWH(r.left + 14, r.top + 45, r.width - 28, r.height - 56),
      14,
    );
  }

  factory PaperText.label(String text, Offset center) => PaperText(
    text,
    Rect.fromCenter(center: center, width: 160, height: 36),
    13,
  );

  void layout(void Function(TextPainter painter) use) {
    if (rect.isEmpty || text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: const Color(0xff172333),
          fontSize: size,
          fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
          height: 1.35,
        ),
      ),
      textDirection: TextDirection.ltr,
    );
    try {
      painter.layout(maxWidth: rect.width);
      use(painter);
    } finally {
      painter.dispose();
    }
  }

  void paint(Canvas canvas) => layout((p) {
    canvas.save();
    canvas.clipRect(rect);
    p.paint(canvas, rect.topLeft);
    canvas.restore();
  });
}

/// Each subset uses printable, fixed-stride codes in a standard PDF font.
/// Only the ToUnicode map carries the actual text. Invisible rendering (3 Tr)
/// leaves glyph shaping, fallback and colour to the Flutter appearance layer.
class _Subset {
  _Subset(this.font);
  final PdfFont font;
  final codes = <String, int>{' ': 32};
  void finish(PdfDocument doc) {
    String hex(int n, int digits) => n.toRadixString(16).padLeft(digits, '0');
    final map = PdfObjectStream(doc);
    map.buf.putString('''/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
/CMapName /Coursive-UCS def
/CMapType 2 def
1 begincodespacerange
<00> <FF>
endcodespacerange
${codes.length} beginbfchar
''');
    for (final e in codes.entries) {
      final unicode = e.key.codeUnits.map((u) => hex(u, 4)).join();
      map.buf.putString('<${hex(e.value, 2)}> <$unicode>\n');
    }
    map.buf.putString(
      'endbfchar\nendcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n',
    );
    font.params['/ToUnicode'] = map.ref();
  }
}

class PdfTextLayer {
  PdfTextLayer(
    this.document,
    this.graphics,
    this.page,
    this.scale,
    this.margin,
  );
  final PdfDocument document;
  final PdfGraphics graphics;
  final Rect page;
  final double scale, margin;
  _Subset? _subset;
  final _run = StringBuffer();
  double _size = 0, _width = 0, _angle = 0;
  Offset _origin = Offset.zero, _next = Offset.zero;

  void finish() {
    _flush();
    _subset?.finish(document);
  }

  void _flush() {
    if (_run.isEmpty) return;
    final x = margin + (_origin.dx - page.left) * scale,
        y = margin + (page.bottom - _origin.dy) * scale;
    if (_angle != 0) {
      graphics.saveContext();
      graphics.setTransform(
        Matrix4.identity()
          ..translateByDouble(x, y, 0, 1)
          ..rotateZ(-_angle),
      );
    }
    // Tz is a percentage serialized to five decimal places. Rounding up
    // turns a full-em space in Courier (0.6 em × 166.66667%) into a gap
    // wider than one em, which Poppler interprets as a column break.
    const scaleUnits = 100 * 100000;
    final horizontalScale = _width / (.6 * _size);
    graphics.drawString(
      _subset!.font,
      _size * scale,
      _run.toString(),
      _angle == 0 ? x : 0,
      _angle == 0 ? y : 0,
      scale: (horizontalScale * scaleUnits).floorToDouble() / scaleUnits,
      mode: PdfTextRenderingMode.invisible,
    );
    if (_angle != 0) graphics.restoreContext();
    _run.clear();
  }

  void _glyph(
    String value,
    Rect bounds,
    double baseline,
    double size,
    Offset center,
    double angle,
  ) {
    if (value.isEmpty || bounds.isEmpty || !bounds.isFinite || size <= 0) {
      return;
    }
    final cos = math.cos(angle), sin = math.sin(angle);
    Offset rotate(Offset p) {
      final d = p - center;
      return center + Offset(d.dx * cos - d.dy * sin, d.dx * sin + d.dy * cos);
    }

    // Page clips share a boundary. Assign a grapheme to exactly one page.
    if (!page.contains(rotate(bounds.center))) return;
    var subset = _subset;
    if (subset == null ||
        subset.codes.length == 95 && !subset.codes.containsKey(value)) {
      finish();
      _subset = subset = _Subset(PdfFont.courier(document));
    }
    final code = subset.codes.putIfAbsent(
      value,
      () => 32 + subset!.codes.length,
    );
    final p = rotate(Offset(bounds.left, baseline));
    if ((p - _next).distance > .001 ||
        _angle != angle ||
        _size != size ||
        (_width - bounds.width).abs() > .001) {
      _flush();
    }
    if (_run.isEmpty) {
      _origin = p;
      _angle = angle;
      _size = size;
      _width = bounds.width;
    }
    _run.writeCharCode(code);
    _next = rotate(Offset(bounds.right, baseline));
  }

  void add(PaperText run, {Offset center = Offset.zero, double angle = 0}) {
    run.layout((painter) {
      final lines = painter.computeLineMetrics();
      int start = 0, line = 0;
      for (final cluster in run.text.characters) {
        final end = start + cluster.length;
        final boxes = painter.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        );
        start = end;
        if (boxes.isEmpty || cluster.contains('\n') || cluster.contains('\r')) {
          continue;
        }
        final box = boxes.first.toRect();
        if (box.top >= run.rect.height) break;
        if (box.isEmpty || box.center.dy >= run.rect.height || lines.isEmpty) {
          continue;
        }
        while (line + 1 < lines.length &&
            lines[line].baseline + lines[line].descent <= box.center.dy) {
          line++;
        }
        _glyph(
          cluster,
          box.shift(run.rect.topLeft),
          run.rect.top + lines[line].baseline,
          run.size,
          center,
          angle,
        );
      }
    });
  }

  Future<void> addPage(ExportCard card) async {
    final source = card.pageText;
    if (source.isEmpty || card.boxes.isEmpty || card.image == null) return;
    final frame = card.imageBounds??card.contentBounds ?? card.bounds;
    final buffer = await ui.ImmutableBuffer.fromUint8List(card.image!);
    late Size image;
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      image = Size(descriptor.width.toDouble(), descriptor.height.toDouble());
      descriptor.dispose();
    } finally {
      buffer.dispose();
    }
    final fit = applyBoxFit(BoxFit.contain, image, frame.size);
    final rect = Alignment.center.inscribe(fit.destination, frame);
    for (final b in card.boxes) {
      final start = b['start'], end = b['end'];
      if (start is! int ||
          end is! int ||
          start < 0 ||
          end <= start ||
          end > source.length) {
        continue;
      }
      double n(String k) => (b[k] as num?)?.toDouble() ?? 0;
      final area = Rect.fromLTWH(
        rect.left + n('x') * rect.width,
        rect.top + n('y') * rect.height,
        n('w') * rect.width,
        n('h') * rect.height,
      ).intersect(rect);
      if (area.isEmpty || !area.isFinite) continue;
      final chars = source
          .substring(start, end)
          .replaceAll(RegExp(r'[\r\n]'), '')
          .characters;
      if (chars.isEmpty) continue;
      final step = area.width / chars.length;
      var x = area.left;
      for (final value in chars) {
        _glyph(
          value,
          Rect.fromLTWH(x, area.top, step, area.height),
          area.bottom - area.height * .18,
          area.height,
          frame.center,
          card.rotation,
        );
        x += step;
      }
    }
  }
}
