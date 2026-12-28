import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../core/markdown_fences.dart';
import 'fabric_details.dart';

export '../../core/markdown_fences.dart'
    show fabricFenceMarker, closesFabricFence;

const fabricKinds = {
  'steps',
  'formula',
  'plot',
  'check',
  'cards',
  'compare',
  'flow',
  'actions',
  'ref',
};
const maxFabricBlocks = 4;
const _maxBytes = 4096;
const _maxLines = 64;
final _blockMarker = RegExp(r'ui:|[\[<|]');
final _language = RegExp(r'^ui:([^\s]+)');
final _title = RegExp(r'(\s|^)title\s*=\s*"([^"]*)"');
final _field = RegExp(r'^([a-zA-Z_]\w*(?:\s+\w+)?)\s*[:：]\s*(.*)$');
final fabricEdge = RegExp(
  r'^([\w-]+)(?:\[(.*?)\])?\s*->\s*([\w-]+)(?:\[(.*?)\])?\s*(?:[:：]\s*(.*))?$',
);

final _compactRef = RegExp(r'^kind\s*[:：]\s*(\w+)\s+id\s*[:：]\s*(\S+)$');
final _bullet = RegExp(r'^(?:[-*]|\d+[.)])\s+');
final _callout = RegExp(
  r'^ *> *\[!(theorem|proof|pitfall|tip|example|warning)\](-?) *(.*)$',
  caseSensitive: false,
);
final _task = RegExp(r'^ *[-*+] +\[([xX ])\] +(.*)$');
final _separator = RegExp(r'^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)+\|?\s*$');
final fabricMarkers = RegExp(r'\[\[(?:e|next):[^\]\n]*\]\]');

typedef FabricField = (String, String);
// Escaped delimiters belong to the Markdown cell, including a final \|.
int fabricPipe(String line, [int start = 0]) {
  var escaped = false;
  for (var i = start; i < line.length; i++) {
    final unit = line.codeUnitAt(i);
    if (unit == 0x7c && !escaped) return i;
    escaped = unit == 0x5c && !escaped;
  }
  return -1;
}

List<String> fabricCells(String input, {bool table = true}) {
  final line = input.trim();
  final parts = <String>[];
  var start = table && line.startsWith('|') ? 1 : 0;
  for (var i = fabricPipe(line, start); i >= 0; i = fabricPipe(line, start)) {
    parts.add(line.substring(start, i).trim());
    start = i + 1;
  }
  if (!table || start != line.length || parts.isEmpty) {
    parts.add(line.substring(start).trim());
  }
  return parts;
}

/// Offsets always address the unmodified UTF-16 source, including CRLF.
class FabricBlock {
  FabricBlock(
    this.kind,
    this.source,
    this.body,
    this.fields, {
    required this.start,
    required this.index,
    this.closed = true,
    this.fallback = false,
    this.tier0 = false,
  });
  final String kind, source, body;
  final List<FabricField> fields;
  final int start, index;
  final bool closed, fallback, tier0;
  int get end => start + source.length;
  Iterable<String> values(String key) =>
      fields.where((f) => f.$1 == key).map((f) => f.$2);
  String value(String key) => values(key).firstOrNull ?? '';
  String get title => value('title');
  String get fallbackTitle {
    if (title.isNotEmpty) return title;
    final at = source.indexOf('\n');
    if (at < 0 || at > _maxBytes) return '';
    return _title.firstMatch(source.substring(0, at))?[2] ??
        RegExp(
          r'^[ \t]*title[ \t]*[:：][ \t]*(.+)$',
          multiLine: true,
        ).firstMatch(body.substring(0, body.length.clamp(0, _maxBytes)))?[1] ??
        '';
  }

  (String, String)? get reference {
    if (kind != 'ref' || !closed || fallback) return null;
    final type = value('kind'), id = value('id');
    if (!const {'quiz', 'timeline', 'plugin'}.contains(type) ||
        id.isEmpty ||
        id.length > 160) {
      return null;
    }
    return (type, id);
  }

  // Quoted lines lose a prefix and CRLFs become single newlines. Record
  // original line starts once so repeated timestamps map to their own spans.
  late final _quotedLines = _lineOffsets();
  List<(int, int)> _lineOffsets() {
    var raw = source.indexOf('\n') + 1, visible = 0;
    final offsets = <(int, int)>[];
    for (final line in source.substring(raw).split('\n')) {
      final prefix = RegExp(r'^ *> ?').firstMatch(line)?.end ?? 0;
      offsets.add((visible, raw + prefix));
      visible += line.length - prefix + (line.endsWith('\r') ? 0 : 1);
      raw += line.length + 1;
    }
    return offsets;
  }

