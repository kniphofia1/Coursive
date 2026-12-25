import 'dart:convert';

import 'package:flutter/material.dart';

import '../../widgets/ui_fabric/fabric_context.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import '../../widgets/ui_fabric/fabric_state.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import '../practice/quiz.dart';
import '../practice/quiz_models.dart';
import '../chat/chat_cards.dart';
import 'study_document.dart';

class CanvasCardFabricStateStore extends UiFabricStateStore {
  CanvasCardFabricStateStore(this.card, this.changed, {this.editable});
  final StudyCard card;
  final VoidCallback changed;
  final bool Function()? editable;

  @override
  Map<String, String> snapshot(String scope, String hash) {
    final prefix = '_ui.$hash.';
    return {
      for (final e in card.responses.entries)
        if (e.key.startsWith(prefix)) e.key.substring(prefix.length): e.value,
    };
  }

  @override
  void write(String scope, String hash, String key, String value) {
    final id = '_ui.$hash.$key';
    var responses = card.responses;
    if (editable?.call() == false ||
        responses[id] == value ||
        !fabricStateKey.hasMatch(id) ||
        utf8.encode(value).length > 512) {
      return;
    }
    if (!responses.containsKey(id) &&
        responses.keys.where((k) => k.startsWith('_ui.')).length >= 64) {
      card.pruneFabricState();
      responses = card.responses;
      if (responses.keys.where((k) => k.startsWith('_ui.')).length >= 64) return;
    }
    responses[id] = value;
    changed();
  }
}

void migrateFabricState(
  StudyCard card,
  UiFabricStateStore? source,
  String scope, {
  Map<String, String>? local,
}) {
  final target = CanvasCardFabricStateStore(card, () {});
  for (final b in fabricBlocks(card.text, tier0: true)) {
    final state = local ?? source?.snapshot(scope, b.hash);
    if (state == null) continue;
    for (final e in state.entries) {
      target.write(card.id, b.hash, e.key, e.value);
    }
  }
}

bool canvasFabricInteractive(
  StudyTool tool, {
  required bool pinching,
  required bool snapshotting,
}) => tool == StudyTool.select && !pinching && !snapshotting;

double canvasFabricScale(CanvasScope owner, StudyCard card) =>
    (owner.document?.zoom ?? 1) * card.contentScale;

bool canvasFabricEnabled(CanvasScope owner) => canvasFabricInteractive(
  owner.tools.activeTool,
  pinching: owner.input.pinching.value,
  snapshotting: owner.transfer.snapshotting,
);

final _keys = Expando<Map<int, GlobalKey>>();

/// A one-block pin keeps its portable heading in storage. On the canvas
/// the card chrome already shows it. Return the exact UTF-16 prefix so a
/// selection or a timestamp still addresses the original Markdown.
int pinnedFabricPrefix(StudyCard card) {
  if (!card.pinnedAnswer ||
      card.title.isEmpty ||
      card.headerTitle.isNotEmpty && card.headerTitle != card.title) {
    return 0;
  }
  final heading = '# ${card.title}\n\n';
  if (!card.text.startsWith(heading)) return 0;
  final b = fabricBlocks(card.text).firstOrNull;
  if (b == null ||
      b.fallback ||
      !b.closed ||
      b.start != heading.length ||
      b.end != card.text.length) {
    return 0;
  }
  return heading.length;
}

UiFabricContext cardFabric(
  CanvasScope owner,
  StudyCard card, {
  bool reader = false,
  int blockIndex = -1,
  int offset = 0,
}) {
  return UiFabricContext(
    reader ? UiFabricSurface.reader : UiFabricSurface.canvas,
    scopeId: card.id,
    displayedTitle: reader || !card.pinnedAnswer
        ? null
        : owner.scene.cardHeader(card),
    resolveRef: (kind, id) => canvasFabricRef(owner, kind, id),
    store: CanvasCardFabricStateStore(
      card,
      () => owner.document?.changed(),
      editable: () => owner.document?.editable(card.layer) == true,
    ),
    canInteract: reader ? null : () => canvasFabricEnabled(owner),
    viewport: reader
        ? null
        : Listenable.merge([
            owner.viewport.cameraRevision,
            owner.input.pinching,
          ]),
    scale: reader ? null : () => canvasFabricScale(owner, card),
    blockKey: reader || blockIndex >= 0
        ? null
        : (b) => b.tier0
              ? null
              : (_keys[card] ??= {}).putIfAbsent(b.index, GlobalKey.new),
    onAskStep: (b, index) {
      final text = card.contentText;
      // A lazy reader section has its own start, but keeps the global index.
      final start = reader
          ? fabricBlocks(text).elementAtOrNull(b.index)?.start ?? -1
          : blockIndex >= 0
          ? text.indexOf(b.source)
          : offset + b.start;
      if (start < 0 || !text.startsWith(b.source, start)) return;
      final steps = b.items;
      final step = steps[index];
      var relative = b.source.indexOf('\n');
      for (var i = 0; i <= index; i++) {
        relative = b.source.indexOf(steps[i], relative + 1);
        if (relative < 0) return;
        if (i < index) relative += steps[i].length - 1;
      }
      final from = start + relative;
      owner.drawer.startConversation(
        beside: card,
        sourceQuery: {
          'objects': [card.id],
          'selection': {
            'object_id': card.id,
            'start': from,
            'end': from + step.length,
          },
        },
      );
    },
  );
}

Widget? canvasFabricRef(CanvasScope owner, String kind, String id) {
  final doc = owner.document;
  if (doc == null) return null;
  if (kind == 'quiz') {
    final practice = doc.cards
        .where(
          (c) =>
              c.type == 'practice' &&
              c.generation == 'desk-quiz' &&
              c.documentId == id &&
              doc.visible(c.layer),
        )
        .firstOrNull;
    if (practice != null) {
      return QuizCard(
        quiz: Quiz({
          'id': id,
          'title': practice.title,
          'count': practice.blocks.length,
        }),
        dense: true,
      );
    }
  }
  final player = owner.widget.player;
  if (kind == 'timeline' &&
      player != null &&
      player.lectureId == id &&
      player.chapters.isNotEmpty) {
    return AssistantOutlineCard(
      lectureId: id,
      chapters: [for (final chapter in player.chapters) chapter.j],
      onAction: (a) => owner.chatActions.seekRecording(a['seconds'] as int),
    );
  }
  return null;
}

/// Convert mounted block bounds back through the actual (possibly rotated)
/// card and scroll transforms. Never guess a range in a stale document.
StudyAnchor? selectedFabricAnchor(CanvasScope owner, StudyCard card) {
  final selection = owner.edits.regionSelection;
  final keys = _keys[card];
  final surface = owner.input.inputSurface.currentContext?.findRenderObject();
  if (selection == null || keys == null || surface is! RenderBox) return null;
  final rect = Rect.fromPoints(
    owner.viewport.toScreen(selection.topLeft),
    owner.viewport.toScreen(selection.bottomRight),
  );
  FabricBlock? selected;
  for (final block in fabricBlocks(card.text)) {
    final box = keys[block.index]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) continue;
    final bounds = MatrixUtils.transformRect(
      box.getTransformTo(surface),
      Offset.zero & box.size,
    );
    if (!bounds.overlaps(rect)) continue;
    if (selected != null) return null;
    selected = block;
  }
  if (selected == null) return null;
  final quote = selected.source.characters.take(1800).toString();
  return StudyAnchor(
    id: 'object-${card.id}',
    objectId: card.id,
    kind: 'text',
    start: selected.start,
    end: selected.start + quote.length,
    quote: quote,
  );
}
