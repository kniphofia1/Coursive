import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import '../study_canvas/canvas_tool_widgets.dart';
import 'pdf_notice.dart';
import '../study_canvas/study_document.dart' show StudyStroke;

import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as path;

import '../../l10n/l10n.dart';
import '../study_canvas/canvas_pointer_policy.dart';
import '../study_canvas/study_brush.dart';
import 'dock_document.dart';
import 'dock_sheet.dart';
export 'dock_document.dart' show DockPDF, PageStrokeIndex;
export '../study_canvas/study_document.dart' show StudyStroke, InkPoint;

class PDFDock extends StatefulWidget {
  const PDFDock({
    super.key,
    required this.pdf,
    this.onClose,
    this.textLayer,
    this.allowMouseInk = true,
    this.embedded = false,
    this.freezeScroll = false,
    this.shapeAssist = false,
    this.pressureThreshold,
    this.brush,
    this.penButtons = true,
    this.onPenDown,
    this.erasing = false,
    this.inkColor = const Color(StudyStroke.defaultColor),
    this.penWidth,
    this.squareTip = false,
    this.marker = false,
    this.eraseMode = "stroke",
    this.eraseRadius = 12,
    this.horizontal = false,
    this.firstPage = 1,
    this.onPage,
    this.onTool,
    this.singlePage,
  });
  final DockPDF pdf;
  final VoidCallback? onClose;
  final bool freezeScroll, shapeAssist, embedded;
  final double? pressureThreshold;
  final StudyBrush? brush;
  final bool penButtons;
  final VoidCallback? onPenDown;
  final bool horizontal, erasing, allowMouseInk, squareTip, marker;
  final Color inkColor;
  final double? penWidth;
  final String eraseMode;
  final double eraseRadius;
  final int firstPage;
  final int? singlePage;
  final ValueChanged<int>? onPage;
  final ValueChanged<bool>? onTool;
  final Widget Function(int page)? textLayer;
  @override
  State<PDFDock> createState() => PDFDockState();
}

class PDFDockState extends State<PDFDock> with WidgetsBindingObserver {
  DockPDF get pdf => widget.pdf;
  Future<bool>? _saving;
  Timer? _saveTimer;
  bool _disposing = false;
  String? _error;
  bool _mousePen = true, _localErase = false;
  late final PageController _pages = PageController(
    initialPage: (widget.firstPage - 1).clamp(0, pdf.sizes.length - 1),
  );
  late int _page = _pages.initialPage;
  final _vertical = ScrollController();
  final _sheets = <PDFSheetState>{};
  final _crossings = <StudyStroke>[];
  PDFSheetState? get _writer => _sheets.where((s) => s.pointer != null).firstOrNull;
  bool get writing => _writer != null;
  bool cancelShapePreview() => _writer?.cancelShapePreview() ?? false;
  void cancelInk(int pointer) {
    final sheet = _writer;
    if (sheet?.pointer == pointer) {
      sheet!.finishPointer();
      if (_crossings.isNotEmpty) setState(_crossings.clear);
    }
  }

  bool get _mouseInk => widget.erasing || _localErase || (widget.allowMouseInk && _mousePen);

  // A pen can roll back a touch scroll between frames. jumpTo has updated
  // the scroll position, but the sheet may still carry the old paint offset.
  // Use its offset within the document for both hit testing and the stroke.
  Matrix4? _screenToSheet(RenderBox box) {
    final view = RenderAbstractViewport.maybeOf(box);
    if (widget.singlePage != null || view is! RenderViewport) {
      return Matrix4.tryInvert(box.getTransformTo(null));
    }
    final sheet = box.getTransformTo(view);
    final leading = view.getOffsetToReveal(box, 0).offset - view.offset.pixels;
    final vertical = view.axis == Axis.vertical;
    final extent = vertical ? view.size.height - box.size.height : view.size.width - box.size.width;
    final start = axisDirectionIsReversed(view.axisDirection) ? extent - leading : leading;
    sheet.setEntry(vertical ? 1 : 0, 3, start);
    return Matrix4.tryInvert(view.getTransformTo(null)..multiply(sheet));
  }