  int fieldOffset(String field, int at) {
    if (tier0 &&
        source.trimLeft().startsWith('>') &&
        field == values('').firstOrNull) {
      final lines = _quotedLines;
      var low = 0, high = lines.length;
      while (low + 1 < high) {
        final mid = (low + high) ~/ 2;
        if (lines[mid].$1 <= at) {
          low = mid;
        } else {
          high = mid;
        }
      }
      return start + lines[low].$2 + at - lines[low].$1;
    }
    final local = source.indexOf(field);
    return start + (local < 0 ? 0 : local) + at;
  }

  List<String> get items => values('').toList();
  // Evidence is removed on promotion. The hash survives that edit.
  late final int _occurrence;
  late final hash = _occurrence == 0
      ? _digest
      : sha256
            .convert(utf8.encode('$_digest/$_occurrence'))
            .toString()
            .substring(0, 16);
  late final _digest = sha256
      .convert(
        utf8.encode(
          source.replaceAll(fabricMarkers, '').replaceAll('\r\n', '\n').trim(),
        ),
      )
      .toString()
      .substring(0, 16);
}

List<FabricField> parseFabricLines(
  String body, {
  String header = '',
  String kind = '',
  bool closed = true,
}) {
  final title = _title.firstMatch(header);
  final fields = <FabricField>[if (title != null) ('title', title[2]!)];
  final lines = body.split('\n');
  if (!closed) lines.removeLast();
  for (var i = 0; i < lines.length; i++) {
    final raw = lines[i];
    final line = raw.trim();
    if (line.isEmpty || line == '---') continue;
    final item = line.replaceFirst(_bullet, '');
    final ref = kind == 'ref' ? _compactRef.firstMatch(item) : null;
    if (ref != null) {
      fields.addAll([('kind', ref[1]!), ('id', ref[2]!)]);
      continue;
    }
    final m = _field.firstMatch(item);
    if ((kind == 'cards' || kind == 'steps' || kind == 'compare') &&
        item.contains('|') &&
        !const {'cols', 'title', 'verdict'}.contains(m?[1]?.toLowerCase())) {
      fields.add(('', item));
      continue;
    }
    if (m != null &&
        (item == line || const {'ask', 'seek', 'open_source'}.contains(m[1]))) {
      final key = m[1]!.replaceAll(RegExp(r'\s+'), ' ');
      final lower = key.toLowerCase();
      var value = m[2]!.trim();
      if (lower == 'tex' && value == '|') {
        final tex = <String>[];
        while (i + 1 < lines.length) {
          final next = lines[i + 1];
          final nextKey = _field.firstMatch(next.trim());
          if (next == next.trim() && nextKey != null) break;
          i++;
          tex.add(lines[i].trim());
        }
        value = tex.join('\n').trim();
      }
      fields.add((
        lower.startsWith('param ') ? 'param ${key.substring(6)}' : lower,
        value,
      ));
    } else {
      fields.add(('', item));
    }
  }
  return fields;
}

/// Skip entire ordinary fences, including nested examples inside longer fences.
/// Each section starts with its document prefix count, independent of build order.
Iterable<FabricBlock> fabricBlocks(
  String text, {
  int preceding = 0,
  bool tier0 = false,
  bool streaming = true,
  Map<int, int> repeats = const {},
  Map<String, int>? counts,
}) sync* {
  // Only ui: fences or tier-zero callouts, tasks, disclosures and tables can yield.
  if (tier0 ? !_blockMarker.hasMatch(text) : !text.contains('ui:')) return;
  final seen = counts ?? <String, int>{};
  for (final block in _parse(text, preceding, tier0, streaming)) {
    final n = repeats[block.start] ?? seen[block._digest] ?? 0;
    block._occurrence = n;
    seen[block._digest] = n + 1;
    yield block;
  }
}

/// Index duplicated source by occurrence, independently of lazy build order.
/// Unique blocks retain the original hash and survive edits above them.
class FabricIndex {
  final _counts = <String, int>{};
  int preceding = 0;
  Map<int, int> add(String text) {
    final repeats = <int, int>{};
    for (final b in fabricBlocks(
      text,
      tier0: true,
      counts: _counts,
      preceding: preceding,
    )) {
      if (!b.tier0) preceding++;
      if (b._occurrence > 0) repeats[b.start] = b._occurrence;
    }
    return repeats;
  }
}

