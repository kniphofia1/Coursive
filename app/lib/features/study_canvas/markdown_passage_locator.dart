import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'text_fingerprint.dart';

typedef PassageRange = ({int start, int end});

int? markdownReaderSectionOffset(String id) {
  final parts = id.split('-');
  if (parts.length != 4 || parts.first != 'md' || !parts[1].startsWith('s')) {
    return null;
  }
  return int.tryParse(parts[1].substring(1));
}

int? markdownBlockIndex(String id) {
  if (markdownReaderSectionOffset(id) != null) return -1;
  final parts = id.split('-');
  if (parts.length != 4 || parts.first != 'md') return null;
  final index = int.tryParse(parts[1]);
  return index == null ? null : index - 1;
}

PassageRange? markdownRenderedOffsets(String id) {
  final parts = id.split('-');
  if (parts.length != 4 || parts.first != 'md') return null;
  final start = int.tryParse(parts[2]), end = int.tryParse(parts[3]);
  return start != null && end != null ? (start: start, end: end) : null;
}

bool _boundary(String text, int at) =>
    at >= 0 &&
    at <= text.length &&
    (at == 0 || at == text.length || text.codeUnitAt(at) & 0xfc00 != 0xdc00);

bool _valid(String text, PassageRange range) =>
    range.end > range.start &&
    _boundary(text, range.start) &&
    _boundary(text, range.end);

/// Validates both native selection fingerprints and daemon source_slice hashes.
class PassageRevision {
  PassageRevision(this.text);
  final String text;
  late final hash = textFingerprint(text);
  late final _daemonHash = sha256.convert(utf8.encode(text)).toString();

  bool accepts(String fingerprint) {
    if (fingerprint.isEmpty) return true;
    if (fingerprint.length == 64) return fingerprint == _daemonHash;
    return fingerprint == hash || fingerprint == 'source-$hash';
  }

  PassageRange? source(String quote, PassageRange saved, String fingerprint) {
    if (quote.isEmpty || !accepts(fingerprint)) return null;
    if (saved != (start: 0, end: 0)) {
      return _valid(text, saved) &&
              text.substring(saved.start, saved.end) == quote
          ? saved
          : null;
    }
    final at = text.indexOf(quote);
    return at >= 0 &&
            _boundary(text, at) &&
            _boundary(text, at + quote.length) &&
            at == text.lastIndexOf(quote)
        ? (start: at, end: at + quote.length)
        : null;
  }
}

/// Maps actual selectable text runs, in UTF-16 units, into this rendering's
/// slice of the document. A generated glyph has no source coordinate. A run
/// with different earliest and latest alignments cannot prove an occurrence.
class MarkdownPassageLocator {
  MarkdownPassageLocator({
    required this.revision,
    required this.body,
    required this.base,
    required this.isReaderSection,
    required this.runs,
    this.mathSources = const [],
  });
  final PassageRevision revision;
  final String body;
  final int base;
  final bool isReaderSection;
  final List<String> runs;
  final List<String?> mathSources;
  late final display = runs.join();
  late final _offsets = _align();

  List<int?> _align() {
    final result = List<int?>.filled(display.length, null);
    // Link destinations are not selectable. Mask them without changing offsets.
    var searchable = body.replaceAllMapped(
      RegExp(r'\]\([^()\n]*\)'),
      (m) => '\u0000' * m[0]!.length,
    );
    if (runs.contains('•')) {
      searchable = searchable.replaceAllMapped(
        RegExp(r'^([ \t]*)[-*+](?=[ \t])', multiLine: true),
        (m) => '${m[1]}•',
      );
    }
    var cursor = 0;
    final earliest = <int>[];
    for (final run in runs) {
      final at = searchable.indexOf(run, cursor);
      if (at < 0 && run.trim().isNotEmpty && searchable.contains(run)) {
        // The renderer introduced or reordered a duplicate. The earlier
        // alignment can no longer identify which occurrence was selectable.
        return result;
      }
      if (at < 0 || run.trim().isEmpty) {
        earliest.add(-1);
        continue;
      }
      earliest.add(at);
      cursor = at + run.length;
    }
    var limit = body.length, visible = display.length;
    for (var i = runs.length - 1; i >= 0; i--) {
      final run = runs[i];
      visible -= run.length;
      if (earliest[i] < 0) continue;
      final at = searchable.lastIndexOf(run, limit - run.length);
      if (at == earliest[i]) {
        for (var j = 0; j < run.length; j++) {
          result[visible + j] = base + at + j;
        }
      }
      limit = at;
    }
    return result;
  }

  PassageRange? toSource(PassageRange rendered, String quote) {
    if (!_valid(display, rendered) || !_matches(rendered, quote)) return null;
    final start = _offsets[rendered.start], last = _offsets[rendered.end - 1];
    if (start == null || last == null || last < start) return null;
    var sawPlaceholder = false;
    // Synthetic list markers, inline math placeholders and whitespace may occur between real runs.
    for (var i = rendered.start; i < rendered.end; i++) {
      if (display[i] == '\uFFFC') sawPlaceholder = true;
      if (_offsets[i] == null && !_layoutGlyph.hasMatch(display[i])) {
        return null;
      }
    }
    if (sawPlaceholder &&
        !_rawContainsQuotedFormulas(
          revision.text.substring(start, last + 1),
          quote,
        )) {
      return null;
    }
    return (start: start, end: last + 1);
  }

  static final _mathSpan = RegExp(r'\$\$?([^\$\n]+)\$\$?');

