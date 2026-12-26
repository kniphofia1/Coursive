import 'anchor_graph.dart';
import 'anchor_hotspot.dart';
import 'canvas_config.dart';
import 'canvas_pointer_policy.dart';
import 'study_ui_fabric_bridge.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import 'canvas_ports.dart';
import '../../core/reference_navigation.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/coursive_markdown.dart';
import '../../widgets/reading_selection_menu.dart';
import '../../widgets/states.dart';
import '../../widgets/timestamp_links.dart';
import '../plugins/selection_context.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'document_lecture_links.dart';
import 'markdown_passage_locator.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as file_path;
import 'package:val_latex_flutter/val_latex_flutter.dart' hide Segment;

import 'study_document.dart';
import 'study_pdf_selection.dart';
import 'text_fingerprint.dart';

/// Native selection offsets address rendered text. Only a verified, literal
/// source match is an exact UTF-16 range the daemon may slice.
class _MarkdownPassage {
  const _MarkdownPassage(
    this.quote,
    this.locator,
    this.fingerprint,
    this.range,
    this.sourceQuote,
    this.revision,
  );
  final String quote, locator, fingerprint, sourceQuote;
  final TextRange? range;

  final PassageRevision revision;

  bool matches(StudyAnchor anchor) {
    if (anchor.end > anchor.start) {
      if (range == null || !revision.accepts(anchor.fingerprint)) return false;
      return anchor.quote == sourceQuote && anchor.start == range!.start && anchor.end == range!.end;
    }
    return anchor.quote == quote && anchor.id == locator && anchor.fingerprint == fingerprint;
  }
}



