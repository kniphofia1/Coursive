import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../core/models.dart' hide Source;
import '../../l10n/l10n.dart';
import '../player/lecture_player.dart';
import '../player/pdf_dock.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_canvas_papers.dart';
import 'study_document.dart';
import 'study_pdf_column.dart';

class CanvasPDFBody extends StatefulWidget {
  const CanvasPDFBody({super.key, required this.owner, required this.card});
  final CanvasScope owner;
  final StudyCard card;
  @override
  State<CanvasPDFBody> createState() => _PDFBodyState();
}

class _PDFBodyState extends State<CanvasPDFBody> {
  bool busy = false;
  String? error;
  String? _preview;

  @override
  void initState() {
    super.initState();
    if (widget.card.path.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(page(widget.card.page, previewOnly: true));
      });
    }
  }

  Future<void> page(int number, {bool previewOnly = false}) async {
    if (busy || number < 1 || number > widget.card.pageCount) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final out = await widget.owner.edits.loadPDFPage(widget.card, number);
      if (!mounted) return;
      _preview = out['file'] as String;
      if (previewOnly) return;
      final d = widget.owner.document!;
      d.checkpoint();
      widget.card
        ..pageAspect = (out['width'] as num) / (out['height'] as num)
        ..page = number
        ..path = '${out['file']}'
        ..text = '${out['text']}'
        ..textBoxes = (out['boxes'] as List? ?? []).cast<Map>();
      d.changed();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: Image(
                  image: ResizeImage(
                    NetworkImage(widget.owner.widget.api.fileUrl(_preview ?? card.path)),
                    width: 1500,
                    height: 1500,
                    policy: ResizeImagePolicy.fit,
                  ),
                  fit: BoxFit.contain,
                  errorBuilder: (_, e, s) => Center(
                    child: TextButton(onPressed: () => page(card.page), child: const Text('重载此页')),
                  ),
                ),
              ),
              if (!busy && widget.owner.tools.activeTool == StudyTool.select && card.pageAspect > 0)
                Positioned.fill(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: card.pageAspect,
                      child: widget.owner.reader.pdfTextLayer(card, card.page),
                    ),
                  ),
                ),
              if (busy) const Center(child: CircularProgressIndicator()),
            ],
          ),
        ),
        if (error != null) Text(error!, maxLines: 2, style: const TextStyle(fontSize: 11, color: Colors.red)),
        SizedBox(
          height: 36,
          child: Row(
            children: [
              IconButton(
                tooltip: '上一页',
                style: canvasToolFeedback(context),
                onPressed: busy || card.page <= 1 ? null : () => page(card.page - 1),
                icon: const Icon(Icons.chevron_left, size: 18),
              ),
              Text('${card.page} / ${card.pageCount}', style: const TextStyle(fontSize: 12)),
              IconButton(
                tooltip: '下一页',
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
      return await lease.document;
    } catch (_) {
      await lease.release();
      rethrow;
    }
  }

  void _eraseLegacy(int page, List<Offset> trail, Size size, double radius, String mode) {
    widget.owner.document!.erasePDFInk(
      widget.card,
      page,
      _doc!.sizes[page - 1].aspectRatio,
      trail,
      size,
      radius,
      mode,
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DockPDF>(
    future: opening,
    builder: (context, s) {
      if (s.hasError) {
        return Center(
          child: TextButton(
            onPressed: () => setState(() => opening = _open()),
            child: Text('${s.error}\n${l10n.commonRetry}'),
          ),
        );
      }
      if (!s.hasData) return const Center(child: CircularProgressIndicator());
      _doc = s.data!;
      _scheduleFollow();
      final reading = widget.owner.reader.focusedMaterial?.id == widget.card.id;
      final zoom = reading ? 1.0 : widget.owner.document!.zoom * widget.card.contentScale;
      return ValueListenableBuilder<bool>(
        valueListenable: widget.owner.input.pinching,
        builder: (_, pinching, _) => PDFDock(
          key: reader,
          freezeScroll: pinching,
          textLayer: widget.owner.tools.activeTool == StudyTool.select && !widget.owner.transfer.snapshotting
              ? (page) => widget.owner.reader.pdfTextLayer(widget.card, page, root: widget.root, pdf: s.data)
              : null,
          brush: widget.owner.tools.brush,
          penButtons: widget.owner.input.penButtons,
          onPenDown: reading ? null : widget.owner.input.preemptTouch,
          embedded: !reading,
          shapeAssist: widget.owner.tools.presets[widget.owner.tools.presetIndex].shapeAssist,
          pressureThreshold: widget.owner.input.pressureEraser ? widget.owner.input.pressureThreshold : null,
          canvasZoom: zoom,
          pdf: s.data!,
          horizontal: widget.card.pdfPaged || (reading && widget.root != null),
          firstPage: widget.card.page,
          singlePage: reading || widget.root == null ? null : widget.card.page,
          allowMouseInk: widget.owner.viewport.inking || widget.owner.tools.activeTool == StudyTool.eraser,
          erasing: widget.owner.tools.activeTool == StudyTool.eraser,
          inkColor: Color(widget.owner.tools.penColor).withValues(alpha: widget.owner.tools.brush.opacity),
          penWidth: widget.owner.tools.penWidth,
          squareTip: widget.owner.tools.brush.squareTip,
          marker: widget.owner.tools.brush.family == 'highlighter',
          eraseMode: widget.owner.tools.eraserMode,
          eraseRadius: widget.owner.tools.eraserSize / zoom,
          onTool: (eraser) => widget.owner.tools.chooseTool(eraser ? StudyTool.eraser : StudyTool.pen),
          onEraseLegacy: _eraseLegacy,
          onPage: (page) {
            if (widget.root != null || widget.card.page == page) return;
            widget.card.page = page;
            widget.owner.document!.changed();
          },
          legacyInk: (page, size) {
            final card = widget.card, doc = widget.owner.document!;
            final strokes = doc
                .inkOnCard(card.id)
                .where((s) => doc.visible(s.layer) && (s.page == page || (s.page == 0 && card.page == page)))
                .toList();
            if (strokes.isEmpty) return null;
            return _LegacyPageInk(
              studyOriginalPaper(card, size.aspectRatio),
              strokes,
              card.rect.center,
              card.rotation + card.quarterTurns * math.pi / 2,
            );
          },
        ),
      );
    },
  );
}

class _LegacyPageInk extends CustomPainter {
  const _LegacyPageInk(this.paper, this.strokes, this.center, this.angle);
  final Offset center;
  final double angle;
  final Rect paper;
  final List<StudyStroke> strokes;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / paper.width, size.height / paper.height);
    canvas.translate(center.dx - paper.left, center.dy - paper.top);
    canvas.rotate(-angle);
    canvas.translate(-center.dx, -center.dy);
    for (final stroke in strokes) {
      stroke.paint(canvas);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LegacyPageInk old) =>
      paper != old.paper || center != old.center || angle != old.angle || !listEquals(strokes, old.strokes);
}
