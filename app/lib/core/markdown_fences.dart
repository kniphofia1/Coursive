// CommonMark 4.5. An info string after backticks cannot itself contain
// backticks. Closing fences must match the opening character and length.
final _opening = RegExp(r'^ {0,3}(`{3,}|~{3,})([^\r\n]*)\r?$');
final _closing = RegExp(r'^ {0,3}(`{3,}|~{3,})[ \t]*\r?$');
RegExpMatch? markdownFence(String line) {
  final match = _opening.firstMatch(line);
  if (match != null && match[1]!.startsWith('`') && match[2]!.contains('`')) {
    return null;
  }
  return match;
}

String? fabricFenceMarker(String line) => markdownFence(line)?[1];

bool closesFabricFence(String line, String marker) =>
    marker.isNotEmpty &&
    (_closing.firstMatch(line)?[1]?.startsWith(marker) ?? false);