Iterable<FabricBlock> _parse(
  String text,
  int preceding,
  bool tier0,
  bool streaming,
) sync* {
  final lines = text.split('\n');
  final details = tier0 ? markdownDisclosures(text) : const <int, Disclosure>{};
  var offset = 0;
  for (var i = 0; i < lines.length;) {
    final start = offset;
    String take() {
      final value = lines[i++];
      offset += value.length + (i < lines.length ? 1 : 0);
      return value.endsWith('\r')
          ? value.substring(0, value.length - 1)
          : value;
    }

    String source() =>
        text.substring(start, offset).replaceFirst(RegExp(r'\r?\n$'), '');
    final line = take();
    final fence = markdownFence(line);
    if (fence != null) {
      final marker = fence[1]!;
      final header = fence[2]!.trim();
      final language = _language.firstMatch(header);
      final from = offset;
      var to = text.length;
      var closed = false;
      while (i < lines.length) {
        final at = offset;
        if (closesFabricFence(take(), marker)) {
          closed = true;
          to = at;
          break;
        }
      }
      if (language == null) continue;
      final kind = language[1]!;
      var body = text.substring(from, to);
      if (closed) body = body.replaceFirst(RegExp(r'\r?\n$'), '');
      final index = preceding++;
      final invalid =
          index >= maxFabricBlocks ||
          !fabricKinds.contains(kind) ||
          header.length > _maxBytes ||
          utf8.encode(header).length > _maxBytes ||
          body.length > _maxBytes ||
          utf8.encode(body).length > _maxBytes ||
          '\n'.allMatches(body).length +
                  (closed || !body.endsWith('\n') ? 1 : 0) >
              _maxLines;
      yield FabricBlock(
        kind,
        closed ? source() : text.substring(start),
        body,
        invalid
            ? []
            : parseFabricLines(
                body,
                header: header,
                kind: kind,
                closed: closed || !streaming,
              ),
        start: start,
        index: index,
        closed: closed,
        fallback: invalid,
      );
      continue;
    }
    if (!tier0) continue;
    FabricBlock upgrade(String kind, List<FabricField> fields) => FabricBlock(
      kind,
      source(),
      source(),
      fields,
      start: start,
      index: preceding,
      tier0: true,
    );
    final call = _callout.firstMatch(line);
    final task = _task.firstMatch(line);
    if (call != null) {
      final content = <String>[];
      while (i < lines.length &&
          lines[i].trimLeft().startsWith('>') &&
          !_callout.hasMatch(lines[i])) {
        content.add(take().replaceFirst(RegExp(r'^ *> ?'), ''));
      }
      yield upgrade(call[1]!.toLowerCase(), [
        ('title', call[3]!),
        ('collapsed', call[2]!),
        ('', content.join('\n')),
      ]);
    } else if (task != null) {
      yield upgrade('task', [('checked', task[1]!.trim()), ('', task[2]!)]);
    } else if (details[start] case final disclosure?) {
      while (offset < disclosure.end) {
        take();
      }
      final raw = text.substring(start, disclosure.end);
      yield FabricBlock(
        'details',
        raw,
        raw,
        [
          ('title', disclosure.title),
          ('collapsed', '-'),
          ('', disclosure.body),
        ],
        start: start,
        index: preceding,
        tier0: true,
      );
    } else if (line.contains('|') &&
        i + 1 < lines.length &&
        _separator.hasMatch(lines[i]) &&
        lines[i + 1].contains('|')) {
      take();
      final rows = <FabricField>[('cols', line)];
      while (i < lines.length &&
          lines[i].contains('|') &&
          markdownFence(lines[i]) == null) {
        rows.add(('', take()));
      }
      // The GFM separator is markup, not a row. Keep a single record in
      // the reader's wrapping table so small examples fit without scrolling.
      if (rows.length >= 3) yield upgrade('table', rows);
    }
  }
}

String replaceFabricBlocks(String text, String Function(FabricBlock) convert) {
  final out = StringBuffer();
  var at = 0;
  for (final b in fabricBlocks(text, streaming: false)) {
    out
      ..write(text.substring(at, b.start))
      ..write(convert(b));
    at = b.end;
  }
  return (out..write(text.substring(at))).toString();
}

// A vertical bar inside $...$ or escaped as \| belongs to the answer.
Iterable<String> _options(String line) sync* {
  var escaped = false, math = false;
  var start = 0;
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (!escaped && c == r'$') math = !math;
    if (!math && !escaped && c == '|') {
      yield line.substring(start, i).trim();
      start = i + 1;
    }
    escaped = c == '\\' && !escaped;
  }
  yield line.substring(start).trim();
}

class FabricQuestion {
  FabricQuestion(this.prompt);
  final String prompt;
  final choices = <String>[];
  String answer = '', why = '';
  int? correct;
}

List<FabricQuestion> fabricQuestions(FabricBlock block) {
  final questions = <FabricQuestion>[];
  for (final (key, text) in block.fields) {
    if (key == 'q') {
      questions.add(FabricQuestion(text));
      continue;
    }
    final q = questions.lastOrNull;
    if (q == null) continue;
    switch (key) {
      case 'a':
        for (final option in _options(text)) {
          if (option.startsWith('*')) {
            q.correct = q.choices.length;
            q.answer = option.substring(1).trim();
          }
          q.choices.add(option.replaceFirst(RegExp(r'^\*\s*'), ''));
        }
      case 'answer':
        q.answer = text;
      case 'why':
        q.why = text;
    }
  }
  return questions;
}