  // Scrollable temporarily ignores its descendants during an active drag.
  // Resolve the page above that boundary so a pen can always take over.
  void _down(PointerDownEvent e) {
    if (writing) return;
    if (!CanvasPointerPolicy.inkContact(e, _mouseInk)) return;
    _crossings.clear();
    widget.onPenDown?.call();
    for (final sheet in _sheets) {
      final box = sheet.context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final toSheet = _screenToSheet(box);
      if (toSheet == null) continue;
      final local = MatrixUtils.transformPoint(toSheet, e.position);
      if (!box.size.contains(local)) continue;
      sheet.startPointer(e, box.size, toSheet);
      return;
    }
  }

  void _move(PointerMoveEvent e) {
    final current = _writer;
    if (current == null || current.pointer != e.pointer) return;
    final stroke = current.active;
    if (stroke != null && current.canCrossPage) {
      for (final page in _sheets) {
        if (page == current) continue;
        final box = page.context.findRenderObject() as RenderBox?;
        if (box == null || !box.attached || !box.hasSize) continue;
        final transform = _screenToSheet(box);
        if (transform == null || !box.size.contains(MatrixUtils.transformPoint(transform, e.position))) {
          continue;
        }
        current.crossPage(e);
        page.startPointer(
          PointerDownEvent(
            pointer: e.pointer,
            kind: e.kind,
            position: e.position - e.delta,
            pressure: e.pressure,
            pressureMin: e.pressureMin,
            pressureMax: e.pressureMax,
            tilt: e.tilt,
            buttons: e.buttons,
          ),
          box.size,
          transform,
          gesture: stroke.gesture,
        );
        page.movePointer(e);
        return;
      }
    }
    current.movePointer(e);
  }

