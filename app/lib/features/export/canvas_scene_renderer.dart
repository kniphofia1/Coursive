import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:pdf/pdf.dart';

import 'export_snapshot.dart';
import 'ink_geometry.dart';
import 'markdown_paper.dart';
import '../study_canvas/study_ink.dart';
import 'png_stream.dart';
import 'pdf_text_layer.dart';

class CanvasSceneRenderer {
  CanvasSceneRenderer(this.snapshot);
  final ExportSnapshot snapshot;
  late final Map<String, ExportCard> byId = {
    for (final c in snapshot.cards) c.id: c,
  };
  late final Rect bounds = measure();
  Rect measure() {
    final parts = [
      for (final c in snapshot.cards) c.bounds,
      for (final s in snapshot.strokes) s.bounds,
      for(final label in snapshot.labels)label.region,
    ];
    if (parts.isEmpty) return const Rect.fromLTWH(0, 0, 720, 480);
    return parts.reduce((a, b) => a.expandToInclude(b)).inflate(24);
  }

  Future<void> png(File file, {int dpi = 192}) async {
    if (dpi < 1 || dpi > 1200) throw RangeError.range(dpi, 1, 1200);
    final scale = dpi / 96;
    await streamPng(
      file,
      (bounds.width * scale).ceil(),
      (bounds.height * scale).ceil(),
      dpi,
      (x, y, w, h) => _pixels(
        bounds.topLeft + Offset(x / scale, y / scale),
        scale,
        w,
        h,
        ink: true,
      ),
    );
  }

  static const pageWidth = 720.0, pageHeight = 1008.0;
  Iterable<Rect> get pages sync* {
    for (var y = bounds.top; y < bounds.bottom; y += pageHeight) {
      for (var x = bounds.left; x < bounds.right; x += pageWidth) {
        final page = Rect.fromLTWH(x, y, pageWidth, pageHeight);
        if (snapshot.connections.isNotEmpty ||
            snapshot.cards.any((c) => c.bounds.overlaps(page)) ||
            snapshot.labels.any((label)=>label.region.overlaps(page))||
            snapshot.strokes.any((s) => s.bounds.overlaps(page)) ||
            page.topLeft == bounds.topLeft) {
          yield page;
        }
      }
    }
  }

  Future<void> pdf(File target, {bool compress = true}) async {
    final doc = PdfDocument(compress: compress);
    const scale = .75, margin = 24.0;
    const pageFormat = PdfPageFormat(
      pageWidth * scale + 2 * margin,
      pageHeight * scale + 2 * margin,
    );
    for (final page in pages) {
      final g = PdfPage(doc, pageFormat: pageFormat).getGraphics();
      g.saveContext();
      g.drawRect(margin, margin, pageWidth * scale, pageHeight * scale);
      g.clipPath();
      // Flutter shapes Unicode including platform font fallback. Render the paper
      // in small 288 dpi tiles, then add the real pressure paths as PDF graphics.
      if (snapshot.cards.isNotEmpty) {
        const resolution = 3.0;
        for (var y = 0; y < pageHeight; y += 336) {
          for (var x = 0; x < pageWidth; x += 360) {
            final start = page.topLeft + Offset(x.toDouble(), y.toDouble());
            if (snapshot.connections.isEmpty &&
                !snapshot.cards.any(
                  (c) => c.bounds.overlaps(start & const Size(360, 336)),
                )) {
              continue;
            }
            const width = 1080, height = 1008;
            final rgba = await _pixels(
              start,
              resolution,
              width,
              height,
              ink: false,
            );
            final rgb = Uint8List(width * height * 3);
            for (int i = 0, j = 0; i < rgba.length; i += 4) {
              rgb[j++] = rgba[i];
              rgb[j++] = rgba[i + 1];
              rgb[j++] = rgba[i + 2];
            }
            final tile = _losslessTile(doc, width, height, rgb);
            g.drawImage(
              tile,
              margin + x * scale,
              margin + (pageHeight - y - 336) * scale,
              360 * scale,
              336 * scale,
            );
          }
        }
      }
      final layer = PdfTextLayer(doc, g, page, scale, margin);
      for (final c in snapshot.cards.where((c) => c.bounds.overlaps(page))) {
        if (c.image != null) {
          await layer.addPage(c);
          continue;
        }
        for (final line in PaperText.card(c)) {
          layer.add(
            line,
            center: (c.contentBounds ?? c.bounds).center,
            angle: c.rotation,
          );
        }
      }
      for (final edge in snapshot.connections) {
        final a = byId[edge.from], b = byId[edge.to];
        if (a == null || b == null || edge.label.isEmpty || !edge.showLabel) {
          continue;
        }
        final label = PaperText.label(
          edge.label,
          (a.bounds.center + b.bounds.center) / 2,
        );
        if (page.overlaps(label.rect)) layer.add(label);
      }
      layer.finish();
      paintPdfInk(doc,g,page,scale,margin,snapshot.strokes,snapshot.labels);
      g.restoreContext();
    }
    await target.writeAsBytes(
      await doc.save(enableEventLoopBalancing: true),
      flush: true,
    );
  }

