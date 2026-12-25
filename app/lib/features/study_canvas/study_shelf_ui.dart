import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart' hide Source;
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../library/canvas_folder_browser.dart';
import '../practice/quiz_models.dart';

import 'dart:async';
import 'dart:math' as math;

import 'material_shelf.dart';

import 'package:flutter/material.dart';

import 'study_document.dart';
import 'study_edge_dock.dart';

mixin StudyShelf on CanvasChromeBase {
  /// The shelf sits beside the canvas on wide windows and above the bottom
  /// edge on phones, where dragging needs a long press.
  bool get _shelfSide => canvasScope.viewport.size.width >= 720;

  @override
  Future<void> openMaterialFolder() async {
    final d = document;
    if (d == null) return;
    final canvas = widget.canvasId;
    final relative = await showGeneralDialog<String>(
      context: context,
      barrierLabel: l10n.commonClose,
      barrierColor: Colors.black.withValues(alpha: .16),
      transitionDuration: Motion.durationOf(context, Motion.medium4),
      // A tap beside the panel closes it; back inside it climbs folders first.
      pageBuilder: (route, _, _) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => Navigator.pop(route),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: MaterialFolderPanel(
                    child: CanvasFolderBrowser(
                      api: widget.api,
                      canvas: canvas,
                      libraryRoot: widget.pdfLibraryRoot,
                      onPlace: (path) => Navigator.pop(route, path),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      transitionBuilder: (_, animation, _, child) {
        final curve = CurvedAnimation(parent: animation, curve: Motion.emphasizedDecelerate, reverseCurve: Motion.emphasizedAccelerate);
        return FadeTransition(
          opacity: curve,
          child: SlideTransition(
            position: Tween(begin: const Offset(-.08, 0), end: Offset.zero).animate(curve),
            child: child,
          ),
        );
      },
    );
    if (relative == null || !mounted || document != d || !d.editable(d.activeLayer)) {
      return;
    }
    try {
      final result = await widget.api.placeCanvasFile(canvas, relative);
      if (!mounted || document != d || !d.editable(d.activeLayer)) return;
      final cards = [for (final row in result['objects'] as List) StudyCard.fromJson(row as Map)];
      if (cards.isEmpty || !d.canAddObjects(cards.length)) {
        throw FormatException(l10n.studyCardLimit);
      }
      d.checkpoint();
      var at = canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero));
      for (final card in cards) {
        card.layer = d.activeLayer;
        card.rect = Rect.fromCenter(center: at, width: card.rect.width, height: card.rect.height);
        d.cards.add(card);
        at += Offset(0, card.rect.height + 32);
      }
      d.changed();
      canvasScope.drawer.revealCard(cards.first);
    } catch (e) {
      if (mounted) {
        toast(l10n.studyImportError(errorText(e, fallback: l10n.studyCheckFile)), kind: ToastKind.error);
      }
    }
  }

  @override
  void toggleShelf() => update(() {
    shelfTab = shelfTab == null ? shelfShown ?? ShelfTab.transcript : null;
    shelfShown = shelfTab ?? shelfShown;
  });

  @override
  Widget shelf() {
    final tab = shelfTab;
    // Built once first opened, so it can slide away with its content.
    final shown = tab ?? shelfShown;
    if (shown == null) return const SizedBox.shrink();
    final side = _shelfSide;
    final top = math.max(Space.xxxl + Space.xl + studyDockMargin, topBarsBottom + 8);
    return AnimatedPositioned(
      duration: Motion.durationOf(context, Motion.medium2),
      curve: Motion.emphasized,
      left: side ? (tab == null ? -360 : Space.md) : Space.sm,
      right: side ? null : Space.sm,
      top: side ? top : null,
      bottom: side ? Space.xxxl + Space.lg : (tab == null ? -canvasScope.viewport.size.height : Space.sm),
      height: side ? null : math.min(480, canvasScope.viewport.size.height * .62),
      width: side ? 340 : null,
      child: IgnorePointer(
        ignoring: tab == null,
        child: MaterialShelf(
          key: shelfKey,
          api: widget.api,
          ctl: widget.ctl,
          side: side,
          tab: shown,
          select: (value) => update(() {
            shelfTab = value;
            if (value != null) shelfShown = value;
          }),
          place: _placeAsset,
          openPanel: canvasScope.edits.openPlayerPanel,
          threads: canvasScope.drawer.threads,
          active: canvasScope.drawer.activeConversation,
          summary: canvasScope.drawer.threadSummary,
          activate: canvasScope.drawer.activateThread,
        ),
      ),
    );
  }

  @override
  /// Takes shelf items anywhere on the canvas and outlines where they land.
  Widget assetDropTarget() => Positioned.fill(
    child: DragTarget<StudyAsset>(
      onMove: (e) {
        final box = canvasScope.input.inputSurface.currentContext?.findRenderObject() as RenderBox?;
        if (box == null) return;
        final p = box.globalToLocal(e.offset);
        final s = e.data.size * document!.zoom;
        canvasScope.transfer.dropHint.value = Rect.fromCenter(center: p, width: s.width, height: s.height);
      },
      onLeave: (_) => canvasScope.transfer.dropHint.value = null,
      onAcceptWithDetails: (e) {
        canvasScope.transfer.dropHint.value = null;
        final box = canvasScope.input.inputSurface.currentContext?.findRenderObject() as RenderBox?;
        if (box == null) return;
        unawaited(_placeAsset(e.data, canvasScope.viewport.toWorld(box.globalToLocal(e.offset))));
      },
      builder: (context, _, _) => const SizedBox.expand(),
    ),
  );

  @override
  Widget dropOutline() => Positioned.fill(
    child: IgnorePointer(
      child: ValueListenableBuilder<Rect?>(
        valueListenable: canvasScope.transfer.dropHint,
        builder: (context, rect, _) =>
            CustomPaint(painter: _DropOutline(rect, Theme.of(context).colorScheme.primary)),
      ),
    ),
  );

  /// Places [a] centred on [at] (world coordinates), or in view when null.
  Future<void> _placeAsset(StudyAsset a, [Offset? at]) async {
    final d = document;
    if (d == null) return;
    if (!d.editable(d.activeLayer)) {
      toast(l10n.studyPickLayer, kind: ToastKind.warning);
      return;
    }
    at ??= canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero));
    switch (a.kind) {
      case 'file':
        await canvasScope.transfer.import(courseware: a.data as String, wholeCourse: true, at: at);
        return;
      case 'new-thread':
        await canvasScope.drawer.startConversation(bind: false);
        return;
      case 'thread':
        final card = d.cards.where((c) => c.id == a.data).firstOrNull;
        if (card == null) return;
        d.checkpoint();
        card.rect = Rect.fromCenter(center: at, width: card.rect.width, height: card.rect.height);
        d.changed();
        canvasScope.drawer.activateThread(card.id);
        return;
    }
    StudyCard? card;
    try {
      card = switch (a.kind) {
        'segments' => transcriptCard(a.data as List<Segment>, at),
        'quiz' => await _practiceCard(a.data as String, at),
        'note' => await noteCard(a.data as String, at: at),
        _ => null,
      };
    } catch (e) {
      toast(l10n.studyShelfLoadFailed(errorText(e, fallback: l10n.studyCheckFile)), kind: ToastKind.error);
      return;
    }
    if (card == null || !mounted || document != d || !d.editable(card.layer)) return;
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    d.checkpoint();
    d.cards.add(card);
    d.changed();
    update(
      () => canvasScope.edits.selection
        ..clear()
        ..add(card!.id),
    );
  }

  @override
  StudyCard transcriptCard(List<Segment> all, Offset at, {StudyCard? source}) {
    // Eight lines a paragraph, within the 32 blocks a card holds.
    final segments = all.take(256).toList();
    final blocks = <StudyBlock>[
      for (var i = 0; i < segments.length; i += 8)
        StudyBlock(
          type: 'paragraph',
          text: [for (final s in segments.skip(i).take(8)) '${fmtClock(s.startMs)}  ${s.text}'].join('\n'),
        ),
    ];
    if (all.length > segments.length) {
      blocks.add(StudyBlock(type: 'paragraph', text: l10n.studyTranscriptExcerpt(segments.length)));
    }
    final first = segments.first, last = segments.last;
    final quote = first.text;
    return StudyCard(
      id: studyId(),
      type: 'note',
      layer: document!.activeLayer,
      rect: Rect.fromCenter(center: at, width: 420, height: 320),
      title: l10n.studyTranscriptTitle('${fmtClock(first.startMs)}–${fmtClock(last.endMs)}'),
      blocks: blocks,
      transcript: StudyTranscript.recording(
        source?.sourceLectureId.isNotEmpty == true ? source!.sourceLectureId : widget.player?.lectureId,
        [for (final s in segments) StudyCue(s.startMs, s.endMs, s.text)],
      ),
      sources: [
        StudyAnchor(
          id: studyId(),
          objectId: source?.id ?? 'lecture',
          kind: 'video',
          workspaceId: widget.apiWorkspace,
          timeStartMs: first.startMs,
          timeEndMs: math.max(first.startMs, last.endMs),
          quote: quote.substring(0, math.min(200, quote.length)),
        ),
      ],
    );
  }

  Future<StudyCard?> _practiceCard(String id, Offset at) async {
    final quiz = Quiz(
      ((await widget.api.get('/api/quizzes/${Uri.encodeComponent(id)}')) as Map).cast<String, dynamic>(),
    );
    if (!mounted || quiz.questions.isEmpty) return null;
    const letters = 'ABCDEFGH';
    return StudyCard(
      id: studyId(),
      type: 'practice',
      layer: document!.activeLayer,
      rect: Rect.fromCenter(center: at, width: 520, height: 560),
      title: quiz.title,
      blocks: [
        for (final (i, q) in quiz.questions.take(32).indexed)
          StudyBlock(
            type: 'exercise',
            text: [
              '${i + 1}. ${q.stem}',
              for (final (j, o) in q.options.take(8).indexed) '${letters[j]}. ${o.text}',
            ].join('\n'),
            hint: q.hint,
            answer: q.answer >= 0 && q.answer < q.options.length
                ? [
                    l10n.studyAnswerLabel(letters[q.answer]),
                    q.options[q.answer].rationale,
                  ].where((s) => s.isNotEmpty).join('\n')
                : '',
          ),
      ],
    );
  }

  @override
  Future<StudyCard?> noteCard(String id, {Offset? at}) async {
    final d = document!;
    final note = Note(
      ((await widget.api.get('/api/notes/${Uri.encodeComponent(id)}')) as Map).cast<String, dynamic>(),
    );
    if (!mounted || document != d) return null;
    final center = at ?? Offset.zero;
    if (!widget.standalone && note.courseId == widget.ctl.course?.id) {
      final lesson = note.lectureId == widget.ctl.lectureId && RegExp(r'^lesson-[a-f0-9]{32}$').hasMatch(id);
      return StudyCard(
        id: studyId(),
        type: 'text',
        layer: d.activeLayer,
        generation: lesson ? 'lesson-note' : 'linked-note',
        documentId: id,
        rect: Rect.fromCenter(center: center, width: 540, height: 500),
        title: note.title,
        text: note.body,
      );
    }
    final blocks = studyBlocksFromMarkdown(note.body);
    return StudyCard(
      id: studyId(),
      type: 'note',
      layer: document!.activeLayer,
      rect: Rect.fromCenter(center: center, width: 480, height: 420),
      title: note.title.isEmpty ? l10n.studyShelfNotes : note.title,
      blocks: blocks.isEmpty ? [StudyBlock(type: 'paragraph')] : blocks,
    );
  }
}

