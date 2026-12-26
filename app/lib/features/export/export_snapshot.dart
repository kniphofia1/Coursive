import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart';

import 'markdown_paper.dart';
import '../study_canvas/rendered_ink.dart';
import '../../widgets/ui_fabric/fabric_fallback.dart';
import '../study_canvas/study_document.dart';

typedef ConversationReader = Future<Map> Function(String id);
typedef AssetReader = Future<Uint8List> Function(String path);

class ExportCard {
  const ExportCard(
    this.id,
    this.bounds,
    this.title,
    this.markdown,
    this.sources, {
    this.image,
    this.pageText = '',
    this.boxes = const [],
    this.rotation = 0,
    this.contentBounds,
    this.sourceMarkdown,
    this.paperWidth = 0,
    this.tiles = const [],
    this.page = 0,
    this.imageBounds,
  });
  final String id, title, markdown, pageText;
  final List<Map> boxes;
  final Rect bounds;
  final Rect? imageBounds;
  final String? sourceMarkdown;
  final double paperWidth;
  final int page;
  final List<PaperTile> tiles;
  final Rect? contentBounds;
  final double rotation;
  final List<StudyAnchor> sources;
  final Uint8List? image;
}

/// Capture the document before the first asynchronous read. Selection includes
/// attached ink. A full canvas includes collapsed cards and conversation threads.
class ExportSnapshot {
  ExportSnapshot(
    this.canvasId,
    this.title,
    this.revision,
    this.cards,
    this.strokes,
    this.connections, [
    this.originalInk = const [],
    this.labels=const [],
  ]);
  final String canvasId, title;
  final int revision;
  final List<ExportCard> cards;
  final List<StudyStroke> strokes, originalInk;
  final List<StudyConnection> connections;
  final List<PaperTile> labels;

  static Future<ExportSnapshot> capture(
    StudyDocument doc, {
    required String canvasId,
    required String title,
    required AssetReader asset,
    required ConversationReader conversation,
    Set<String>? selection,
    Future<PaperLayout> Function(StudyCard)? paper,
    Set<String> ink = const {},
    Future<PaperTile> Function(InkLabel)? renderLabel,
  }) async {
    final revision = doc.revision;
    final groups=renderLabel==null?const <InkBeautifyGroup>[]:doc.review.visible.toList();
    bool include(String id) => selection == null || selection.contains(id);
    final cards = [
      for (final c in doc.cards)
        if (include(c.id) && doc.visible(c.layer)) c.copy(),
    ];
    final pluginObjects = doc.pluginObjects.where((o) => include(o.id)).toList();
    final owners = {
      for (final c in cards)
        if (c.pdfColumn.isNotEmpty) c.pdfColumn,
    };
    final original = [
      for (final stroke in doc.strokes)
        if (stroke.points.isNotEmpty &&
            doc.visible(stroke.layer) &&
            (selection == null ||
                ink.contains(stroke.id) ||
                selection.contains(stroke.anchor) ||
                owners.contains(stroke.anchor)))
          stroke.withPoints(List.unmodifiable(stroke.points)),
    ];
    final edges = [
      for (final e in doc.connections)
        if (include(e.from) && include(e.to)) e.copy(),
    ];
    final strokes = <StudyStroke>[
      for (final s in original)
        if (s.space == InkSpace.world) s,
    ];
    for (final s in original) {
      if (s.space != InkSpace.world &&
          ink.contains(s.id) &&
          !cards.any((c) => c.id == s.anchor || c.pdfColumn == s.anchor) &&
          doc.strokeVisible(s)) {
        strokes.add(doc.worldStroke(s));
      }
    }
    final resources = <String, Future<Uint8List>>{};
    final result = <ExportCard>[];
    for (final c in cards) {
      final sources = List.of(c.sources);
      final attached = original.where((s) => s.anchor == (c.pdfColumn.isNotEmpty ? c.pdfColumn : c.id));
      PaperLayout? layout;
      Rect? imageBounds;
      if (c.markdownReader) {
        if (paper != null) layout = await paper(c);
        double height = layout?.height ?? 0;
        if (layout == null) {
          final painter = TextPainter(
            text: TextSpan(text: c.text, style: const TextStyle(fontSize: 16, height: 1.55)),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: c.paperWidth - 36);
          height = painter.height + 36;
          painter.dispose();
        }
        final marks = attached.where((s) => s.space == InkSpace.markdown);
        for (final s in marks) {
          height = math.max(height, s.bounds.bottom + 18);
        }
        final w = c.contentRect.width;
        final h = 36 * c.contentScale + height * w / c.paperWidth;
        c.rect = c.rect.topLeft & (c.quarterTurns.isEven ? Size(w, h) : Size(h, w));
        final surface = InkSurface.markdown(c, 0);
        strokes.addAll(marks.map(surface.project));
      } else if ((c.type == 'pdf' || c.type == 'pdfdoc') && c.pageAspect > 0) {
        final surface = InkSurface.pdf(c, c.pageAspect);
        final f = surface.frame;
        imageBounds = (c.contentRect.topLeft + f.topLeft * c.contentScale) & (f.size * c.contentScale);
        strokes.addAll(attached.where((s) => s.space == InkSpace.pdf && s.page == c.page).map(surface.project));
      }
      final lines = [
        if (c.type == 'widget') c.contentText else if (c.text.isNotEmpty) portableFabricMarkdown(c.text),
        for (final b in c.blocks) portableFabricMarkdown(blockMarkdown(b)),
        for (final entry in c.responses.entries)
          if (c.type != 'widget' && !entry.key.startsWith('_ui.') && entry.value.isNotEmpty) '> ${entry.value}',
      ];
      if (c.conversationId.isNotEmpty) {
        final tree = await conversation(c.conversationId);
        for (final turn in (tree['turns'] as List? ?? const []).whereType<Map>()) {
          final question = portableFabricMarkdown('${turn["question"] ?? ""}');
          if (question.isNotEmpty) {
            lines.add('> ${question.replaceAll("\n", "\n> ")}');
          }
          final answer = portableAnswerMarkdown('${turn["answer"] ?? ""}');
          if (answer.isNotEmpty) lines.add(answer);
          for (final row in ((turn['result'] as Map?)?['evidence'] as List? ?? const []).whereType<Map>()) {
            if (row['anchor'] is Map) {
              sources.add(StudyAnchor.fromJson(row['anchor'] as Map));
            }
          }
        }
      }
      final heading = [c.headerTitle, c.title, c.type].firstWhere((v) => v.trim().isNotEmpty, orElse: () => 'Card');
      final path = c.path;
      final image =
          path.isNotEmpty &&
              (c.type == 'image' ||
                  ((c.type == 'pdf' || c.type == 'pdfdoc') &&
                      RegExp(r'\.(png|webp|jpe?g)$', caseSensitive: false).hasMatch(path)))
          ? await resources.putIfAbsent(path, () => asset(path))
          : null;
      result.add(
        ExportCard(
          c.id,
          c.visualBounds,
          heading,
          lines.where((s) => s.trim().isNotEmpty).join('\n\n'),
          List.unmodifiable(sources),
          image: image,
          imageBounds: imageBounds,
          page: c.page,
          sourceMarkdown: c.markdownReader ? c.text : null,
          paperWidth: c.markdownReader ? c.paperWidth : 0,
          tiles: layout?.tiles ?? const [],
          pageText: c.type == 'pdf' ? c.text : '',
          boxes: List.unmodifiable(c.textBoxes),
          rotation: c.rotation + c.quarterTurns * math.pi / 2,
          contentBounds: c.contentRect,
        ),
      );
    }
    for (final o in pluginObjects) {
      result.add(ExportCard(o.id, o.rect, o.title, o.text, const []));
    }
    final index={for(final s in strokes)s.id:s};
    final layer=RenderedInkLayer(groups,(id)=>index[id]);
    final labels=<PaperTile>[];
    for(final label in layer.labels){labels.add(await renderLabel!(label));}
    return ExportSnapshot(
      canvasId,
      title,
      revision,
      List.unmodifiable(readingOrder(result, edges)),
      List.unmodifiable(layer.strokes(strokes)),
      List.unmodifiable(edges),
      List.unmodifiable(original),
      labels,
    );
  }
}

