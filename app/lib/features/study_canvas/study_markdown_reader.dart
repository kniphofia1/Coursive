import '../../widgets/markdown_editing.dart';
import 'reference_picker.dart';
import 'canvas_config.dart';
import 'study_ui_fabric_bridge.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import 'canvas_ports.dart';
import '../../core/reference_navigation.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/coursive_markdown.dart';
import '../../widgets/states.dart';
import '../../widgets/timestamp_links.dart';

import 'dart:async';
import 'dart:math' as math;

import 'document_lecture_links.dart';
import 'markdown_passage_locator.dart';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as file_path;

import 'study_document.dart';

import 'markdown_selection.dart';
import 'markdown_paper_window.dart';
export 'markdown_selection.dart' show CanvasAnnotationMeasure, AnnotationMeasureBox;

mixin StudyMarkdownEditing on MaterialReaderBase {
  List<CanvasMarkdownMark> _marksFor(StudyCard card, int block) {
    final d = document!;
    if (!identical(markdownMarksDocument, d) || markdownMarksEdit != d.edit) {
      markdownMarksDocument = d;
      markdownMarksEdit = d.edit;
      markdownMarks = {};
      for (final linked in d.cards) {
        if (!linked.derivedAsideCard || !d.visible(linked.layer)) {
          continue;
        }
        for (final anchor in linked.sources) {
          if (anchor.quote.isEmpty) continue;
          final block = markdownBlockIndex(anchor.id);
          if (block == null && anchor.end <= anchor.start) continue;
          (markdownMarks[anchor.objectId] ??= {}).putIfAbsent(block, () => []).add((
            anchor: anchor,
            highlight: linked.passageNote,
            term: null,
            style: null,
          ));
        }
      }
    }
    final marks = markdownMarks[card.id];
    return [
      if (block < 0)
        for (final m in card.readingMarks)
          if (m['anchor'] case final Map a)
            (anchor: StudyAnchor.fromJson(a), highlight: true, term: null, style: m['style'] as String?),
      ...?marks?[block],
      ...?marks?[null],
      if (block < 0)
        for (final edge in canvasScope.evidence.anchorGraph.outgoing(card.id))
          if (!edge.legacy && edge.source.kind == 'text')
            if (canvasScope.evidence.anchorAt(edge.source, edge.id) case final anchor?)
              (anchor: anchor, highlight: false, term: edge.target.card, style: null),
    ];
  }

  Future<void> _patchReference(StudyCard card, int block, String before, int start, int end, String replacement) async {
    final d = document;
    if (d == null || !d.editable(card.layer) || d.cardById(card.id) != card || start < 0 || end > before.length) return;
    if ((block < 0 ? card.text : card.blocks[block].text) != before || canvasScope.edits.textCard != null) return;
    final text = before.replaceRange(start, end, replacement);
    if (card.markdownReader || card.linkedNote || card.lessonNote) {
      final edits = canvasScope.edits;
      await edits.text(card);
      if (!mounted || edits.textCard != card || edits.textInput.text != before) return;
      edits.textInput.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: start + replacement.length),
      );
      await edits.saveText();
      return;
    }
    if (text.length > 200000) return;
    d.checkpoint();
    if (block >= 0) {
      card.blocks[block].text = text;
    } else {
      rebaseMarkdownNotes(card, text);
      card.text = text;
    }
    d.changed();
  }

  @override
  Widget markdownPassage(StudyCard card, String body, {int block = -1, int? sectionOffset, Widget? rendered}) {
    final header = sectionOffset == null && block < 0 && body == card.text
        ? math.max(coursiveMarkdownBodyStart(body), pinnedFabricPrefix(card))
        : 0;
    if (header > 0) body = body.substring(header);
    final fabricIndex = FabricIndex();
    for (var i = 0; i < block; i++) {
      fabricIndex.add(card.blocks[i].text);
    }
    final rawOffset = sectionOffset ?? (header == 0 ? null : header);
    final original = block < 0 ? card.text : card.blocks[block].text;
    final links = canvasScope.media.lectureLinks;
    final marks = canvasScope.transfer.snapshotting ? const <CanvasMarkdownMark>[] : _marksFor(card, block);
    // Text selection and passage anchors need every glyph, including those
    // outside the current viewport. Ink is already in paper coordinates.
    final deferLayout = card.markdownReader && block < 0 && sectionOffset == null &&
        canvasScope.tools.activeTool != StudyTool.select && !canvasScope.transfer.snapshotting &&
        marks.isEmpty && canvasScope.evidence.anchorGraph.outgoing(card.id).isEmpty &&
        canvasScope.evidence.anchorGraph.backlinks(card.id).isEmpty;
    final content = MarkdownTimeScope(
      clock: canvasScope.media.lecturePosition,
      bind: (stamp) {
        if (card.sources.any(DocumentLectureLinks.receipt)) {
          unawaited(canvasScope.media.readTimeSources(card, stamp.ref));
        }
        final id = links.resolve(card, stamp.ref, block < 0 ? (rawOffset ?? 0) + stamp.offset : null).lectureId ?? '';
        return (
          id: id,
          until: links.endExclusive(card, stamp.ref, id),
          open: () => canvasScope.media.openDocumentTime(card, stamp, (rawOffset ?? 0) + stamp.offset, block),
        );
      },
      child:
          rendered ??
          CoursiveMarkdown(
            body,
            documentBuilder: deferLayout ? MarkdownPaperWindow.render : null,
            fabric: cardFabric(canvasScope, card, blockIndex: block, offset: header),
            fabricPrefix: fabricIndex.preceding,
            fabricRepeats: block <= 0 ? const {} : fabricIndex.add(body),
            allowRemoteImages: !card.assistantMarkdown,
            lectureId: links.resolve(card).lectureId ?? '',
            onRef: openMarkdownReference,
            onEditRef: document?.editable(card.layer) != true ? null : (start, raw, label, url, jump, anchor) async {
              final at = (rawOffset ?? 0) + start;
              if (at < 0 || !original.startsWith(raw, at)) return;
              final next = await editReference(
                context,
                MarkdownLink(label, url),
                anchor,
                jump,
                () => pickReference(
                  context,
                  widget.api,
                  doc: document,
                  canvas: widget.canvasId,
                  playheadMs: widget.playheadMs,
                  player: widget.player, videoTimes: canvasScope.media.localVideoTimes,draggable:false,
                ),
              );
              if (mounted && next != null) await _patchReference(card, block, original, at, at + raw.length, next);
            },
            linkDecorationStyle: TextDecorationStyle.dashed,
            baseDir: card.originalPath.isEmpty ? '' : file_path.posix.dirname(card.originalPath),
            style: TextStyle(fontSize: 16, height: 1.55, color: StudyChrome.of(context).ink),
          ),
    );
    Widget passage(bool selectable, Widget bodyWidget) {
      if (!selectable && marks.isEmpty && !card.markdownReader) return bodyWidget;
      return SelectableMarkdownPassage(
        key: ValueKey('markdown/${card.id}/$block'),
        card: card,
        block: block,
        body: body,
        sectionOffset: rawOffset,
        isReaderSection: sectionOffset != null,
        sourceText: block < 0 ? card.text : card.contentText,
        selectable: selectable,
        marks: marks,
        owner: canvasScope.evidence,
        findNote: (p) => document!.cards
            .where(
              (c) =>
                  c.generation == 'markdown-annotation' &&
                  document!.visible(c.layer) &&
                  c.sources.any((a) => a.objectId == card.id && p.matches(a)),
            )
            .firstOrNull,
        edit: card.markdownReader ? (p) => canvasScope.edits.text(card, p.range) : null,
        annotate: (p, note) {
          _annotatePassage(card, p, note);
        },
        linkedAsides: (p) => document!.cards.where(
          (c) =>
              c.derivedAsideCard &&
              !c.passageNote &&
              document!.visible(c.layer) &&
              c.sources.any((a) => a.objectId == card.id && p.matches(a)),
        ),
        reveal: showPassageCard,
        takeReveal: (evidence) {
          if (sectionOffset != null) {
            if (!identical(readerEvidence.value, evidence)) return false;
            readerEvidence.value = null;
          } else {
            if (!identical(canvasScope.evidence.locatedEvidence, evidence) ||
                canvasScope.evidence.evidenceLanding.isCompleted) {
              return false;
            }
            canvasScope.evidence.locatedEvidence = null;
          }
          return true;
        },
        evidence: sectionOffset == null ? canvasScope.evidence.evidenceFocus : readerEvidence,
        changeMark: (p, style) {
          final d = document!;
          if (!d.editable(card.layer) || d.cardById(card.id) != card) return;
          final anchor = _passageAnchor(card, p);
          d.checkpoint();
          card.readingMarks = [
            for (final m in card.readingMarks)
              if (m['anchor']['id'] != anchor.id) m,
            if (style != null) {'style': style, 'anchor': anchor.json()},
          ];
          d.changed();
        },
        onPassageMissing: () => toast(l10n.studyEvidenceStale, kind: ToastKind.warning),
        aside: (p) {
          final anchor = _passageAnchor(card, p);
          canvasScope.drawer.startConversation(
            beside: card,
            passageAnchor: anchor,
            passageQuote: p.quote,
            sourceQuery: passageQuery(anchor),
          );
        },
        child: bodyWidget,
      );
    }

    if (canvasScope.tools.activeTool != StudyTool.select || canvasScope.transfer.snapshotting) {
      return passage(false, content);
    }
    return DragTarget<MarkdownLink>(
      onWillAcceptWithDetails: (_) => document?.editable(card.layer) == true,
      onAcceptWithDetails: (details) {
        final surface = canvasScope.input.inputSurface.currentContext?.findRenderObject();
        if (surface is! RenderBox) return;
        final world = canvasScope.viewport.toWorld(surface.globalToLocal(details.offset));
        final point = document?.passageViews[card.id]?.passageAt(world);
        final at = block >= 0 ? original.length : point?.end ?? original.length;
        unawaited(_patchReference(card, block, original, at, at, ' ${details.data.source}'));
      },
      builder: (_, pending, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: pending.isEmpty ? null : Theme.of(context).colorScheme.primary.withValues(alpha: .08),
        ),
        child: ValueListenableBuilder<bool>(
          valueListenable: canvasScope.input.pinching,
          child: content,
          builder: (_, pinching, bodyWidget) => passage(!pinching, bodyWidget!),
        ),
      ),
    );
  }

  @override
  void openMarkdownReference(CoursiveRef ref) {
    if (ref is LibraryRef && ref.uri.host == 'discussion') {
      final parts = ref.uri.pathSegments;
      if (parts.first != widget.canvasId) return;
      final ids = ref.uri.queryParametersAll['turn'] ?? const [];
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.drawerReturnTopic),
          content: SizedBox(
            width: 520,
            child: FutureBuilder<dynamic>(
              future: widget.api.studyConversation(widget.apiWorkspace, parts[1]),
              builder: (_, snapshot) {
                if (snapshot.hasError) return Text(l10n.studyEvidenceMissing);
                if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
                final turns = (snapshot.data['turns'] as List).whereType<Map>().where(
                  (t) => t['topicId'] == parts[2] && ids.contains(t['id']),
                );
                if (turns.isEmpty) return Text(l10n.studyEvidenceMissing);
                return ListView(
                  shrinkWrap: true,
                  children: [
                    for (final t in turns) ...[
                      Text(t['question'], style: Theme.of(ctx).textTheme.titleSmall),
                      SelectableText(t['answer']),
                      const Divider(),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      );
      return;
    }
    final lectureId = widget.player?.lectureId ?? '';
    if (focusedMaterial == null && canvasScope.evidence.followCanvasReference(ref, lectureId)) {
      return;
    }
    openRef(
      context,
      ref,
      lectureId: lectureId,
      onSeek: (time) => playReadingReference(
        time.lectureId.isEmpty ? lectureId : time.lectureId,
        time.startMs ?? time.seconds * 1000,
      ),
      onPlay: (id, ms) {
        if (!canvasScope.evidence.showCanvasRecording(id, ms)) unawaited(playReadingReference(id, ms));
      },
    );
  }

  // Keep exact anchors in the unchanged prefix and suffix of a source edit.
  // An annotation whose passage was replaced keeps its original quotation.
  @override
  void rebaseMarkdownNotes(StudyCard card, String next) {
    final old = card.text;
    if (!card.markdownReader || old == next) return;
    final edit = MarkdownPassageEdit(old, next);
    for (final note in document!.cards.where((c) => c.derivedAsideCard)) {
      for (var i = 0; i < note.sources.length; i++) {
        final anchor = note.sources[i];
        if (anchor.objectId != card.id) continue;
        final range = edit.move((start: anchor.start, end: anchor.end), anchor.quote, anchor.fingerprint);
        if (range == null) continue;
        note.sources = List.of(note.sources)
          ..[i] = StudyAnchor.fromJson({
            ...anchor.json(),
            'start': range.start,
            'end': range.end,
            'fingerprint': 'source-${edit.next.hash}',
          });
      }
    }
  }

  StudyAnchor _passageAnchor(StudyCard source, MarkdownPassageSelection passage) => StudyAnchor(
    id: passage.locator,
    objectId: source.id,
    workspaceId: widget.canvasId,
    kind: source.type,
    start: passage.range?.start ?? 0,
    end: passage.range?.end ?? 0,
    fingerprint: passage.fingerprint,
    quote: passage.sourceQuote,
  );

  @override
  Map<String, dynamic> passageQuery(StudyAnchor a) => {
    'objects': [a.objectId],
    'include_video': false,
    'selection': {
      if (a.end > a.start) ...{'object_id': a.objectId, 'start': a.start, 'end': a.end},
    },
  };

  void _annotatePassage(StudyCard source, MarkdownPassageSelection passage, StudyCard? existing) {
    final d = document!;
    if (!d.editable(existing?.layer ?? source.layer)) {
      toast(l10n.studyLocked, kind: ToastKind.warning);
      return;
    }
    if (existing == null && !d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    final note =
        existing ??
        StudyCard(
          id: studyId(),
          type: 'text',
          layer: source.layer,
          rect: canvasScope.drawer.placeNear(source.visualBounds, const Size(320, 180)),
          title: passage.quote.characters.take(60).toString(),
          generation: 'markdown-annotation',
          sources: [_passageAnchor(source, passage)],
        );
    if (existing == null) {
      d.checkpoint();
      d.cards.add(note);
      d.changed();
    }
    if (note.collapsed && focusedMaterial == null) {
      d.checkpoint();
      canvasScope.scene.setCardCollapsed(note, false);
      d.changed();
    }
    canvasScope.edits.passageEditCheckpoint = null;
    canvasScope.edits.editingPassage = note.id;
    showPassageCard(note);
  }

  @override
  Widget passageEditor(StudyCard card, {required bool canvas}) {
    final field = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, 0, Space.sm),
        child: TextFormField(
          key: ObjectKey(card),
          initialValue: card.text,
          autofocus: true,
          minLines: 1,
          maxLines: null,
          maxLength: 2000,
          buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
          decoration: InputDecoration.collapsed(hintText: l10n.studyAnnotationHint),
          onChanged: (value) {
            final d = document!;
            if (!d.editable(card.layer) || !d.cards.contains(card)) return;
            if (canvasScope.edits.passageEditCheckpoint != card.id) {
              d.checkpoint();
              canvasScope.edits.passageEditCheckpoint = card.id;
            }
            card.text = value;
            d.changed();
          },
        ),
      ),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: readingScroll(card, field, canvas: canvas)),
        Padding(
          padding: const EdgeInsets.only(top: 2, right: Space.xs),
          child: IconButton(
            tooltip: l10n.commonSave,
            constraints: const BoxConstraints.tightFor(width: 36, height: 36),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.check, size: 18),
            onPressed: () => update(() {
              canvasScope.edits.editingPassage = null;
              canvasScope.edits.passageEditCheckpoint = null;
            }),
          ),
        ),
      ],
    );
  }
}
