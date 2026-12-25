import 'fabric_parser.dart';

// Same wire projection as daemon/internal/portable/ui_fallback.go. No
// widget state, locale or model is consulted while exporting.
final _unsafe = RegExp(
  r'!?\[([^\]\n]*)\]\(\s*(?:javascript|data|vbscript):[^)\n]*\)',
  caseSensitive: false,
);
String _clean(String value) => value
    .replaceAll(fabricMarkers, '')
    .replaceAllMapped(_unsafe, (m) => m[1]!)
    .trim();

String portableFabricMarkdown(String text) => replaceFabricBlocks(text, _lower);

/// Remove host metadata only from answer prose. A literal marker in a
/// regular code example is part of the example and survives copying.
String portableAnswerMarkdown(String text) {
  final lowered = portableFabricMarkdown(text);
  if (!lowered.contains('[[')) return lowered;
  String? marker;
  final lines = lowered.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (marker != null) {
      if (closesFabricFence(lines[i], marker)) marker = null;
    } else {
      marker = fabricFenceMarker(lines[i]);
      if (marker == null) lines[i] = lines[i].replaceAll(fabricMarkers, '');
    }
  }
  return lines.join('\n');
}

String _lower(FabricBlock b) {
  if (b.kind == 'actions') return '';
  if (b.fallback) return '> ${_clean(b.body).replaceAll('\n', '\n> ')}';
  final title = _clean(b.title);
  if (b.kind == 'ref') {
    final name = title.isEmpty
        ? _clean('${b.value("kind")} ${b.value("id")}')
        : title;
    return name.isEmpty ? '' : '**$name**';
  }
  final parts = <String>[if (title.isNotEmpty) '### $title'];
  final items = b.items.map(_clean).toList();
  switch (b.kind) {
    case 'steps':
      final lines = <String>[];
      for (final (i, item) in items.indexed) {
        final pipe = fabricPipe(item);
        final line = pipe < 0
            ? item
            : '**${item.substring(0, pipe).trim()}**: ${item.substring(pipe + 1).trim()}';
        lines.add('${i + 1}. $line');
      }
      if (lines.isNotEmpty) parts.add(lines.join('\n'));
    case 'formula':
    case 'plot':
      for (final expr in b.values(b.values('tex').isEmpty ? 'expr' : 'tex')) {
        parts.add('\$\$\n${_clean(expr)}\n\$\$');
      }
      final params = [
        for (final (k, v) in b.fields)
          if (k.startsWith('param ') || k == 'x' || k == 'mark')
            '- ${k.replaceFirst("param ", "")}: ${_clean(v)}',
      ];
      if (params.isNotEmpty) parts.add(params.join('\n'));
      parts.addAll(b.values('note').map(_clean));
      parts.addAll(items);
    case 'check':
      for (final (i, q) in fabricQuestions(b).indexed) {
        final answer = [
          _clean(q.answer),
          _clean(q.why),
        ].where((s) => s.isNotEmpty).join(' — ');
        parts.add(
          [
            '${i + 1}. ${_clean(q.prompt)}',
            for (final v in q.choices) '   - ${_clean(v)}',
            if (answer.isNotEmpty) '\n> $answer',
          ].join('\n'),
        );
      }
    case 'cards':
    case 'compare':
      final header = b.kind == 'cards' ? '概念 | 说明' : _clean(b.value('cols'));
      if (header.isEmpty) {
        parts.addAll(items);
        break;
      }
      final cols = fabricCells(header);
      String row(List<String> cells) {
        while (cells.length < cols.length) {
          cells.add('');
        }
        if (cells.length > cols.length) {
          final tail = cells.skip(cols.length - 1).join(r' \| ');
          cells.replaceRange(cols.length - 1, cells.length, [tail]);
        }
        return '| ${cells.join(" | ")} |';
      }
      parts.add(
        [
          row(cols),
          '|${" --- |" * cols.length}',
          for (final item in items) row(fabricCells(item)),
        ].join('\n'),
      );
      final verdict = _clean(b.value('verdict'));
      if (verdict.isNotEmpty) parts.add('> $verdict');
    case 'flow':
      final labels = <String, String>{};
      final matches = items.map(fabricEdge.firstMatch).toList();
      for (final m in matches.whereType<RegExpMatch>()) {
        for (final i in [1, 3]) {
          final key = m[i]!;
          labels.putIfAbsent(key, () => key);
          if ((m[i + 1] ?? '').isNotEmpty) labels[key] = m[i + 1]!;
        }
      }
      final lines = <String>[];
      for (final (i, m) in matches.indexed) {
        var line = items[i];
        if (m != null) {
          line = '${labels[m[1]]} → ${labels[m[3]]}';
          if ((m[5] ?? '').isNotEmpty) line += ': ${m[5]}';
        }
        lines.add('${i + 1}. $line');
      }
      parts.add(lines.join('\n'));
  }
  return parts.isEmpty ? _clean(b.body) : parts.join('\n\n');
}