  Widget _inkSurface(Widget child) {
    final devices = CanvasPointerPolicy.inkDevices(_mouseInk);
    if (devices.isEmpty) return child;
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        EagerGestureRecognizer: GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
          () => EagerGestureRecognizer(supportedDevices: devices),
          (r) => r.supportedDevices = devices,
        ),
      },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _down,
        onPointerMove: _move,
        onPointerUp: (e) => _writer?.commitPointer(e),
        onPointerCancel: (e) => cancelInk(e.pointer),
        child: child,
      ),
    );
  }

  static const _pagePadding = EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs);
  double _pageExtent(int index, double width) =>
      math.max(1, width - _pagePadding.horizontal) / (pdf.sizes[index].aspectRatio * (1 + pdf.margin / 100)) +
      _pagePadding.vertical;

  void _reportPage(int index) {
    if (index == _page) return;
    setState(() => _page = index);
    widget.onPage?.call(index + 1);
  }

  bool _pageUpdateQueued = false;
  bool _scrollStopped(ScrollEndNotification event) {
    if (event.depth != 0 || _pageUpdateQueued) return false;
    _pageUpdateQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageUpdateQueued = false;
      if (!mounted || widget.horizontal || !_vertical.hasClients) return;
      final pos = _vertical.position;
      final box = pos.context.storageContext.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      // The reading line is near the top, even when two pages fit on screen.
      var offset = pos.pixels + math.min(40.0, pos.viewportDimension / 4);
      var index = 0;
      while (index < pdf.sizes.length - 1 && offset >= _pageExtent(index, box.size.width)) {
        offset -= _pageExtent(index++, box.size.width);
      }
      _reportPage(index);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
    return false;
  }

  bool jumpToPage(int number) {
    if (widget.singlePage != null || number < 1 || number > pdf.sizes.length || writing) {
      return false;
    }
    if (widget.horizontal) {
      if (!_pages.hasClients) return false;
      _pages.jumpToPage(number - 1);
    } else {
      if (!_vertical.hasClients) return false;
      final width = _vertical.position.context.storageContext.findRenderObject() as RenderBox?;
      if (width == null || !width.hasSize) return false;
      double offset = 0;
      for (var i = 0; i < number - 1; i++) {
        offset += _pageExtent(i, width.size.width);
      }
      // The lazy list's scroll extent estimate can be low for mixed page sizes.
      _vertical.jumpTo(offset);
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (!widget.horizontal && widget.firstPage > 1) {
      _restorePage(widget.firstPage);
    }
  }

  void _restorePage(int number) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) jumpToPage(number);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _saveTimer != null) {
      unawaited(flush());
    }
  }

  @override
  void dispose() {
    _disposing = true;
    WidgetsBinding.instance.removeObserver(this);
    if (_saveTimer != null) unawaited(flush());
    _vertical.dispose();
    _pages.dispose();
    super.dispose();
  }

  Widget _sheet(int i) => PDFSheet(
    key: ValueKey((pdf, i)),
    sheets: _sheets,
    crossings: _crossings,
    pdf: pdf,
    number: i + 1,
    inkColor: widget.inkColor,
    penWidth: widget.penWidth,
    squareTip: widget.squareTip,
    marker: widget.marker,
    shapeAssist: widget.shapeAssist,
    pressureThreshold: widget.pressureThreshold,
    brush: widget.brush,
    penButtons: widget.penButtons,
    erasing: widget.erasing || _localErase,
    eraseMode: widget.eraseMode,
    eraseRadius: widget.eraseRadius,
    textLayer: widget.freezeScroll || _mouseInk ? null : widget.textLayer?.call(i + 1),
    onChanged: _changed,
  );

  @override
  void didUpdateWidget(covariant PDFDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.horizontal != widget.horizontal) _restorePage(_page + 1);
    if (!identical(oldWidget.pdf, pdf)) {
      _crossings.clear();
      _saveTimer?.cancel();
      _saveTimer = null;
      if (_saving == null && oldWidget.pdf.dirty) {
        unawaited(_drain(oldWidget.pdf));
      }
      _saving = null;
      _error = null;
    }
  }

  Future<bool> flush() {
    _saveTimer?.cancel();
    _saveTimer = null;
    final model = pdf;
    return _saving ??= _drain(model).whenComplete(() {
      if (mounted && !_disposing && identical(model, pdf)) _saving = null;
    });
  }

  Future<bool> _drain(DockPDF model) async {
    try {
      while (model.dirty) {
        await model.save();
      }
      if (mounted && !_disposing && identical(model, pdf)) _error = null;
      return true;
    } catch (e) {
      if (mounted && !_disposing && identical(model, pdf)) {
        _error = e is StateError && e.message == l10n.pdfDockChanged
            ? l10n.pdfDockChanged
            : l10n.canvasPdfSaveFailed;
      }
      return false;
    } finally {
      if (mounted && !_disposing && identical(model, pdf)) setState(() {});
    }
  }

  void _changed({bool erased = false}) {
    setState(() {});
    // Start the deadline on the first edit so continuous writing still saves.
    _saveTimer ??= Timer(Duration(milliseconds: erased ? 220 : 650), () => unawaited(flush()));
  }

  @override
  Widget build(BuildContext context) {
    if (widget.singlePage case final int page) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _inkSurface(Center(child: _sheet(page - 1))),
          if (_error case final error?) Align(alignment: Alignment.topCenter, child: PdfNotice(error, flush)),
        ],
      );
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final status = pdf.dirty
        ? l10n.pdfDockSaving
        : pdf.revision.isEmpty
        ? l10n.pdfDockHint
        : l10n.pdfDockSaved;
    final figures = fabricFigures(theme.textTheme.labelMedium!);
    final pageCount = Text('${_page + 1} / ${pdf.sizes.length}', style: figures);
    final erasing = widget.erasing || _localErase;
    ButtonStyle tool({bool selected = false}) =>
        canvasToolFeedback(context, color: selected ? cs.onSecondaryContainer : cs.onSurface).merge(
          IconButton.styleFrom(
            backgroundColor: selected ? cs.secondaryContainer : Colors.transparent,
            minimumSize: const Size.square(44),
            visualDensity: VisualDensity.standard,
            iconSize: 18,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        );
    return Material(
      color: cs.surfaceContainerLow,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs),
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!widget.embedded)
                          Tooltip(
                            message: pdf.output,
                            child: Text(
                              '${path.basenameWithoutExtension(pdf.output).replaceFirst(RegExp('${RegExp.escape(l10n.pdfDockSuffix)}\$'), '')}.pdf',
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        Tooltip(
                          message: status,
                          child: Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (!widget.horizontal) ...[pageCount, const SizedBox(width: Space.sm)],
                IconButton(
                  tooltip: l10n.pdfDockPen,
                  isSelected: _mousePen && !erasing,
                  style: tool(selected: _mousePen && !erasing),
                  onPressed: () {
                    if (widget.erasing || _localErase) {
                      setState(() {
                        _localErase = false;
                        _mousePen = true;
                      });
                      widget.onTool?.call(false);
                    } else {
                      setState(() => _mousePen = !_mousePen);
                    }
                  },
                  icon: const Icon(Icons.edit_outlined),
                ),
                IconButton(
                  tooltip: l10n.pdfCardEraser,
                  icon: const Icon(Icons.auto_fix_normal),
                  isSelected: erasing,
                  style: tool(selected: erasing),
                  onPressed: () {
                    final next = !(widget.erasing || _localErase);
                    if (widget.onTool != null) {
                      widget.onTool!(next);
                    } else {
                      setState(() => _localErase = next);
                    }
                  },
                ),
                if (!widget.horizontal)
                  PopupMenuButton<int>(
                    style: tool(),
                    enabled: pdf.canExpand,
                    tooltip: pdf.canExpand ? l10n.pdfDockMargin : l10n.pdfDockCropped,
                    icon: const Icon(Icons.border_right),
                    itemBuilder: (_) => [
                      for (final m in [0, 25, 50])
                        CheckedPopupMenuItem(
                          value: m,
                          checked: pdf.margin == m,
                          enabled: m >= pdf.margin,
                          child: Text('${l10n.pdfDockMargin} $m%'),
                        ),
                    ],
                    onSelected: (m) {
                      if (m != pdf.margin && m >= pdf.margin) {
                        pdf.margin = m;
                        _changed();
                      }
                    },
                  ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: l10n.commonClose,
                    style: tool(),
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.sm),
              child: PdfNotice(error, flush),
            ),
          const Divider(height: 1),
          Expanded(
            child: _inkSurface(
              widget.horizontal
                  ? PageView.builder(
                      physics: widget.freezeScroll ? const NeverScrollableScrollPhysics() : null,
                      controller: _pages,
                      itemCount: pdf.sizes.length,
                      onPageChanged: _reportPage,
                      itemBuilder: (_, i) => Center(child: _sheet(i)),
                    )
                  : NotificationListener<ScrollEndNotification>(
                      onNotification: _scrollStopped,
                      child: LayoutBuilder(
                        builder: (_, viewport) => ListView.builder(
                          controller: _vertical,
                          // A distant video seek must skip intervening pages without
                          // mounting their sheets and starting a render for each one.
                          itemExtentBuilder: (i, _) => _pageExtent(i, viewport.maxWidth),
                          physics: widget.freezeScroll ? const NeverScrollableScrollPhysics() : null,
                          itemCount: pdf.sizes.length,
                          itemBuilder: (_, i) => Padding(padding: _pagePadding, child: _sheet(i)),
                        ),
                      ),
                    ),
            ),
          ),
          if (widget.horizontal)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  style: tool(),
                  tooltip: l10n.pdfCardPrevious,
                  icon: const Icon(Icons.chevron_left),
                  onPressed: _page > 0
                      ? () => _pages.previousPage(
                          duration: Motion.durationOf(context, Motion.short4),
                          curve: Motion.standardDecelerate,
                        )
                      : null,
                ),
                pageCount,
                IconButton(
                  style: tool(),
                  tooltip: l10n.pdfCardNext,
                  icon: const Icon(Icons.chevron_right),
                  onPressed: _page + 1 < pdf.sizes.length
                      ? () => _pages.nextPage(
                          duration: Motion.durationOf(context, Motion.short4),
                          curve: Motion.standardDecelerate,
                        )
                      : null,
                ),
              ],
            ),
        ],
      ),
    );
  }
}
