import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import 'canvas_card_textures.dart';

typedef _Window = ({double height, double ratio});

/// Keeps the original reader, scroll controller, and paper ink. Only dormant
/// readers opening at the top defer the layout of offscreen Markdown.
class MarkdownPaperWindow extends InheritedWidget {
  const MarkdownPaperWindow({super.key, required this.sheet, required super.child});
  final ({double height, double ratio}) sheet;

  @override
  bool updateShouldNotify(MarkdownPaperWindow oldWidget) => oldWidget.sheet != sheet;

  static Widget render(BuildContext context, GptMarkdown document) {
    final window = context.dependOnInheritedWidgetOfExactType<MarkdownPaperWindow>();
    if (window == null ||
        document.headingBuilder != null ||
        !window.sheet.ratio.isFinite ||
        !window.sheet.height.isFinite ||
        window.sheet.ratio <= 0 ||
        window.sheet.height <= 0) {
      return document;
    }
    return _PaperSegments(sheet: window.sheet, document: document, position: Scrollable.of(context).position);
  }
}

class _PaperSegments extends StatefulWidget {
  const _PaperSegments({required this.sheet, required this.document, required this.position});
  final _Window sheet;
  final GptMarkdown document;
  final ScrollPosition position;

  @override
  State<_PaperSegments> createState() => _PaperSegmentsState();
}

class _PaperSegmentsState extends State<_PaperSegments> {
  // Decide only on initial admission. A camera zoom must not swap renderer
  // or make dozens of resident readers finish laying out their whole paper.
  late final bool lazy =
      widget.position.hasPixels &&
      widget.position.pixels == 0 &&
      context.findAncestorWidgetOfExactType<CanvasCardSnapshot>()?.frozen == true;
  final _offset = ViewportOffset.zero();

  @override
  void dispose() {
    _offset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.document;
    if (!lazy) return m;
    return ShrinkWrappingViewport(
      offset: _offset,
      slivers: [
        _VisibleSliver(
          widget.sheet,
          widget.position,
          child: SliverGptMarkdown(
            m.data,
            useDollarSignsForLatex: m.useDollarSignsForLatex,
            config: GptMarkdownConfig(
              style: m.style,
              styleSheet: m.styleSheet,
              inlineLatexBuilder: m.inlineLatexBuilder,
              codeBuilder: m.codeBuilder,
              onLinkTap: m.onLinkTap,
              inlineLinkBuilder: m.inlineLinkBuilder,
              imageBuilder: m.imageBuilder,
            ),
          ),
        ),
      ],
    );
  }
}

/// The sliver reports its normal estimated scroll extent to the unbounded
/// paper, but only lays out its visible prefix. Keep visited segments and
/// extend before scrolling past them. No nested gesture or scroll position.
class _VisibleSliver extends SingleChildRenderObjectWidget {
  const _VisibleSliver(this.sheet, this.position, {required super.child});
  final _Window sheet;
  final ScrollPosition position;
  @override
  _RenderVisibleSliver createRenderObject(BuildContext context) => _RenderVisibleSliver(sheet, position);
  @override
  void updateRenderObject(BuildContext context, _RenderVisibleSliver renderObject) {
    renderObject.update(sheet, position);
  }
}

class _RenderVisibleSliver extends RenderProxySliver {
  _RenderVisibleSliver(this.sheet, this.position);
  _Window sheet;
  ScrollPosition position;
  double through = 0;

  void update(_Window next, ScrollPosition scroll) {
    if (sheet == next && position == scroll) return;
    if (attached) position.removeListener(_scroll);
    sheet = next;
    position = scroll;
    if (attached) position.addListener(_scroll);
    markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    position.addListener(_scroll);
  }

  @override
  void detach() {
    position.removeListener(_scroll);
    super.detach();
  }

  double get _bottom => (sheet.height + math.max(0, position.pixels)) * sheet.ratio;

  void _scroll() {
    if (_bottom > through) markNeedsLayout();
    // A direct jump to the estimated end needs the real final segment.
    // Drags and wheel deltas must not skip unread pages on a short estimate.
    final p = position;
    if (through.isInfinite ||
        p.isScrollingNotifier.value ||
        !p.hasContentDimensions ||
        p.pixels <= 0 ||
        p.pixels != p.maxScrollExtent) {
      return;
    }
    final target = p.pixels;
    through = double.infinity;
    markNeedsLayout();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached &&
          position == p &&
          !p.isScrollingNotifier.value &&
          p.pixels == target &&
          p.maxScrollExtent > target) {
        p.jumpTo(p.maxScrollExtent);
      }
    });
  }

  @override
  void performLayout() {
    if (_bottom > through) {
      through = _bottom + (through == 0 ? 0 : sheet.ratio * sheet.height * .5);
    }
    child!.layout(
      constraints.copyWith(
        remainingPaintExtent: through,
        remainingCacheExtent: through,
        viewportMainAxisExtent: through,
      ),
      parentUsesSize: true,
    );
    geometry = child!.geometry;
  }
}
