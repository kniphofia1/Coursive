import 'study_reference.dart';

/// Raw UTF-16 offset of the student-visible body of a Coursive note.
int coursiveMarkdownBodyStart(String markdown) {
  if (!markdown.startsWith('---')) return 0;
  final prefix = RegExp(r'^---\r?\n(?:[^\n]*\n){0,24}?---(?:\r?\n|$)')
      .firstMatch(markdown);
  if (prefix == null ||
      !RegExp(
        r'^schema: coursive/note@1\r?$',
        multiLine: true,
      ).hasMatch(prefix[0]!)) {
    return 0;
  }
  return prefix.end;
}

/// A rendered citation and its exact UTF-16 span in the original Markdown.
typedef MarkdownTime = ({int offset, String raw, String label, TimeRef ref});

String lectureTimeUri(String id, int seconds, [int? endMs]) => Uri(
  scheme: 'coursive',
  host: id.isEmpty ? 'seek' : 'lecture',
  pathSegments: id.isEmpty ? null : [id],
  queryParameters: {
    't': '$seconds',
    if (endMs != null) 'end': '${endMs ~/ 1000}',
  },
).toString();

const _clock = r'\d{1,2}:\d{2}(?::\d{2})?';
final _clockLabel = RegExp(
  '^$_clock(?:\\s*[–—~-]\\s*$_clock)?'
  r'$',
);
final _timestamp = RegExp(
  r'(?<![!\\])\[([^\[\]\n]*)\]\((coursive(?:-app)?://[^\s)]*)\)'
  '|'
  '(?<![!\\\\])\\[($_clock)\\](?:\\s*[–—~-]\\s*\\[($_clock)\\])?(?![\\[(])',
);

int _seconds(String clock) =>
    clock.split(':').fold(0, (a, b) => a * 60 + int.parse(b));

String linkifyPlain(
  String text, {
  String lectureId = '',
  int offset = 0,
  String? Function(MarkdownTime)? onTime,
}) => text.replaceAllMapped(_timestamp, (m) {
  final raw = m[0]!;
  final url = m[2];
  if (url != null) {
    final ref = CoursiveRef.parse(url);
    // Named recording citations retain the existing preview and return navigation.
    if (ref is! TimeRef || onTime == null || !_clockLabel.hasMatch(m[1]!)) {
      return raw;
    }
    final target = onTime((
      offset: offset + m.start,
      raw: raw,
      label: m[1]!,
      ref: ref,
    ));
    return target == null ? raw : '[${m[1]}]($target)';
  }
  final start = _seconds(m[3]!);
  final end = m[4] == null ? null : _seconds(m[4]!) * 1000;
  final label = m[4] == null ? m[3]! : '${m[3]}–${m[4]}';
  final target =
      onTime?.call((
        offset: offset + m.start,
        raw: raw,
        label: label,
        ref: TimeRef('', start, endMs: end),
      )) ??
      lectureTimeUri(lectureId, start, end);
  return '[$label]($target)';
});

// Regions that must reach the renderer untouched, in priority order, plus the
// two repairs: bare math environments and `$ x $` with padding spaces.
final _regions = RegExp(
  [
    r'(\$\$[\s\S]*?\$\$)', // 1 display $$
    r'(\\\[[\s\S]*?\\\])', // 2 display \[ \]
    r'(\\\([\s\S]*?\\\))', // 3 inline \( \)
    r'(`[^`\n]*`)', // 4 inline code
    r'(\\begin\{((?:equation|align|gather|multline|aligned|gathered|alignat|cases|array|split|[pbvBV]?matrix)\*?)\}[\s\S]*?\\end\{\6\})', // 5 bare environment (6 = name)
    r'(?<![\\$])\$ +([^$\n]+?) +\$(?!\$)', // 7 spaced inline
    r'((?<![\\$])\$[^$\n]+?\$(?!\$))', // 8 inline $
  ].join('|'),
);

// Display only. A fence nested in a list item is indented by the item's
// content offset, so its code keeps literal timestamps at any indentation.
// Validation and block parsing keep the strict CommonMark rule.
final _looseFence = RegExp(r'^[ \t]*(`{3,}|~{3,})([^\r\n]*)\r?$');
String? _displayFence(String line) {
  final match = _looseFence.firstMatch(line);
  if (match == null || match[1]!.startsWith('`') && match[2]!.contains('`')) {
    return null;
  }
  return match[1];
}

bool _closesDisplayFence(String line, String marker) {
  final candidate = line.trim();
  return candidate.startsWith(marker) &&
      candidate.split('').every((c) => c == marker[0]);
}

final _rewriteMarker = RegExp(r'\[|==|\\|\$');
final _mathy = RegExp(r'[\\^_=]');
final _cjk = RegExp(r'[㐀-鿿]');

/// Prepares model-written Markdown for rendering. Fenced and inline code and
/// all math stay as written; bare `\begin{aligned}…` blocks get `$$`
/// delimiters, `$ x $` loses its padding when it is clearly math, and
/// `[mm:ss]` timestamps elsewhere become `coursive://` links.
String prepareMarkdown(
  String md, {
  String lectureId = '',
  String? Function(MarkdownTime)? onTime,
}) {
  // Only timestamps, highlights, bare environments and padded math rewrite prose.
  if (!_rewriteMarker.hasMatch(md)) {
    // The line loop also emits a newline for a final empty line.
    return md.endsWith('\n') ? '$md\n' : md;
  }
  final out = StringBuffer();
  final text = StringBuffer();
  String? fence;
  var offset = 0;
  void flushText() {
    if (text.isEmpty) return;
    out.write(_prepareText(text.toString(), lectureId, offset, onTime));
    offset += text.length;
    text.clear();
  }

  for (final line in md.split('\n')) {
    final opening = fence == null ? _displayFence(line) : null;
    if (fence != null || opening != null) {
      flushText();
      out.write('$line\n');
      offset += line.length + 1;
      if (fence == null) {
        fence = opening;
      } else if (_closesDisplayFence(line, fence)) {
        fence = null;
      }
    } else {
      text.write('$line\n');
    }
  }
  flushText();
  final s = out.toString();
  return md.endsWith('\n') ? s : s.substring(0, s.length - 1);
}

String _highlightProse(String text)=>text.replaceAllMapped(
  RegExp(r'(?<![\\=])==([^\s=\[\]\n](?:[^=\[\]\n]*?[^\s=\[\]\n])?)==(?![=])'),
  (m)=>'[${m[1]}](coursive-highlight:mark)',
);

String _prepareText(
  String s,
  String lectureId,
  int offset,
  String? Function(MarkdownTime)? onTime,
) {
  final buf = StringBuffer();
  var at = 0;
  for (final m in _regions.allMatches(s)) {
    buf.write(
      _highlightProse(linkifyPlain(
        s.substring(at, m.start),
        lectureId: lectureId,
        offset: offset + at,
        onTime: onTime,
      )),
    );
    if (m[5] != null) {
      buf.write('\n\$\$\n${m[5]}\n\$\$\n');
    } else if (m[7] != null) {
      final body = m[7]!;
      buf.write(
        _mathy.hasMatch(body) && !_cjk.hasMatch(body) ? '\$$body\$' : m[0],
      );
    } else {
      buf.write(m[0]);
    }
    at = m.end;
  }
  buf.write(
    _highlightProse(linkifyPlain(
      s.substring(at),
      lectureId: lectureId,
      offset: offset + at,
      onTime: onTime,
    )),
  );
  return buf.toString();
}
