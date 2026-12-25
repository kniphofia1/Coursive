import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

typedef RenderTile = Future<Uint8List> Function(int x, int y, int w, int h);

/// Assemble a single PNG in scanline order without allocating the complete
/// bitmap or asking the GPU for a surface larger than one tile.
Future<void> streamPng(
  File target,
  int width,
  int height,
  int dpi,
  RenderTile render,
) async {
  if (width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff) {
    throw RangeError('Invalid image size');
  }
  final out = target.openWrite();
  final chunks = _PngChunks(out);
  try {
    out.add([137, 80, 78, 71, 13, 10, 26, 10]);
    chunks.chunk(
      'IHDR',
      (ByteData(13)
            ..setUint32(0, width)
            ..setUint32(4, height)
            ..setUint8(8, 8)
            ..setUint8(9, 6))
          .buffer
          .asUint8List(),
    );
    final ppm = (dpi / .0254).round();
    chunks.chunk(
      'pHYs',
      (ByteData(9)
            ..setUint32(0, ppm)
            ..setUint32(4, ppm)
            ..setUint8(8, 1))
          .buffer
          .asUint8List(),
    );
    final encoder = ZLibEncoder().startChunkedConversion(chunks);
    final stride = width * 4 + 1;
    final band = math.max(1, math.min(512, (8 << 20) ~/ stride));
    for (var y = 0; y < height; y += band) {
      final h = math.min(band, height - y);
      final rows = Uint8List(stride * h);
      for (var x = 0; x < width; x += 1536) {
        final w = math.min(1536, width - x);
        final rgba = await render(x, y, w, h);
        for (var j = 0; j < h; j++) {
          final start = stride * j + x * 4 + 1;
          rows.setRange(start, start + w * 4, rgba, j * w * 4);
        }
      }
      encoder.add(rows);
      await out.flush();
    }
    encoder.close();
    chunks.chunk('IEND', const []);
  } finally {
    await out.close();
  }
}

class _PngChunks implements Sink<List<int>> {
  _PngChunks(this.out);
  final IOSink out;
  void word(int n) =>
      out.add((ByteData(4)..setUint32(0, n)).buffer.asUint8List());
  void chunk(String name, List<int> bytes) {
    final tag = ascii.encode(name);
    word(bytes.length);
    out.add(tag);
    out.add(bytes);
    word(getCrc32(bytes, getCrc32(tag)));
  }

  @override
  void add(List<int> data) {
    if (data.isNotEmpty) chunk('IDAT', data);
  }

  @override
  void close() {}
}