/// Headings, lists, steps, code and paragraphs from a note's Markdown, within
/// the 32 blocks a card holds; anything past that joins the last paragraph.
List<StudyBlock> studyBlocksFromMarkdown(String text) {
  final out = <StudyBlock>[];
  final para = <String>[];
  List<String>? items;
  String? kind;
  void flush() {
    if (para.isNotEmpty) {
      out.add(StudyBlock(type: 'paragraph', text: para.join('\n')));
      para.clear();
    }
    if (items != null && items!.isNotEmpty) {
      out.add(StudyBlock(type: kind!, items: items!.take(30).toList()));
    }
    items = null;
  }

  final lines = text.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trimRight();
    if (line.trimLeft().startsWith('```')) {
      flush();
      final language = line.trimLeft().substring(3).trim();
      final code = <String>[];
      while (++i < lines.length && !lines[i].trimLeft().startsWith('```')) {
        code.add(lines[i]);
      }
      out.add(StudyBlock(type: 'code', text: code.join('\n'), language: language));
      continue;
    }
    final heading = RegExp(r'^#{1,6}\s+(.*)').firstMatch(line);
    final bullet = RegExp(r'^\s*[-*+]\s+(.*)').firstMatch(line);
    final step = RegExp(r'^\s*\d+[.)]\s+(.*)').firstMatch(line);
    if (heading != null) {
      flush();
      out.add(StudyBlock(type: 'heading', text: heading.group(1)!));
    } else if (bullet != null || step != null) {
      final k = bullet != null ? 'list' : 'steps';
      if (para.isNotEmpty || kind != k) flush();
      kind = k;
      (items ??= []).add((bullet ?? step)!.group(1)!);
    } else if (line.trim().isEmpty) {
      flush();
    } else {
      if (items != null) flush();
      para.add(line);
    }
  }
  flush();
  if (out.length > 32) {
    final rest = out.sublist(31).map((b) => b.plainText).join('\n\n');
    out
      ..removeRange(31, out.length)
      ..add(StudyBlock(type: 'paragraph', text: rest));
  }
  return out;
}