typedef _MarkdownFragment = ({
  RenderBox renderObject,
  RenderParagraph? paragraph,
  int start,
  String text,
  String? mathSource,
});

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
          ));
        }
      }
    }
    final marks = markdownMarks[card.id];
    return [
      ...?marks?[block], ...?marks?[null],
      if (block < 0)
        for (final edge in canvasScope.evidence.anchorGraph.outgoing(card.id))
          if (!edge.legacy && edge.source.kind == 'text')
            if (canvasScope.evidence.anchorAt(edge.source, edge.id) case final anchor?)
              (anchor: anchor, highlight: false, term: edge.target.card),
    ];
  }

  @override
  Widget markdownPassage(
    StudyCard card,
    String body, {
    int block = -1,
    int? sectionOffset,
    Widget? rendered,
  }) {
    final header = sectionOffset == null && block < 0 && body == card.text
        ? math.max(coursiveMarkdownBodyStart(body), pinnedFabricPrefix(card))
        : 0;
    if (header > 0) body = body.substring(header);
    final fabricIndex = FabricIndex();
    for (var i=0; i<block; i++) {
      fabricIndex.add(card.blocks[i].text);
    }
    final rawOffset = sectionOffset ?? (header == 0 ? null : header);
    final links = canvasScope.media.lectureLinks;
    final content = MarkdownTimeScope(
      clock: canvasScope.media.lecturePosition,
      bind: (stamp) {
        if (card.sources.any(DocumentLectureLinks.receipt)) {
          unawaited(canvasScope.media.readTimeSources(card, stamp.ref));
        }
        final id =
            links.resolve(card, stamp.ref, block < 0 ? (rawOffset ?? 0) + stamp.offset : null).lectureId ??
            '';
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
            fabric: cardFabric(canvasScope, card, blockIndex: block, offset: header),
            fabricPrefix: fabricIndex.preceding,
            fabricRepeats: block <= 0 ? const {} : fabricIndex.add(body),
            allowRemoteImages: !card.assistantMarkdown,
            lectureId: links.resolve(card).lectureId ?? '',
            onRef: openMarkdownReference,
            linkDecorationStyle: TextDecorationStyle.dashed,
            baseDir: card.originalPath.isEmpty ? '' : file_path.posix.dirname(card.originalPath),
            style: TextStyle(fontSize: 16, height: 1.55, color: StudyChrome.of(context).ink),
          ),
    );
    final marks = canvasScope.transfer.snapshotting ? const <CanvasMarkdownMark>[] : _marksFor(card, block);
    Widget passage(bool selectable, Widget bodyWidget) {
      if (!selectable && marks.isEmpty) return bodyWidget;
      return _SelectableMarkdownPassage(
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
    return ValueListenableBuilder<bool>(
      valueListenable: canvasScope.input.pinching,
      child: content,
      builder: (_, pinching, bodyWidget) => passage(!pinching, bodyWidget!),
    );
  }

  @override
  void openMarkdownReference(CoursiveRef ref) {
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

  StudyAnchor _passageAnchor(StudyCard source, _MarkdownPassage passage) => StudyAnchor(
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

  void _annotatePassage(StudyCard source, _MarkdownPassage passage, StudyCard? existing) {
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

class CanvasAnnotationMeasure extends SingleChildRenderObjectWidget {
  const CanvasAnnotationMeasure({super.key, required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  AnnotationMeasureBox createRenderObject(BuildContext context) => AnnotationMeasureBox(onHeight);
  @override
  void updateRenderObject(BuildContext context, AnnotationMeasureBox renderObject) =>
      renderObject.onHeight = onHeight;
}

class AnnotationMeasureBox extends RenderProxyBox {
  AnnotationMeasureBox(this.onHeight);
  ValueChanged<double> onHeight;
  double? reported;
  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (reported == height) return;
    reported = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached && reported == height) onHeight(height);
    });
  }
}

class _SelectableMarkdownPassage extends StatefulWidget {
  const _SelectableMarkdownPassage({
    super.key,
    required this.card,
    this.sectionOffset,
    required this.isReaderSection,
    this.sourceText,
    required this.block,
    required this.body,
    required this.selectable,
    required this.marks,
    required this.owner,
    required this.child,
    required this.findNote,
    required this.linkedAsides,
    required this.reveal,
    required this.evidence,
    required this.takeReveal,
    required this.onPassageMissing,
    required this.annotate,
    required this.edit,
    required this.aside,
  });
  final EvidenceBase owner;
  final StudyCard card;
  final String body;
  final int block;
  final int? sectionOffset;
  final bool isReaderSection;
  final String? sourceText;
  final bool selectable;
  final List<CanvasMarkdownMark> marks;
  final Widget child;
  final Iterable<StudyCard> Function(_MarkdownPassage) linkedAsides;
  final ValueChanged<StudyCard> reveal;
  final ValueListenable<Map?> evidence;
  final bool Function(Map) takeReveal;
  final VoidCallback onPassageMissing;
  final StudyCard? Function(_MarkdownPassage) findNote;
  final void Function(_MarkdownPassage, StudyCard?) annotate;
  final ValueChanged<_MarkdownPassage>? aside, edit;
  @override
  State<_SelectableMarkdownPassage> createState() => _SelectableMarkdownPassageState();
}

class _SelectableMarkdownPassageState extends State<_SelectableMarkdownPassage> {
  final _range = SelectionListenerNotifier();
  final _area = GlobalKey<SelectionAreaState>();
  final _desktopMenu = ContextMenuController();
  final _passagePaint = GlobalKey();
  final _passageBoxes = ValueNotifier<List<Rect>>(const []);
  Timer? _clearPassage;
  String _quote = '';
  PassageRevision? _revision;
  _MarkdownPassage? _lastPassage;
  @override
  void initState() {
    super.initState();
    widget.evidence.addListener(_scrollToCitation);
    _scrollToCitation();
  }

  List<_MarkdownFragment> _fragments(RenderObject root) {
    final fragments = <_MarkdownFragment>[];
    void collect(RenderObject node) {
      if (node is RenderParagraph && node.registrar != null) {
        // Inline chips and formulas register their own selectables. Visit them
        // at their placeholder, between the surrounding text runs.
        final inline = <RenderObject>[];
        node.visitChildren(inline.add);
        var child = 0, offset = 0;
        node.text.visitChildren((span) {
          if (span is PlaceholderSpan) {
            if (child < inline.length) collect(inline[child++]);
            offset++;
          } else if (span is TextSpan && span.text?.isNotEmpty == true) {
            fragments.add((
              renderObject: node,
              paragraph: node,
              start: offset,
              text: span.text!,
              mathSource: null,
            ));
            offset += span.text!.length;
          }
          return true;
        });
        return;
      }
      if (node is RenderMath && node.registrar != null) {
        if (node.contentLength > 0) {
          fragments.add((
            renderObject: node,
            paragraph: null,
            start: 0,
            text: '\uFFFC' * node.contentLength,
            mathSource: node.result?.source.original,
          ));
        }
        return;
      }
      node.visitChildren(collect);
    }

    collect(root);
    return fragments;
  }

  Iterable<({RenderBox renderObject, Rect box})> _rangeBoxes(
    TextRange range,
    List<_MarkdownFragment> fragments, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
  }) sync* {
    var offset = 0;
    for (final fragment in fragments) {
      final from = math.max(0, range.start - offset);
      final to = math.min(fragment.text.length, range.end - offset);
      offset += fragment.text.length;
      if (from < to) {
        final paragraph = fragment.paragraph;
        if (paragraph != null) {
          for (final box in paragraph.getBoxesForSelection(
            TextSelection(baseOffset: fragment.start + from, extentOffset: fragment.start + to),
            boxHeightStyle: boxHeightStyle,
          )) {
            yield (renderObject: paragraph, box: box.toRect());
          }
        } else {
          yield (renderObject: fragment.renderObject, box: Offset.zero & fragment.renderObject.size);
        }
      }
      if (offset >= range.end) break;
    }
  }

  // Translate saved anchors through the current text layout, so line breaks
  // and resizing only change the marks' geometry.
  List<_MarkRegion> _painted = const [];

  AnchorLink? _hit(Offset global) {
    final root = _passagePaint.currentContext?.findRenderObject();
    if (root is! RenderBox || !root.hasSize) return null;
    final local = root.globalToLocal(global);
    for (final part in _painted) {
      if (!part.box.contains(local)) continue;
      for (final edge in widget.owner.anchorGraph.outgoing(widget.card.id)) {
        if (edge.id == part.anchor.id || edge.legacy && edge.source.kind == 'text' &&
            edge.source.start == part.anchor.start && edge.source.quote == part.anchor.quote) {
          return edge;
        }
      }
    }
    return null;
  }

  Iterable<_MarkRegion> _markBoxes() sync* {
    if (widget.marks.isEmpty) return;
    final root = _passagePaint.currentContext?.findRenderObject();
    if (root == null) return;
    final fragments = _fragments(root);
    final locator = _locator(fragments);
    for (final mark in widget.marks) {
      final range = _renderedRange(mark.anchor, locator);
      if (range == null) continue;
      final boxes = _rangeBoxes(
        range,
        fragments,
        boxHeightStyle: mark.highlight ? ui.BoxHeightStyle.tight : ui.BoxHeightStyle.max,
      ).map((part) => MatrixUtils.transformRect(part.renderObject.getTransformTo(root), part.box));
      for (final box in mark.highlight ? boxes : _joinUnderlineRuns(boxes)) {
        yield (box: box, highlight: mark.highlight, anchor: mark.anchor, term: mark.term);
      }
    }
  }

  // Continue the dash pattern across adjacent font runs on the same line.
  Iterable<Rect> _joinUnderlineRuns(Iterable<Rect> boxes) sync* {
    final ordered = boxes.toList()
      ..sort((a, b) {
        final byLine = a.top.compareTo(b.top);
        return byLine == 0 ? a.left.compareTo(b.left) : byLine;
      });
    Rect? line;
    for (final box in ordered) {
      if (line != null) {
        if (line.top == box.top && line.bottom == box.bottom && box.left <= line.right + .01) {
          line = line.expandToInclude(box);
          continue;
        }
        yield line;
      }
      line = box;
    }
    if (line != null) yield line;
  }

  // The selection offsets count selectable characters, which exclude the
  // placeholders Flutter inserts for inline widgets such as formulas.
  void _scrollToCitation() {
    _clearPassage?.cancel();
    _passageBoxes.value = const [];
    final evidence = widget.evidence.value;
    if (evidence?['anchor'] is! Map ||
        (evidence!.containsKey('section_offset') && evidence['section_offset'] != widget.sectionOffset)) {
      return;
    }
    final anchor = StudyAnchor.fromJson(evidence['anchor'] as Map);
    if (anchor.objectId != widget.card.id ||
        (markdownBlockIndex(anchor.id) ?? widget.block) != widget.block ||
        anchor.quote.isEmpty) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.selectable || !identical(widget.evidence.value, evidence)) {
        return;
      }
      final paintContext = _passagePaint.currentContext;
      final root = paintContext?.findRenderObject();
      if (paintContext == null || root == null) return;
      final fragments = _fragments(root);
      final locator = _locator(fragments);
      final range = _renderedRange(anchor, locator);
      if (range == null) {
        if ((widget.block < 0 || markdownBlockIndex(anchor.id) == widget.block) &&
            widget.takeReveal(evidence)) {
          widget.onPassageMissing();
        }
        return;
      }
      final boxes = <Rect>[];
      RenderBox? targetObject;
      Rect? targetLine;
      for (final (:renderObject, :box) in _rangeBoxes(range, fragments)) {
        targetObject ??= renderObject;
        targetLine ??= box;
        boxes.add(MatrixUtils.transformRect(renderObject.getTransformTo(root), box).inflate(2));
      }
      if (targetObject == null || targetLine == null) return;
      final reveal = widget.takeReveal(evidence);
      _passageBoxes.value = boxes;
      if (!reveal) return;
      _desktopMenu.remove();
      _area.currentState?.selectableRegion.clearSelection();
      final scroll = Scrollable.maybeOf(paintContext);
      final viewport = RenderAbstractViewport.maybeOf(root);
      if (evidence['returning'] == true) {
        // Back restores the saved scroll position before the underline flashes.
      } else if (scroll != null &&
          axisDirectionToAxis(scroll.widget.axisDirection) == Axis.vertical &&
          scroll.position.hasContentDimensions &&
          viewport != null) {
        // A horizontally scrolling table or formula may need to reveal too.
        if (RenderAbstractViewport.maybeOf(targetObject) != viewport) {
          targetObject.showOnScreen(rect: targetLine);
        }
        final position = scroll.position;
        final passage = boxes.reduce((a, b) => a.expandToInclude(b));
        final target = passage.height > position.viewportDimension ? boxes.first : passage;
        final offset = viewport.getOffsetToReveal(root, .5, rect: target).offset;
        position.jumpTo(offset.clamp(position.minScrollExtent, position.maxScrollExtent));
      } else {
        targetObject.showOnScreen(rect: targetLine);
      }
      _clearPassage = Timer(const Duration(milliseconds: 2400), () {
        _passageBoxes.value = const [];
      });
    });
  }

  MarkdownPassageLocator _locator(List<_MarkdownFragment> fragments) => MarkdownPassageLocator(
    revision: _revision ??= PassageRevision(widget.sourceText ?? widget.body),
    body: widget.body,
    base: _sourceBase,
    runs: fragments.map((f) => f.text).toList(),
    mathSources: fragments.map((f) => f.mathSource).toList(),
    isReaderSection: widget.isReaderSection,
  );

  TextRange? _renderedRange(StudyAnchor anchor, MarkdownPassageLocator locator) {
    final renderedOffsets = markdownRenderedOffsets(anchor.id);
    // Before full-document fingerprints, handout locators hashed their block.
    final legacy =
        widget.block >= 0 &&
        markdownBlockIndex(anchor.id) == widget.block &&
        anchor.fingerprint == textFingerprint(widget.body);
    final range = locator.toRendered(
      saved: (start: anchor.start, end: anchor.end),
      quote: anchor.quote,
      fingerprint: legacy ? locator.revision.hash : anchor.fingerprint,
      rendered: markdownBlockIndex(anchor.id) == widget.block ? renderedOffsets : null,
      readerSectionOffset: markdownReaderSectionOffset(anchor.id),
      currentSectionOffset: widget.sectionOffset,
    );
    return range == null ? null : TextRange(start: range.start, end: range.end);
  }

  int get _sourceBase =>
      widget.sectionOffset ??
      (widget.block < 0
          ? 0
          : widget.card.blocks.take(widget.block).fold<int>(0, (n, b) => n + b.plainText.length + 1));

  @override
  void didUpdateWidget(_SelectableMarkdownPassage old) {
    super.didUpdateWidget(old);
    if (old.body != widget.body ||
        old.sectionOffset != widget.sectionOffset ||
        old.sourceText != widget.sourceText) {
      _revision = null;
      _lastPassage = null;
      _quote = '';
      _passageBoxes.value = const [];
      _desktopMenu.remove();
    }
    if (old.selectable && !widget.selectable) {
      _desktopMenu.remove();
      _area.currentState?.selectableRegion.clearSelection();
    }
  }

  @override
  void dispose() {
    _desktopMenu.remove();
    widget.evidence.removeListener(_scrollToCitation);
    _range.dispose();
    _clearPassage?.cancel();
    _passageBoxes.dispose();
    super.dispose();
  }

  _MarkdownPassage? _current() {
    final r = _range.registered ? _range.selection.range : null;
    if (r == null || _quote.trim().isEmpty || _quote.length > 2000) return null;
    final start = math.min(r.startOffset, r.endOffset), end = math.max(r.startOffset, r.endOffset);
    final baseLocator = 'md-${widget.block + 1}-$start-$end';
    final sectionLocator = widget.sectionOffset == null
        ? baseLocator
        : 'md-s${widget.sectionOffset}-$start-$end';
    final previous = _lastPassage;
    if (previous != null &&
        previous.quote == _quote &&
        (previous.locator == baseLocator || previous.locator == sectionLocator) &&
        widget.block < 0) {
      return previous;
    }
    final root = _passagePaint.currentContext?.findRenderObject();
    if (root == null) return null;
    final map = _locator(_fragments(root));
    final exact = map.toSource((start: start, end: end), _quote);
    final locator = widget.isReaderSection && exact == null ? sectionLocator : baseLocator;
    final raw = map.revision.text;
    return _lastPassage = _MarkdownPassage(
      _quote,
      locator,
      widget.isReaderSection ? 'source-${map.revision.hash}' : map.revision.hash,
      exact == null ? null : TextRange(start: exact.start, end: exact.end),
      exact == null ? _quote : raw.substring(exact.start, exact.end),
      map.revision,
    );
  }

  Widget _menu(SelectableRegionState region, TextSelectionToolbarAnchors anchors) {
    final p = _current();
    final note = p == null ? null : widget.findNote(p);
    final selection = p?.range == null
        ? null
        : SelectionContext.parse({
            'kind': 'markdown',
            'card_id': widget.card.id,
            'quote': p!.sourceQuote,
            'utf16_range': [p.range!.start, p.range!.end],
          });
    void dismiss() {
      _desktopMenu.remove();
      region.hideToolbar();
    }

    return TapRegion(
      onTapOutside: (_) => _desktopMenu.remove(),
      child: passageSelectionToolbar(context, selection, anchors, [
        if (p != null)
          ContextMenuButtonItem(
            label: note == null
                ? l10n.studyAddAnnotation
                : '${l10n.studyEditAnnotation} · ${note.text.characters.take(20)}',
            onPressed: () {
              dismiss();
              widget.annotate(p, note);
            },
          ),
        if (p != null && widget.aside != null)
          ContextMenuButtonItem(
            label: l10n.studyHandoutAside,
            onPressed: () {
              dismiss();
              widget.aside!(p);
            },
          ),
        if (p != null)
          for (final (index, card) in widget.linkedAsides(p).indexed)
            ContextMenuButtonItem(
              label: l10n.studyOpenPassageAside(index + 1),
              onPressed: () {
                dismiss();
                widget.reveal(card);
              },
            ),
        if (p != null && widget.edit != null)
          ContextMenuButtonItem(
            label: l10n.studyEditMarkdown,
            onPressed: () {
              dismiss();
              widget.edit!(p);
            },
          ),
        for (final item in readingSelectionActions(region))
          item.copyWith(
            onPressed: () {
              _desktopMenu.remove();
              item.onPressed?.call();
            },
          ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = StudyChrome.of(context).accent;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final passage = Listener(
        onPointerDown: (_) => _desktopMenu.remove(),
        onPointerSignal: (_) => _desktopMenu.remove(),
        onPointerPanZoomStart: (_) => _desktopMenu.remove(),
        onPointerUp: (event) {
          if (!widget.selectable || !CanvasPointerPolicy.precise.contains(event.kind)) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _quote.isEmpty || _area.currentState == null) return;
            final region = _area.currentState!.selectableRegion;
            if (!_range.registered || _range.selection.range == null) return;
            final anchors = CanvasPointerPolicy.pens.contains(event.kind)
                ? TextSelectionToolbarAnchors(primaryAnchor: event.position)
                : region.contextMenuAnchors;
            _desktopMenu.show(context: context, contextMenuBuilder: (_) => _menu(region, anchors));
          });
        },
        child: SelectionArea(
          key: _area,
          onSelectionChanged: (value) {
            _quote = value?.plainText ?? '';
            if (_quote.isEmpty) _desktopMenu.remove();
          },
          contextMenuBuilder: (_, region) => widget.selectable ? _menu(region, region.contextMenuAnchors) : const SizedBox.shrink(),
          child: CanvasPenSelection(
            enabled: widget.selectable,
            onSelection: (text) => _quote = text,
            onCancel: () => _area.currentState?.selectableRegion.clearSelection(),
            child: SelectionListener(
            selectionNotifier: _range,
            child: CustomPaint(
              key: _passagePaint,
              foregroundPainter: _MarkdownPassagePainter(
                boxes: _passageBoxes,
                color: accent.withValues(alpha: .24),
                marks: widget.marks,
                body: widget.body,
                locateMarks: () => _painted = _markBoxes().toList(growable: false),
                mastered: widget.owner.masteredTerms,
                lineColor: accent.withValues(alpha: .78),
                highlightColor: dark ? const Color(0x45CA9238) : const Color(0x59FFD76A),
              ),
              child: widget.child,
            ),
          )),
        ),
    );
    if (!widget.selectable || widget.marks.isEmpty) return passage;
    return AnchorHotspot(owner: widget.owner, hit: _hit, child: passage);
  }
}