  static List<String> _extractFormulas(String s) => [
    for (final m in _mathSpan.allMatches(s))
      if ((m.group(1)?.trim() ?? '').isNotEmpty) m.group(1)!.trim(),
  ];

  bool _rawContainsQuotedFormulas(String rawSlice, String quote) {
    final rawMath = _extractFormulas(rawSlice);
    final quotedMath = _extractFormulas(quote);
    if (rawMath.isEmpty || rawMath.length != quotedMath.length) return false;
    for (var i = 0; i < rawMath.length; i++) {
      if (rawMath[i] != quotedMath[i]) return false;
    }
    return true;
  }

  // Flutter inserts line breaks when copying between selectable paragraphs,
  // and inline math widgets serialize their TeX source instead of '\uFFFC'.
  bool _matches(PassageRange range, String quote) {
    final slice = display.substring(range.start, range.end);
    if (!slice.contains('\uFFFC')) {
      return slice == quote ||
          slice.replaceAll('\n', '') == quote.replaceAll('\n', '');
    }
    if (mathSources.length != runs.length) return false;
    final cleanQuote = quote.replaceAll('\n', '');
    if (cleanQuote.trim().isEmpty) return false;
    final pattern = StringBuffer('^');
    final partials = <String>[];
    var cursor = 0;
    for (var i = 0; i < runs.length; i++) {
      final run = runs[i], next = cursor + run.length;
      final from = range.start > cursor ? range.start - cursor : 0;
      final to = range.end < next ? range.end - cursor : run.length;
      cursor = next;
      if (from >= to) continue;
      if (run.contains('\uFFFC')) {
        final src = mathSources[i]?.trim();
        if (src == null || src.isEmpty) return false;
        if (from == 0 && to == run.length) {
          pattern.write(r'\$\$?\s*' + RegExp.escape(src) + r'\s*\$\$?');
        } else {
          partials.add(src);
          pattern.write(r'\$\$?([^\$\n]+)\$\$?');
        }
      } else {
        pattern.write(
          RegExp.escape(run.substring(from, to).replaceAll('\n', '')),
        );
      }
    }
    pattern.write(r'$');
    final match = RegExp(pattern.toString()).firstMatch(cleanQuote);
    if (match == null) return false;
    for (var i = 0; i < partials.length; i++) {
      final sub = match.group(i + 1)?.trim() ?? '';
      if (sub.isEmpty || !partials[i].contains(sub)) return false;
    }
    return true;
  }

  static final _layoutGlyph = RegExp(r'[\s•◦▪\uFFFC]');

  PassageRange? toRendered({
    required PassageRange saved,
    required String quote,
    required String fingerprint,
    PassageRange? rendered,
    int? readerSectionOffset,
    int? currentSectionOffset,
  }) {
    if (!revision.accepts(fingerprint) || quote.isEmpty) return null;
    if (saved == (start: 0, end: 0) &&
        isReaderSection &&
        readerSectionOffset != null) {
      final sameSection =
          readerSectionOffset == currentSectionOffset &&
          fingerprint == 'source-${revision.hash}' &&
          rendered != null &&
          _valid(display, rendered) &&
          _matches(rendered, quote);
      return sameSection ? rendered : null;
    }
    if (saved == (start: 0, end: 0) &&
        rendered != null &&
        _valid(display, rendered) &&
        _matches(rendered, quote)) {
      final wholeCard =
          !isReaderSection &&
          readerSectionOffset == null &&
          fingerprint == revision.hash;
      if (wholeCard) return rendered;
    }
    final raw = revision.source(quote, saved, fingerprint);
    if (raw == null) return null;
    final start = _offsets.indexOf(raw.start),
        end = _offsets.indexOf(raw.end - 1);
    if (start >= 0 && end >= start) return (start: start, end: end + 1);
    // A daemon slice can include surrounding Markdown delimiters.
    final first = _offsets.indexWhere(
      (at) => at != null && at >= raw.start && at < raw.end,
    );
    final last = _offsets.lastIndexWhere(
      (at) => at != null && at >= raw.start && at < raw.end,
    );
    if (first < 0 ||
        !_delimiters.hasMatch(
          revision.text.substring(raw.start, _offsets[first]!),
        ) ||
        !_delimiters.hasMatch(
          revision.text.substring(_offsets[last]! + 1, raw.end),
        )) {
      return null;
    }
    return (start: first, end: last + 1);
  }

  static final _delimiters = RegExp(r'^[\s*_~#`\[\]-]*$');
}

/// The unchanged ends of an edit are the only ranges safe to translate.
class MarkdownPassageEdit {
  MarkdownPassageEdit(String before, String after)
    : old = PassageRevision(before),
      next = PassageRevision(after) {
    final shorter = before.length < after.length ? before.length : after.length;
    while (_prefix < shorter &&
        before.codeUnitAt(_prefix) == after.codeUnitAt(_prefix)) {
      _prefix++;
    }
    while (_suffix < shorter - _prefix &&
        before.codeUnitAt(before.length - _suffix - 1) ==
            after.codeUnitAt(after.length - _suffix - 1)) {
      _suffix++;
    }
  }
  final PassageRevision old, next;
  int _prefix = 0, _suffix = 0;

  PassageRange? move(PassageRange range, String quote, String fingerprint) {
    if (range.end <= range.start ||
        old.source(quote, range, fingerprint) == null) {
      return null;
    }
    if (range.end <= _prefix) return range;
    if (range.start < old.text.length - _suffix) return null;
    final delta = next.text.length - old.text.length;
    return (start: range.start + delta, end: range.end + delta);
  }
}