  Future<Uint8List> _pixels(
    Offset origin,
    double scale,
    int w,
    int h, {
    required bool ink,
  }) async {
    final clip = origin & Size(w / scale, h / scale);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(scale)
      ..translate(-origin.dx, -origin.dy);
    canvas.drawColor(const Color(0xffffffff), BlendMode.src);
    for (final edge in snapshot.connections) {
      final from = byId[edge.from], to = byId[edge.to];
      if (from == null || to == null) continue;
      final a = from.bounds.center, b = to.bounds.center;
      final paint = Paint()
        ..strokeWidth = 2
        ..color = Color(edge.color == 0 ? 0xff526b80 : edge.color);
      canvas.drawLine(a, b, paint);
      if (edge.label.isNotEmpty && edge.showLabel) {
        PaperText.label(edge.label, (a + b) / 2).paint(canvas);
      }
    }
    final decoded = <ui.Image>[];
    ui.Picture? picture;
    try {
      for (final c in snapshot.cards.where((c) => c.bounds.overlaps(clip))) {
        final rect = c.contentBounds ?? c.bounds;
        canvas.save();
        canvas.translate(rect.center.dx, rect.center.dy);
        canvas.rotate(c.rotation);
        canvas.translate(-rect.center.dx, -rect.center.dy);
        final shape = RRect.fromRectAndRadius(rect, const Radius.circular(9));
        canvas.drawRRect(shape, Paint()..color = const Color(0xfffbfcfe));
        canvas.save();
        canvas.clipRRect(shape);
        if(c.tiles.isNotEmpty){
          final ratio=rect.width/c.paperWidth;
          for(final tile in c.tiles){
            final region=tile.region;
            final target=Rect.fromLTWH(rect.left,rect.top+36+region.top*ratio,rect.width,region.height*ratio);
            if(c.rotation==0&&!target.overlaps(clip))continue;
            final codec=await ui.instantiateImageCodec(tile.bytes);
            try{
              final image=(await codec.getNextFrame()).image;
              decoded.add(image);
              paintImage(canvas:canvas,rect:target,image:image,fit:BoxFit.fill,filterQuality:FilterQuality.high);
            }finally{codec.dispose();}
          }
          PaperText.card(c).first.paint(canvas);
        }else if (c.image case final bytes?) {
          final codec = await ui.instantiateImageCodec(
            bytes,
            targetWidth: math.min(3072, (scale * rect.width).ceil()),
            allowUpscaling: false,
          );
          try {
            final image = (await codec.getNextFrame()).image;
            decoded.add(image);
            paintImage(
              canvas: canvas,
              rect: c.imageBounds??rect,
              image: image,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.high,
            );
          } finally {
            codec.dispose();
          }
        } else {
          for (final line in PaperText.card(c)) {
            line.paint(canvas);
          }
        }
        canvas.restore();
        canvas.drawRRect(
          shape,
          Paint()
            ..color = const Color(0xffcad4de)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1,
        );
        canvas.restore();
      }
      if (ink) {
        for(final label in snapshot.labels){
          if(!label.region.overlaps(clip))continue;
          final codec=await ui.instantiateImageCodec(label.bytes);
          try{
           final image=(await codec.getNextFrame()).image;
           decoded.add(image);
           paintImage(canvas:canvas,rect:label.region,image:image,fit:BoxFit.fill,filterQuality:FilterQuality.high);
          }finally{codec.dispose();}
        }
        for (final stroke in snapshot.strokes.where(
          (s) => s.bounds.overlaps(clip),
        )) {
          for (final path in inkPaths(stroke)) {
            path.draw(canvas);
          }
        }
      }
      picture = recorder.endRecording();
      final image = await picture.toImage(w, h);
      try {
        final data = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } finally {
        image.dispose();
      }
    } finally {
      (picture ?? recorder.endRecording()).dispose();
      for (final image in decoded) {
        image.dispose();
      }
    }
  }
}

// Use the encoded-stream constructor, replacing its default JPEG filter with
// PDF's lossless FlateDecode. Only compressed tiles live until document.save.
PdfImage _losslessTile(PdfDocument doc, int w, int h, Uint8List rgb) {
  final data = Uint8List.fromList(zlib.encode(rgb));
  return PdfImage.jpegStream(
    doc,
    width: w,
    height: h,
    length: data.length,
    write: (out) => out.putBytes(data),
  )..params['/Filter'] = const PdfName('/FlateDecode');
}

void paintPdfInk(
  PdfDocument doc,
  PdfGraphics g,
  Rect page,
  double scale,
  double margin,
  Iterable<StudyStroke> strokes,
  List<PaperTile> labels,
) {
  for (final label in labels) {
    final r = label.region;
    if (r.overlaps(page)) {
      g.drawImage(
        PdfImage.file(doc, bytes: label.bytes),
        margin + (r.left - page.left) * scale,
        margin + (page.bottom - r.bottom) * scale,
        r.width * scale,
        r.height * scale,
      );
    }
  }
  double px(Offset p) => margin + (p.dx - page.left) * scale;
  double py(Offset p) => margin + (page.bottom - p.dy) * scale;
  g.setLineJoin(PdfLineJoin.round);
  for (final stroke in strokes.where((s) => s.bounds.overlaps(page))) {
    for (final path in inkPaths(stroke)) {
      final color = path.color;
      g.setColor(PdfColor(color.r, color.g, color.b));
      g.setGraphicState(PdfGraphicState(opacity: color.a));
      g.setLineCap(path.square ? PdfLineCap.square : PdfLineCap.round);
      final start = path.points.first;
      if (path.points.length == 1) {
        final r = path.width * scale / 2;
        if (path.square) {
          g.drawRect(px(start) - r, py(start) - r, 2 * r, 2 * r);
        } else {
          g.drawEllipse(px(start), py(start), r, r);
        }
        g.fillPath();
      } else {
        g.setLineWidth(path.width * scale);
        g.moveTo(px(start), py(start));
        for (final p in path.points.skip(1)) {
          g.lineTo(px(p), py(p));
        }
        g.strokePath();
      }
    }
  }
}