class _DropOutline extends CustomPainter {
  _DropOutline(this.rect, this.color);
  final Rect? rect;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = rect;
    if (r == null) return;
    final shape = RRect.fromRectAndRadius(r, const Radius.circular(Corners.lg));
    canvas.drawRRect(shape, Paint()..color = color.withValues(alpha: .07));
    final path = Path()..addRRect(shape);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = color.withValues(alpha: .7);
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 12) {
        canvas.drawPath(m.extractPath(d, math.min(m.length, d + 7)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DropOutline o) => o.rect != rect || o.color != color;
}

mixin CanvasPlaceChatCards on CanvasChromeBase {
  @override
  bool hasChatCard(String id) => document?.cards.any((c) => c.id == id) ?? false;
  @override
  void placeChatCards(List rows) {
    final d = document;
    if (!mounted || d == null || !d.editable(d.activeLayer) || rows.isEmpty) {
      throw StateError(l10n.attMissing);
    }
    final existing = d.cards.where((c) => c.id == rows.first['id']).firstOrNull;
    if (existing != null) {
      canvasScope.drawer.revealCard(existing);
      return;
    }
    final cards = [for (final r in rows) StudyCard.fromJson(r as Map)];
    if (!d.canAddObjects(cards.length)) {
      throw FormatException(l10n.studyCardLimit);
    }
    d.checkpoint();
    var at = canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero));
    for (final card in cards) {
      card.layer = d.activeLayer;
      card.rect = Rect.fromCenter(center: at, width: card.rect.width, height: card.rect.height);
      d.cards.add(card);
      at += Offset(0, card.rect.height + 32);
    }
    d.changed();
    canvasScope.drawer.revealCard(cards.first);
  }
}
