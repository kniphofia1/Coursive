import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/models.dart' hide Source;
import '../../../l10n/l10n.dart';
import '../../../widgets/ui_fabric/fabric_chrome.dart';
import '../../player/lecture_player.dart';
import '../../player/pdf_dock.dart';
import '../../player/pdf_notice.dart';
import '../model/canvas_pointer_policy.dart';
import '../model/study_document.dart';
import '../readers/study_paper_reader.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'reader_ink.dart';

Widget pdfPreviewLayer(CanvasScope owner, StudyCard card) => ListenableBuilder(
  listenable: owner.tools.revision,
  builder: (_, _) {
    final text = owner.tools.activeTool == StudyTool.select
        ? owner.reader.pdfTextLayer(card, math.max(1, card.page))
        : const SizedBox.expand();
    return owner.reader.focusedMaterial == card ? ReaderInk(owner, card, space: InkSpace.pdf, child: text) : text;
  },
);

class CanvasPDFBody extends StatefulWidget {
  const CanvasPDFBody({super.key, required this.owner, required this.card});
  final CanvasScope owner;
  final StudyCard card;
  @override
  State<CanvasPDFBody> createState() => _PDFBodyState();
}

class _PDFBodyState extends State<CanvasPDFBody> {
  bool busy = false;
  int? failedPage;
  ({int page, String file})? _preview;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  // Undo and jumps change the card in place.
  @override
  void didUpdateWidget(CanvasPDFBody old) {
    super.didUpdateWidget(old);
    _loadPreview();
  }

