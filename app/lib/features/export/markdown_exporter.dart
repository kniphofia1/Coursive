import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../widgets/ui_fabric/fabric_fallback.dart';
import '../../core/study_reference.dart';
import '../study_canvas/study_document.dart';
import 'export_snapshot.dart';
import 'ink_geometry.dart';

class MarkdownExporter {
  const MarkdownExporter();
  Future<void> write(ExportSnapshot snapshot, Directory folder, String stem) async {
    final assets = await Directory(p.join(folder.path, 'assets')).create(recursive: true);
    final paths = <String>{};
    Future<String> add(List<int> bytes, String ext) async {
      final name = '${sha256.convert(bytes)}.$ext';
      if (paths.add(name)) {
        await File(p.join(assets.path, name)).writeAsBytes(bytes, flush: true);
      }
      return 'assets/$name';
    }

    Future<String> clean(String raw) async {
      final out = StringBuffer();
      var cursor = 0;
      for (final match in _inline.allMatches(raw)) {
        out.write(raw.substring(cursor, match.start));
        final bytes = base64Decode(match[1]!);
        out.write(await add(bytes, imageType(bytes)));
        cursor = match.end;
      }
      out.write(raw.substring(cursor));
      return portableText(out.toString());
    }

    final documents = snapshot.cards.where((c) => c.sourceMarkdown != null);
    final single =
        documents.length == 1 &&
        snapshot.cards.length == 1 &&
        snapshot.strokes.every((s) => s.anchor == documents.first.id);
    for (final (i, c) in documents.indexed) {
      final name = single ? stem : 'document-${i + 1}';
      final base = p.join(folder.path, name);
      await File('$base.md').writeAsString(c.sourceMarkdown!, flush: true);
      final marks = snapshot.originalInk.where((s) => s.anchor == c.id && s.space == InkSpace.markdown);
      if (marks.isEmpty) continue;
      final height = marks.fold<double>(0, (y, s) => y < s.bounds.bottom + 18 ? s.bounds.bottom + 18 : y);
      final svg = StringBuffer('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${c.paperWidth} $height">');
      for (final s in marks) {
        for (final line in inkPaths(s)) {
          svg.write(line.svg);
        }
      }
      svg.write('</svg>');
      await File('$base.ink.svg').writeAsString(svg.toString(), flush: true);
      await File('$base.ink.json').writeAsString(
        jsonEncode({
          'version': 10,
          'document_id': c.id,
          'source': '$name.md',
          'paper_width': c.paperWidth,
          'strokes': marks.map((s) => s.json()).toList(),
        }),
        flush: true,
      );
    }
    if (single) return;
    final body = StringBuffer('# ${await clean(snapshot.title)}\n');
    final refs = <String>[];
    for (final c in snapshot.cards) {
      body.writeln('\n## ${await clean(c.title.replaceAll(RegExp(r"[\r\n]+"), " "))}\n');
      if (c.image case final data?) {
        body.writeln('![](${await add(data, imageType(data))})\n');
      }
      if (c.markdown.isNotEmpty) body.writeln(await clean(c.markdown));
      body.write('\n[↗](${CanvasRef(snapshot.canvasId, c.id).external})');
      for (final anchor in c.sources) {
        final label = [
          if (anchor.page > 0) 'p. ${anchor.page}',
          if (anchor.timeEndMs > anchor.timeStartMs) '${anchor.timeStartMs}–${anchor.timeEndMs} ms',
          if (anchor.end > anchor.start) '[${anchor.start}, ${anchor.end})',
          if (anchor.quote.isNotEmpty) await clean(portableFabricMarkdown(anchor.quote).replaceAll('\n', ' ')),
        ].join(' · ');
        final url = _reference(snapshot.canvasId, c.id, anchor);
        refs.add('[^${refs.length + 1}]: $label [↗]($url)');
        body.write('[^${refs.length}]');
      }
      body.writeln();
    }
    for (final group in regions(snapshot.strokes)) {
      final bounds = group.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)).inflate(4);
      final svg = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="${bounds.left} ${bounds.top} ${bounds.width} ${bounds.height}">',
      );
      for (final s in group) {
        for (final line in inkPaths(s)) {
          svg.write(line.svg);
        }
      }
      svg.write('</svg>');
      final path = await add(utf8.encode(svg.toString()), 'svg');
      body.writeln('\n[![Ink]($path)](${CanvasRef(snapshot.canvasId, group.first.id, ink: true).external})');
    }
    if (refs.isNotEmpty) body.writeln('\n${refs.join("\n")}');
    await File(p.join(folder.path, '$stem.md')).writeAsString(body.toString(), flush: true);
  }

  Iterable<List<StudyStroke>> regions(List<StudyStroke> strokes) {
    final groups = <String, List<StudyStroke>>{};
    for (final s in strokes) {
      final tile = s.anchor.isEmpty
          ? '${(s.bounds.center.dx / 1024).floor()},${(s.bounds.center.dy / 1024).floor()}'
          : 'card/${s.anchor}/${s.page}';
      (groups[tile] ??= []).add(s);
    }
    return groups.values;
  }

  Uri _reference(String canvas, String card, StudyAnchor a) {
    if (a.materialId.isNotEmpty) {
      return Uri(
        scheme: 'coursive',
        host: 'material',
        pathSegments: [a.materialId],
        queryParameters: {
          if (a.page > 0) 'page': '${a.page}',
          if (a.timeEndMs > 0) ...{'start_ms': '${a.timeStartMs}', 'end_ms': '${a.timeEndMs}'},
        },
      );
    }
    return CanvasRef(a.workspaceId.isEmpty ? canvas : a.workspaceId, a.objectId.isEmpty ? card : a.objectId).external;
  }

  static final _inline = RegExp(r'data:image/[a-z0-9.+-]+;base64,([a-z0-9+/]+={0,2})', caseSensitive: false);
  static String portableText(String text) => portableFabricMarkdown(text)
      .replaceAll(RegExp(r'data:image/[^)\s>]+', caseSensitive: false), '[image]')
      .replaceAll(
        RegExp(
          r'''(?:file:/+|(?<![a-z0-9])[a-z]:[\\/]|(?<![a-z0-9.:/])/(?!/)[^\s/]+/|\\\\[^\\]+\\)[^\s)"'<>]*''',
          caseSensitive: false,
        ),
        '[local]',
      )
      .replaceAll(
        RegExp(r'''https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?/[^\s)"'<>]*''', caseSensitive: false),
        '[local]',
      );
  static String imageType(Uint8List b) {
    if (b.length >= 8 && b[0] == 137 && b[1] == 80) return 'png';
    if (b.length >= 3 && b[0] == 255 && b[1] == 216) return 'jpg';
    if (b.length >= 6 && b[0] == 71 && b[1] == 73) return 'gif';
    if (b.length >= 12 && ascii.decode(b.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      return 'webp';
    }
    return 'bin';
  }
}
