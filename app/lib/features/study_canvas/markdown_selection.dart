import 'anchor_graph.dart';
import 'anchor_hotspot.dart';
import 'canvas_config.dart';
import 'canvas_pointer_policy.dart';
import 'canvas_ports.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/reading_selection_menu.dart';
import '../../widgets/markdown_editing.dart' show MarkdownToolbar;
import '../plugins/selection_context.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'markdown_passage_locator.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:val_latex_flutter/val_latex_flutter.dart' hide Segment;

import 'study_document.dart';
import 'study_pdf_selection.dart';
import 'text_fingerprint.dart';

/// Native selection offsets address rendered text. Only a verified, literal
/// source match is an exact UTF-16 range the daemon may slice.
class MarkdownPassageSelection {
  const MarkdownPassageSelection(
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

class CanvasAnnotationMeasure extends SingleChildRenderObjectWidget {
  const CanvasAnnotationMeasure({super.key, required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  AnnotationMeasureBox createRenderObject(BuildContext context) => AnnotationMeasureBox(onHeight);
  @override
  void updateRenderObject(BuildContext context, AnnotationMeasureBox renderObject) => renderObject.onHeight = onHeight;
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

class SelectableMarkdownPassage extends StatefulWidget {
  const SelectableMarkdownPassage({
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
    required this.changeMark,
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
  final Iterable<StudyCard> Function(MarkdownPassageSelection) linkedAsides;
  final ValueChanged<StudyCard> reveal;
  final ValueListenable<Map?> evidence;
  final bool Function(Map) takeReveal;
  final void Function(MarkdownPassageSelection, String?) changeMark;
  final VoidCallback onPassageMissing;
  final StudyCard? Function(MarkdownPassageSelection) findNote;
  final void Function(MarkdownPassageSelection, StudyCard?) annotate;
  final ValueChanged<MarkdownPassageSelection>? aside, edit;
  @override
  State<SelectableMarkdownPassage> createState() => SelectableMarkdownPassageState();
}

class SelectableMarkdownPassageState extends State<SelectableMarkdownPassage> implements PassageView {
  final _range = SelectionListenerNotifier();
  final _area = GlobalKey<SelectionAreaState>();
  final _desktopMenu = ContextMenuController();
  final _passagePaint = GlobalKey();
  final _passageBoxes = ValueNotifier<List<Rect>>(const []);
  Timer? _clearPassage;
  String _quote = '';
  PassageRevision? _revision;
  MarkdownPassageSelection? _lastPassage;
  @override
  void initState() {
    super.initState();
    widget.evidence.addListener(_scrollToCitation);
    _attach();
    _scrollToCitation();
  }

  // Connections may paint after culling but before dispose. Stop exposing
  // a passage as soon as its element leaves the active render tree.
  @override
  void deactivate() {
    if (_doc?.passageViews[widget.card.id] == this) _doc?.passageViews.remove(widget.card.id);
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _attach();
  }

  StudyDocument? _doc;
  void _attach() {
    if (widget.isReaderSection || widget.block >= 0) return;
    _doc = widget.owner.document;
    _doc?.passageViews[widget.card.id] = this;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _doc != null && _doc == widget.owner.document) _doc!.passageMoved(widget.card);
    });
  }

  RenderBox? get _surface =>
      widget.owner.canvasScope.input.inputSurface.currentContext?.findRenderObject() as RenderBox?;
  Offset _world(Offset global) => (_surface!.globalToLocal(global) - _doc!.camera) / _doc!.zoom;
  @override
  Locator? passageAt(Offset world) {
    final root = _passagePaint.currentContext?.findRenderObject();
    if (root == null || _surface == null || _doc == null) return null;
    final runs = _fragments(root);
    final map = _locator(runs);
    var base = 0;
    double best = double.infinity;
    Locator? result;
    for (final f in runs) {
      final box = f.renderObject;
      final y = _world(box.localToGlobal(box.size.center(Offset.zero))).dy;
      final dist = (y - world.dy).abs();
      final quote = f.text.trim();
      if (dist < best && quote.isNotEmpty && quote.length <= 1000) {
        final start = base + f.text.indexOf(quote);
        final range = map.toSource((start: start, end: start + quote.length), quote);
        if (range != null) {
          best = dist;
          result = Locator.read({
            'kind': 'text',
            'card': widget.card.id,
            'quote': map.revision.text.substring(range.start, range.end),
            'start': range.start,
            'end': range.end,
          });
        }
      }
      base += f.text.length;
    }
    return result;
  }

  @override
  Rect? passageRect(Locator point) {
    final root = _passagePaint.currentContext?.findRenderObject();
    final p = point.relocate(widget.card.text);
    if (root == null || p == null || _surface == null || _doc == null) return null;
    final runs = _fragments(root);
    final range = _renderedRange(
      StudyAnchor(id: '', objectId: p.card, kind: p.kind, start: p.start, end: p.end, quote: p.quote),
      _locator(runs),
    );
    if (range == null) return null;
    final first = _rangeBoxes(range, runs).firstOrNull;
    if (first == null) return null;
    Offset pos(Offset v) => _world(first.renderObject.localToGlobal(v));
    return Rect.fromPoints(pos(first.box.topLeft), pos(first.box.bottomRight));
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
            fragments.add((renderObject: node, paragraph: node, start: offset, text: span.text!, mathSource: null));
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
        if (edge.id == part.anchor.id ||
            edge.legacy &&
                edge.source.kind == 'text' &&
                edge.source.start == part.anchor.start &&
                edge.source.quote == part.anchor.quote) {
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
        yield (box: box, highlight: mark.highlight, anchor: mark.anchor, term: mark.term, style: mark.style);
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
        if ((widget.block < 0 || markdownBlockIndex(anchor.id) == widget.block) && widget.takeReveal(evidence)) {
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
      (widget.block < 0 ? 0 : widget.card.blocks.take(widget.block).fold<int>(0, (n, b) => n + b.plainText.length + 1));

  @override
  void didUpdateWidget(SelectableMarkdownPassage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.body != widget.body ||
        oldWidget.sectionOffset != widget.sectionOffset ||
        oldWidget.sourceText != widget.sourceText) {
      _revision = null;
      _lastPassage = null;
      _quote = '';
      _passageBoxes.value = const [];
      _desktopMenu.remove();
    }
    if (oldWidget.selectable && !widget.selectable) {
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

  MarkdownPassageSelection? _current() {
    final r = _range.registered ? _range.selection.range : null;
    if (r == null || _quote.trim().isEmpty || _quote.length > 2000) return null;
    final start = math.min(r.startOffset, r.endOffset), end = math.max(r.startOffset, r.endOffset);
    final baseLocator = 'md-${widget.block + 1}-$start-$end';
    final sectionLocator = widget.sectionOffset == null ? baseLocator : 'md-s${widget.sectionOffset}-$start-$end';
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
    return _lastPassage = MarkdownPassageSelection(
      _quote,
      locator,
      widget.isReaderSection ? 'source-${map.revision.hash}' : map.revision.hash,
      exact == null ? null : TextRange(start: exact.start, end: exact.end),
      exact == null ? _quote : raw.substring(exact.start, exact.end),
      map.revision,
    );
  }

  bool get _editable => widget.owner.document?.editable(widget.card.layer) == true;

  List<Widget> _palette(MarkdownPassageSelection p, VoidCallback dismiss) {
    if (!_editable) return const [];
    final cs = Theme.of(context).colorScheme;
    final active = widget.marks.where((m) => m.style != null &&
      (m.anchor.id == p.locator || p.matches(m.anchor))).firstOrNull?.style;
    final touch = {TargetPlatform.android, TargetPlatform.iOS}.contains(Theme.of(context).platform);
    final side = touch ? 44.0 : 36.0;

    Widget button(String? style, String label, Widget icon) => IconButton(
      key: ValueKey('mark-$style'),
      tooltip: label,
      isSelected: style != null && style == active,
      style: IconButton.styleFrom(
        padding: EdgeInsets.zero,
        fixedSize: Size.square(side),
        minimumSize: Size.square(side),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: icon,
      onPressed: () {
        dismiss();
        widget.changeMark(p, style);
      },
    );

    return [
      Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (style, label) in [
          ('yellow', l10n.mdYellow), ('green', l10n.mdGreen),
          ('blue', l10n.mdBlue), ('purple', l10n.mdPurple),
        ])
          button(style, label, Container(
            width: Space.xl,
            height: Space.xl,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: style == active ? Border.all(color: cs.primary, width: 2) : null,
            ),
            alignment: Alignment.center,
            child: Icon(Icons.circle, size: 16, color: _markColors[style]),
          )),
      ]),
      Row(mainAxisSize: MainAxisSize.min, children: [
        for (final (style, label, icon) in [
          ('underline', l10n.mdFormatUnderline, Icons.format_underline),
          ('strike', l10n.mdFormatStrike, Icons.strikethrough_s),
          (null, l10n.mdFormatClear, Icons.format_clear),
        ])
          button(style, label, Icon(icon, size: 16, color: style != null && active == style ? cs.primary : null)),
      ]),
    ];
  }

  bool _openMark(Offset global) {
    final root = _passagePaint.currentContext?.findRenderObject();
    if (root is! RenderBox) return false;
    final hit = _painted.where((m) => m.style != null && m.box.contains(root.globalToLocal(global))).firstOrNull;
    if (hit == null || !_editable) return false;
    final a = hit.anchor;
    final p = MarkdownPassageSelection(
      a.quote,
      a.id,
      a.fingerprint,
      a.end > a.start ? TextRange(start: a.start, end: a.end) : null,
      a.quote,
      PassageRevision(widget.card.text),
    );
    _desktopMenu.show(
      context: context,
      contextMenuBuilder: (_) => TapRegion(
        onTapOutside: (_) => _desktopMenu.remove(),
        child: MarkdownToolbar(
          anchors: TextSelectionToolbarAnchors(primaryAnchor: global),
          tools: [
            ..._palette(p, _desktopMenu.remove),
            IconButton(
              tooltip: l10n.studyAddAnnotation,
              icon: const Icon(Icons.add_comment_outlined, size: 16),
              onPressed: () {
                _desktopMenu.remove();
                widget.annotate(p, widget.findNote(p));
              },
            ),
          ],
        ),
      ),
    );
    return true;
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
        if (p != null && _editable)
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
        if (p != null && _editable && widget.edit != null)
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
      ], markdownTools: p == null || widget.block >= 0 ? const [] : _palette(p, dismiss)),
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
        if (widget.selectable && _quote.isEmpty && _openMark(event.position)) return;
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
        contextMenuBuilder: (_, region) =>
            widget.selectable ? _menu(region, region.contextMenuAnchors) : const SizedBox.shrink(),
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
                markOpacity: dark ? .20 : .25,
                highlightColor: dark ? const Color(0x45CA9238) : const Color(0x59FFD76A),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
    if (!widget.selectable || widget.marks.isEmpty) return passage;
    return AnchorHotspot(owner: widget.owner, hit: _hit, child: passage);
  }
}

const _markColors = {
  'yellow': Color(0xffffcb22),
  'green': Color(0xff35c585),
  'blue': Color(0xff4299fe),
  'purple': Color(0xffb678f8),
};
typedef _MarkRegion = ({Rect box, bool highlight, StudyAnchor anchor, String? term, String? style});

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
    required this.markOpacity,
  }) : super(repaint: marks.isEmpty ? boxes : Listenable.merge([boxes, mastered]));

  final ValueListenable<Set<String>?> mastered;

  final ValueListenable<List<Rect>> boxes;
  final Color color, lineColor, highlightColor;
  final double markOpacity;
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
    for (final (:box, :highlight, anchor: _, :term, :style) in locateMarks()) {
      if (style != null) {
        if (_markColors[style] case final color?) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(box, const Radius.circular(Corners.xs)),
            Paint()..color = color.withValues(alpha: markOpacity),
          );
        } else {
          final y = style == 'strike' ? box.center.dy : box.bottom;
          canvas.drawLine(
            Offset(box.left, y),
            Offset(box.right, y),
            Paint()
              ..color = lineColor
              ..strokeWidth = 1.5,
          );
        }
        continue;
      }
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
      old.markOpacity != markOpacity ||
      !listEquals(old.marks, marks);
}
