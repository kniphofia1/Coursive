/// A validated, immutable selection. Source access and quotation checks belong
/// to the library. No document or player instance crosses the action boundary.
class SelectionContext {
  SelectionContext._(this._data);
  final Map<String, dynamic> _data;
  String get kind => _data['kind'] as String;
  String get quote => _data['quote'] as String;
  String get cardId => _data['card_id'] as String;
  Map<String, dynamic> toJson() => _data;

  static final _id = RegExp(r'^[A-Za-z0-9_.:-]{1,256}$');
  static bool _ref(Object? v) => v is String && _id.hasMatch(v);
  static bool _offset(Object? v) => v is num && v >= 0 && v <= 9007199254740991 && v == v.truncate();

  static bool _box(Object? r) => switch (r) {
    [num x, num y, num w, num h] =>
      x >= 0 && y >= 0 && w > 0 && h > 0 && x + w <= 1 && y + h <= 1,
    _ => false,
  };

  static SelectionContext? parse(Map<String, dynamic> data) {
    final s = Map<String, dynamic>.of(data);
    final quote = s['quote'];
    if (!_ref(s['card_id']) ||
        quote is! String ||
        quote.trim().isEmpty ||
        quote.length > 8192) {
      return null;
    }
    bool only(Set<String> keys) =>
        s.keys.every({'kind', 'card_id', 'quote', ...keys}.contains);
    if (s['kind'] == 'subtitle') {
      final start = s['start_ms'], end = s['end_ms'], sentence = s['sentence'];
      if (!only({'media_ref', 'start_ms', 'end_ms', 'sentence'}) ||
          !_ref(s['media_ref']) ||
          !_offset(start) ||
          !_offset(end) ||
          start >= end) {
        return null;
      }
      s['start_ms'] = (start as num).toInt();
      s['end_ms'] = (end as num).toInt();
      if (s.containsKey('sentence') &&
          (sentence is! String ||
              sentence.length > 8192 ||
              !sentence.contains(quote))) {
        return null;
      }
    } else {
      final r = s['utf16_range'];
      if (r is! List ||
          r.length != 2 ||
          !r.every(_offset) ||
          r[1] - r[0] != quote.length) {
        return null;
      }
      s['utf16_range'] = List<int>.unmodifiable(r.cast<num>().map((n) => n.toInt()));
      if (s['kind'] == 'pdf') {
        final boxes = s['rects'];
        if (!only({'utf16_range', 'page', 'rects'}) ||
            !_offset(s['page']) ||
            s['page'] == 0 ||
            boxes is! List ||
            boxes.isEmpty ||
            boxes.length > 1024 ||
            !boxes.every(_box)) {
          return null;
        }
        s['page'] = (s['page'] as num).toInt();
        s['rects'] = List.unmodifiable([
          for (final box in boxes) List<num>.unmodifiable(box as List),
        ]);
      } else if (s['kind'] != 'markdown' || !only({'utf16_range'})) {
        return null;
      }
    }
    return SelectionContext._(Map.unmodifiable(s));
  }
}
