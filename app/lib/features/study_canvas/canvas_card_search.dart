import 'study_document.dart';

/// Excerpts are built only for rows the list actually renders.
class CanvasCardHit {
  CanvasCardHit(this._card, this._heading, {this._text, this._start = 0});
  final StudyCard _card;
  final String _heading;
  final String? _text;
  final int _start;
  String get id => _card.id;
  late final String _preview = _excerpt(_text ?? _card.contentText, _start);
  String get title => _heading.isEmpty ? _preview : _heading;
  String get snippet =>
      _heading.isEmpty || _heading == _preview ? '' : _preview;
}

/// Lives only for the open dialog. Flattened answer blocks and folded text
/// share one budget of 4M UTF-16 code units. Plain notes use string identity.
class CanvasCardSearch {
  CanvasCardSearch(this.document, this.header);
  final StudyDocument document;
  final String Function(StudyCard card) header;
  final _folded = Map<String, ({String text, bool complete})>.identity();
  static final _literalRun = RegExp(
    r'[0-9\u4e00-\u9fff][0-9\u4e00-\u9fff ._/-]+',
  );
  final _joined = Map<StudyCard, String>.identity();
  static const _budget = 4 * 1024 * 1024;
  int _remaining = _budget;
  late int _edit = document.edit;

  String _body(StudyCard card) {
    if (!card.generated && card.responses.isEmpty) return card.text;
    final cached = _joined[card];
    if (cached != null) return cached;
    final text = card.contentText;
    if (text.length <= _remaining) {
      _joined[card] = text;
      _remaining -= text.length;
    }
    return text;
  }

  int _findFolded(String text, String needle, String? literal) {
    final cached = _folded[text];
    if (cached != null) {
      final start = cached.text.indexOf(needle);
      if (start >= 0 || cached.complete) return start;
    }
    // Reject missing page numbers and CJK phrases before folding long notes.
    if (literal != null && !text.contains(literal)) return -1;
    // Check the opening paragraph cheaply. A miss must always fall through
    // to the whole text, including the seam.
    if (cached == null && text.length > 512 && needle.length <= 96) {
      final head = text.substring(0, 128).toLowerCase();
      final start = head.indexOf(needle);
      if (start >= 0) {
        if (text.length <= _remaining) {
          _folded[text] = (text: head, complete: false);
          _remaining -= head.length;
        }
        return start;
      }
    }
    final lower = text.toLowerCase();
    final extra = lower.length - (cached?.text.length ?? 0);
    if (extra <= _remaining && text.isNotEmpty) {
      _folded[text] = (text: lower, complete: true);
      _remaining -= extra;
    }
    return lower.indexOf(needle);
  }

  /// Literal search in stack order within each group. Never load linked
  /// files or expose the contents of hidden layers.
  List<CanvasCardHit> find(String query) {
    if (_edit != document.edit) {
      _edit = document.edit;
      _remaining = _budget;
      _joined.clear();
      _folded.clear();
    }
    final needle = query.trim();
    final lower = needle.toLowerCase();
    final fold = needle.toUpperCase() != lower;
    final literal = fold ? _literalRun.firstMatch(needle)?.group(0) : null;
    final titles = <CanvasCardHit>[], bodies = <CanvasCardHit>[];
    for (final card in document.cards.reversed) {
      if (!card.onCanvas || !document.visible(card.layer)) continue;
      final title = header(card).trim();
      final byTitle =
          needle.isEmpty ||
          (fold ? title.toLowerCase() : title).contains(lower);
      if (byTitle) {
        titles.add(CanvasCardHit(card, title));
        continue;
      }
      final text = _body(card);
      final start = fold
          ? _findFolded(text, lower, literal)
          : text.indexOf(lower);
      if (start >= 0) {
        bodies.add(CanvasCardHit(card, title, text: text, start: start));
      }
    }
    return titles..addAll(bodies);
  }
}

final _spaces = RegExp(r'\s+');

String _excerpt(String text, int match) {
  // Slice before collapsing whitespace so a long reader doesn't get copied
  // into the results list. Keep both halves of a supplementary character.
  var start = (match - 16).clamp(0, text.length);
  var end = (start + 96).clamp(0, text.length);
  bool lowSurrogate(int at) =>
      at < text.length && (text.codeUnitAt(at) & 0xfc00) == 0xdc00;
  if (start > 0 && lowSurrogate(start)) start--;
  if (lowSurrogate(end)) end++;
  final body = text.substring(start, end).replaceAll(_spaces, ' ').trim();
  return '${start == 0 ? '' : '…'}$body${end == text.length ? '' : '…'}';
}