  void _loadPreview() {
    final card = widget.card;
    if (busy || card.path.isNotEmpty || _preview?.page == card.page || failedPage == card.page) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(page(widget.card.page, previewOnly: true));
    });
  }

  Future<void> page(int number, {bool previewOnly = false}) async {
    if (busy || number < 1 || number > widget.card.pageCount) return;
    setState(() {
      busy = true;
      failedPage = null;
    });
    try {
      final out = await widget.owner.edits.loadPDFPage(widget.card, number);
      if (!mounted) return;
      _preview = (page: number, file: out['file'] as String);
      if (previewOnly) return;
      final d = widget.owner.document!;
      d.checkpoint();
      widget.card
        ..page = number
        ..showPage(out as Map);
      d.changed();
    } catch (_) {
      if (mounted) setState(() => failedPage = number);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final file = card.path.isNotEmpty
        ? card.path
        : _preview?.page == card.page
        ? _preview!.file
        : null;
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              const Positioned.fill(child: ColoredBox(color: Colors.white)),
              if (failedPage == null && file != null)
                Positioned.fill(
                  child: Image(
                    image: ResizeImage(
                      NetworkImage(widget.owner.widget.api.fileUrl(file)),
                      width: 1500,
                      height: 1500,
                      policy: ResizeImagePolicy.fit,
                    ),
                    fit: BoxFit.contain,
                    errorBuilder: (_, e, s) => Center(
                      child: PdfNotice(l10n.canvasPdfPageFailed, () => page(card.page), label: l10n.canvasPdfReload),
                    ),
                  ),
                ),
              if (failedPage case final number?)
                Center(child: PdfNotice(l10n.canvasPdfPageFailed, () => page(number), label: l10n.canvasPdfReload)),
              if (!busy && failedPage == null && card.pageAspect > 0)
                Positioned.fill(
                  child: Center(
                    child: AspectRatio(aspectRatio: card.pageAspect, child: pdfPreviewLayer(widget.owner, card)),
                  ),
                ),
              if (busy) const Center(child: CircularProgressIndicator()),
            ],
          ),
        ),
        SizedBox(
          height: InkSurface.previewFooterHeight,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: l10n.pdfCardPrevious,
                style: canvasToolFeedback(context),
                onPressed: busy || card.page <= 1 ? null : () => page(card.page - 1),
                icon: const Icon(Icons.chevron_left, size: 18),
              ),
              Text('${card.page} / ${card.pageCount}', style: fabricFigures(Theme.of(context).textTheme.labelMedium!)),
              IconButton(
                tooltip: l10n.pdfCardNext,
                style: canvasToolFeedback(context),
                onPressed: busy || card.page >= card.pageCount ? null : () => page(card.page + 1),
                icon: const Icon(Icons.chevron_right, size: 18),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One page of an expanded document. Its picture is this device's cache, so a
/// missing one is drawn again from the original. The card itself is unchanged.
class CanvasPageImage extends StatefulWidget {
  const CanvasPageImage({super.key, required this.owner, required this.card});
  final CanvasScope owner;
  final StudyCard card;
  @override
  State<CanvasPageImage> createState() => _CanvasPageImageState();
}

class _CanvasPageImageState extends State<CanvasPageImage> {
  late String _file = widget.card.path;
  int _attempt = 0;
  bool _drawing = false, _failed = false;

  Future<void> _draw() async {
    if (_drawing || !mounted) return;
    setState(() {
      _drawing = true;
      _failed = false;
    });
    try {
      final page = await widget.owner.edits.loadPDFPage(widget.card, math.max(1, widget.card.page)) as Map;
      _file = page['file'] as String;
      _attempt++;
    } catch (_) {
      _failed = true;
    } finally {
      _drawing = false;
      if (mounted) setState(() {});
    }
  }

  Widget _missing() {
    if (_failed || _attempt > 0) {
      return Center(child: PdfNotice(l10n.canvasPdfPageFailed, _draw, label: l10n.canvasPdfReload));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_draw()));
    return const Center(child: CircularProgressIndicator());
  }

  @override
  Widget build(BuildContext context) {
    if (_drawing) return const Center(child: CircularProgressIndicator());
    if (_failed || _file.isEmpty) return _missing();
    return Image(
      key: ValueKey(_attempt),
      image: ResizeImage(
        NetworkImage(widget.owner.widget.api.fileUrl(_file)),
        width: 1500,
        height: 1500,
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      errorBuilder: (_, e, s) => _missing(),
    );
  }
}

/// The local screenshot deck uses one page per timestamped slide, in order.
int? studySlidePage(String path, List<Slide> slides, int pages, int ms) {
  if (!path.endsWith('_课件截图版.pdf') || pages != slides.length || slides.isEmpty) return null;
  final directory = slides.first.path.split('/slides/');
  if (directory.length != 2 || !path.startsWith('${directory.first}/courseware/')) return null;
  int selected = 1;
  for (var i = 0; i < slides.length; i++) {
    final s = slides[i];
    if (s.idx != i + 1 || !s.path.startsWith('${directory.first}/slides/')) return null;
    if (s.tSec * 1000 <= ms) selected = i + 1;
  }
  return selected;
}

/// A paper viewport inside a canvas card. Its parent owns the frame and title bar.
class CanvasPdf extends StatefulWidget {
  const CanvasPdf({super.key, required this.owner, required this.card, this.root});
  final StudyCard? root;
  final CanvasScope owner;
  final StudyCard card;
  @override
  State<CanvasPdf> createState() => CanvasPdfState();
}

class CanvasPdfState extends CanvasPdfBase<CanvasPdf> {
  @override
  final reader = GlobalKey<PDFDockState>();
  LecturePlayer? _linked;
  int? _pendingMs;
  bool _scheduled = false;
  void _scheduleFollow() {
    if (_pendingMs == null || _scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || _pendingMs == null) return;
      final player = _linked;
      final reader = this.reader.currentState;
      if (player == null || reader == null || player.slides.isEmpty || _doc == null) return;
      final ms = _pendingMs!;
      _pendingMs = null;
      final card = widget.card;
      if (!player.prefs.slideFollow || widget.root != null || card.collapsed || reader.writing) return;
      final page = studySlidePage(card.originalPath, player.slides, _doc!.sizes.length, ms);
      if (page != null) reader.jumpToPage(page);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _seek() {
    _pendingMs = _linked?.positionMs;
    _scheduleFollow();
  }

  void _bind() {
    final next = widget.root == null && widget.card.originalPath.endsWith('_课件截图版.pdf')
        ? widget.owner.widget.player
        : null;
    if (identical(next, _linked)) return;
    _linked?.seekEvents.removeListener(_seek);
    _linked?.removeListener(_scheduleFollow);
    _linked = next;
    next?.seekEvents.addListener(_seek);
    next?.addListener(_scheduleFollow);
    _seek();
  }

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(CanvasPdf oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind();
    final document = widget.owner.document;
    if (document != null) {
      _doc?.bindCanvas(document, (widget.root ?? widget.card).id);
    }
  }

  @override
  void dispose() {
    _linked?.seekEvents.removeListener(_seek);
    _linked?.removeListener(_scheduleFollow);
    unawaited(_lease?.release());
    super.dispose();
  }

  @override
  StudyCard get card => widget.card;
  @override
  StudyCard? get root => widget.root;
  @override
  late Future<DockPDF> opening = _open();
  DockPDF? _doc;
  @override
  Future<bool> flush() async => await reader.currentState?.flush() ?? true;

  StudyPaperLease? _lease;
  Future<DockPDF> _open() async {
    final lease = widget.owner.edits.acquirePaper(widget.root ?? widget.card);
    _lease = lease;
    try {
      final pdf = await lease.document;
      if (mounted && widget.owner.document != null) {
        pdf.bindCanvas(widget.owner.document!, (widget.root ?? widget.card).id);
      }
      return pdf;
    } catch (_) {
      await lease.release();
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DockPDF>(
    future: opening,
    builder: (context, s) {
      if (s.hasError) {
        return Center(child: PdfNotice(l10n.canvasPdfOpenFailed, () => setState(() => opening = _open())));
      }
      if (!s.hasData) return const Center(child: CircularProgressIndicator());
      _doc = s.data!;
      _scheduleFollow();
      final reading = widget.owner.reader.focusedMaterial?.id == widget.card.id;
      return ListenableBuilder(
        listenable: widget.owner.tools.revision,
        builder: (_, _) => PDFDock(
          key: reader,
          textLayer: widget.owner.tools.activeTool == StudyTool.select && !widget.owner.transfer.snapshotting
              ? (page) => widget.owner.reader.pdfTextLayer(widget.card, page, root: widget.root, pdf: s.data)
              : null,
          brush: widget.owner.tools.brush,
          penButtons: widget.owner.input.penButtons,
          onPenDown: reading ? null : widget.owner.input.preemptTouch,
          embedded: !reading,
          shapeAssist: widget.owner.tools.presets[widget.owner.tools.presetIndex].shapeAssist,
          pressureThreshold: widget.owner.input.pressureEraser ? widget.owner.input.pressureThreshold : null,
          pdf: s.data!,
          horizontal: widget.card.pdfPaged || (reading && widget.root != null),
          firstPage: widget.card.page,
          singlePage: reading || widget.root == null ? null : widget.card.page,
          allowMouseInk: CanvasPointerPolicy(widget.owner.tools.activeTool).draws,
          erasing: widget.owner.tools.activeTool == StudyTool.eraser,
          inkColor: Color(widget.owner.tools.penColor).withValues(alpha: widget.owner.tools.brush.opacity),
          penWidth: widget.owner.tools.penWidth / (reading ? 1.0 : widget.card.contentScale),
          squareTip: widget.owner.tools.brush.squareTip,
          marker: widget.owner.tools.brush.family == 'highlighter',
          eraseMode: widget.owner.tools.eraserMode,
          eraseRadius: widget.owner.tools.eraserSize,
          onPage: (page) {
            if (widget.root != null || widget.card.page == page) return;
            widget.card.page = page;
            widget.card.pageAspect = s.data!.sizes[page - 1].aspectRatio;
            widget.owner.document!.changed();
          },
        ),
      );
    },
  );
}

mixin StudyPaperFocus on MaterialReaderBase {
  Widget get readerDockGap => ListenableBuilder(
    listenable: canvasScope.bars.revision,
    builder: (_, _) => SizedBox(height: canvasScope.tools.penPlacement.edge == StudyDockEdge.top ? kToolbarHeight : 0),
  );

  @override
  Widget paperReader(StudyDocument d, StudyCard card, Widget body) {
    final paged = card.type == 'pdfdoc';
    final native = card.nativePdf && inlinePDF;
    final page = paged ? math.max(1, card.page) : 1;
    final count = paged ? math.max(page, card.pageCount) : 1;

    Future<Map> read(int number) async {
      if (!paged) return {'text': card.text};
      return await canvasScope.edits.loadPDFPage(card, number) as Map;
    }

    bool active() => mounted && document == d && d.cards.contains(card) && focusedMaterial?.id == card.id;

    return StudyPaperReader(
      toolbarGap: readerDockGap,
      key: ValueKey('study-paper-reader/${card.id}'),
      body: body,
      page: page,
      count: count,
      read: (number) async => (await read(number))['text'] as String? ?? '',
      navigation: (query, first) async {
        if (native) {
          final state = pdfBodies[card.id]?.currentState;
          if (state == null) throw FormatException(l10n.pdfDockChanged);
          return (await state.opening).navigation(query, first);
        }
        if (query.isEmpty) return {'items': <dynamic>[], 'next': 0};
        final text = (await read(first))['text'] as String? ?? '';
        final match = RegExp(RegExp.escape(query), caseSensitive: false).firstMatch(text);
        return {
          'items': [
            if (match != null)
              {
                'page': first,
                'title': text.substring(math.max(0, match.start - 36), math.min(text.length, match.end + 60)),
              },
          ],
          'next': first < count ? first + 1 : 0,
        };
      },
      jump: (number) async {
        if (!active() || !paged) return;
        if (native) {
          final dock = pdfBodies[card.id]?.currentState?.reader.currentState;
          if (dock == null || !dock.jumpToPage(number)) {
            throw FormatException(l10n.pdfDockChanged);
          }
        } else {
          final data = await read(number);
          if (!active() || card.page != page) return;
          card.showPage(data);
        }
        if (card.page != number) {
          card.page = number;
          d.changed();
        }
      },
      useSelection: (number, range, quote, ask) async {
        if (quote.length > 1500) {
          throw FormatException(l10n.studyPaperExcerptLimit);
        }
        final actualPage = paged ? number : math.max(1, card.page);
        final query = <String, dynamic>{
          'objects': [card.id],
          'object_pages': {card.id: actualPage},
          'include_video': false,
          'selection': {'object_id': card.id, 'start': range.start, 'end': range.end},
        };
        final anchors = await canvasScope.edits.selectionSources(query);
        final a = anchors.singleOrNull;
        if (!active() ||
            (paged && card.page != number) ||
            !d.editable(card.layer) ||
            a == null ||
            a.objectId != card.id ||
            a.kind != 'pdf' ||
            a.page != actualPage ||
            a.start != range.start ||
            a.end != range.end ||
            a.quote != quote) {
          throw FormatException(l10n.studySelectionChanged);
        }
        if (ask) {
          await canvasScope.drawer.startConversation(beside: card, passageAnchor: a, sourceQuery: query);
          return;
        }
        if (!d.canAddObjects()) throw FormatException(l10n.studyCardLimit);
        d.checkpoint();
        d.cards.add(
          StudyCard(
            id: studyId(),
            type: 'text',
            layer: card.layer,
            rect: canvasScope.drawer.placeNear(card.visualBounds, const Size(360, 200)),
            title: l10n.studyExcerpt,
            text: quote,
            sources: [a],
          ),
        );
        d.changed();
      },
    );
  }
}
