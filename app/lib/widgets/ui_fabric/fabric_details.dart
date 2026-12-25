import '../../core/markdown_fences.dart';

typedef Disclosure = ({String title, String body, int end});

final _tags = RegExp(r'</?(?:details|summary)>', caseSensitive: false);

/// Single forward pass. Unmatched starts remain prose. Retrying a suffix
/// search from every opening tag would be quadratic on interrupted output.
Map<int, Disclosure> markdownDisclosures(String text) {
  final result = <int, Disclosure>{};
  if (!text.contains(RegExp('<details>', caseSensitive: false))) return result;
  int? start, header, titleStart, titleEnd, bodyStart;
  String? fence;
  var offset = 0;
  for (final line in text.split('\n')) {
    if (fence != null) {
      if (closesFabricFence(line, fence)) fence = null;
    } else if ((fence = fabricFenceMarker(line)) == null) {
      final first = line.length - line.trimLeft().length;
      for (final match in _tags.allMatches(line)) {
        final at = offset + match.start, end = offset + match.end;
        switch (match[0]!.toLowerCase()) {
          case '<details>':
            if (match.start != first) continue;
            start = offset;
            header = end;
            titleStart = titleEnd = bodyStart = null;
          case '<summary>':
            if (header == null || titleStart != null) continue;
            if (text.substring(header, at).trim().isEmpty) titleStart = end;
            header = null;
          case '</summary>':
            if (titleStart == null || titleEnd != null) continue;
            titleEnd = at;
            bodyStart = end;
          case '</details>':
            if (start != null &&
                titleStart != null &&
                titleEnd != null &&
                bodyStart != null) {
              result[start] = (
                title: text.substring(titleStart, titleEnd).trim(),
                body: text.substring(bodyStart, at).trim(),
                end: end,
              );
            }
            start = header = titleStart = titleEnd = bodyStart = null;
        }
      }
    }
    offset += line.length + 1;
  }
  return result;
}