typedef _MarkRegion = ({Rect box, bool highlight, StudyAnchor anchor, String? term});

class _MarkdownPassagePainter extends CustomPainter {
  _MarkdownPassagePainter({
    required this.boxes,
    required this.color,
    required this.marks,
    required this.body,
    required this.locateMarks,
    required this.mastered,
    required this.lineColor,
    required this.highlightColor,
  }) : super(repaint: marks.isEmpty ? boxes : Listenable.merge([boxes, mastered]));

  final ValueListenable<Set<String>?> mastered;

  final ValueListenable<List<Rect>> boxes;
  final Color color, lineColor, highlightColor;
  final List<CanvasMarkdownMark> marks;
  final String body;
  final List<_MarkRegion> Function() locateMarks;

  @override
  void paint(Canvas canvas, Size size) {
    if (marks.isNotEmpty) _paintMarks(canvas, size);
    final ink = Paint()..color = color;
    for (final rect in boxes.value) {
      canvas.drawRRect(RRect.fromRectAndRadius(rect, const Radius.circular(Corners.xs)), ink);
    }
  }

  void _paintMarks(Canvas canvas, Size size) {
    final highlights = Path();
    final underline = Path(), dimmed = Path();
    for (final (:box, :highlight, anchor: _, :term) in locateMarks()) {
      if (highlight) {
        highlights.addRRect(RRect.fromRectAndRadius(box.inflate(1), const Radius.circular(Corners.xs)));
      } else {
        final y = math.min(box.bottom + 1, size.height - 1);
        for (var x = box.left; x < box.right; x += 7) {
          (term != null && mastered.value?.contains(term) == true ? dimmed : underline)
            ..moveTo(x, y)
            ..lineTo(math.min(x + 4, box.right), y);
        }
      }
    }
    canvas.drawPath(highlights, Paint()..color = highlightColor);
    final stroke = Paint()
      ..color = lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(underline, stroke);
    if (mastered.value != null) {
      canvas.drawPath(dimmed, stroke..color = lineColor.withValues(alpha: .38));
    }
  }

  @override
  bool shouldRepaint(_MarkdownPassagePainter old) =>
      old.boxes != boxes ||
      old.body != body ||
      old.color != color ||
      old.lineColor != lineColor ||
      old.highlightColor != highlightColor ||
      !listEquals(old.marks, marks);
}