String blockMarkdown(StudyBlock b) {
  String cell(String text) => text.replaceAll('|', r'\|').replaceAll('\n', '<br>');
  String row(List<String> items) => '| ${items.map(cell).join(" | ")} |';
  return [
    if (b.type == 'code')
      '```${b.language}\n${b.text}\n```'
    else if (b.text.isNotEmpty)
      '${b.type == "heading" ? "### " : ""}${b.text}',
    for (final (i, value) in b.items.indexed) '${b.type == "steps" ? "${i + 1}." : "-"} $value',
    if (b.columns.isNotEmpty) ...[row(b.columns), row(List.filled(b.columns.length, '---'))],
    for (final r in b.rows) row(r),
    if (b.hint.isNotEmpty) '> ${b.hint}',
    if (b.answer.isNotEmpty) b.answer,
  ].join('\n');
}

/// Kahn order, breaking cycles deterministically by page position then ID.
Iterable<ExportCard> readingOrder(List<ExportCard> cards, List<StudyConnection> edges) sync* {
  int compare(ExportCard a, ExportCard b) {
    final y = a.bounds.top.compareTo(b.bounds.top);
    if (y != 0) return y;
    final x = a.bounds.left.compareTo(b.bounds.left);
    return x == 0 ? a.id.compareTo(b.id) : x;
  }

  final remaining = SplayTreeSet<ExportCard>(compare)..addAll(cards);
  final ready = SplayTreeSet<ExportCard>(compare);
  final byId = {for (final c in cards) c.id: c};
  final incoming = {for (final c in cards) c.id: 0};
  final children = <String, List<String>>{};
  for (final e in edges) {
    if (!byId.containsKey(e.from) || !byId.containsKey(e.to) || e.direction == 'none' || e.direction == 'both') {
      continue;
    }
    final (from, to) = e.direction == 'reverse' ? (e.to, e.from) : (e.from, e.to);
    incoming[to] = incoming[to]! + 1;
    (children[from] ??= []).add(to);
  }
  ready.addAll(cards.where((c) => incoming[c.id] == 0));
  while (remaining.isNotEmpty) {
    final node = ready.isNotEmpty ? ready.first : remaining.first;
    remaining.remove(node);
    ready.remove(node);
    yield node;
    for (final id in children[node.id] ?? const <String>[]) {
      incoming[id] = incoming[id]! - 1;
      if (incoming[id] == 0 && remaining.contains(byId[id])) {
        ready.add(byId[id]!);
      }
    }
  }
}
