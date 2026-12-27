import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/services.dart' show rootBundle;

/// Binary search the compact index. Only paths for requested code points are
/// materialized. See third_party/centerlines/pack.py for the wire format.
class InkCenterlines {
  InkCenterlines._(this._han, this._simplex);
  final ByteData _han, _simplex;
  static Future<InkCenterlines>? _loading;
  static Future<InkCenterlines> load() => _loading ??= _read();

  static Future<InkCenterlines> _read() async {
    final han = await rootBundle.load('assets/handwriting/han.bin');
    final simplex = await rootBundle.load('assets/handwriting/simplex.bin');
    return InkCenterlines._(han, simplex);
  }

  List<List<Offset>>? glyph(int rune) {
    final bytes = rune >= 0x3400 && rune <= 0x9fff ? _han : _simplex;
    int word(int at) => bytes.getUint32(at, Endian.little);
    final start =
        bytes.buffer
            .asUint8List(bytes.offsetInBytes, bytes.lengthInBytes)
            .indexOf(0) +
        1;
    var low = 0, high = word(start);
    while (low < high) {
      final mid = (low + high) ~/ 2;
      final at = start + 4 + mid * 8;
      final code = word(at);
      if (rune < code) {
        high = mid;
      } else if (rune > code) {
        low = mid + 1;
      } else {
        var offset = word(at + 4);
        int byte() => bytes.getUint8(offset++);
        return List.generate(
          byte(),
          (_) => List.generate(
            byte(),
            (_) => Offset(byte().toDouble(), byte().toDouble()),
            growable: false,
          ),
          growable: false,
        );
      }
    }
    return null;
  }
}
