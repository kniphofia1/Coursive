import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gpt_markdown/gpt_markdown.dart';

import '../../../l10n/l10n.dart';
import '../../plugins/selection_context.dart';
import '../model/canvas_pointer_policy.dart';

enum _PaperTool { contents, search, text }

/// Navigation reads the PDF's bookmarks and text only after a reader asks.
class StudyPaperReader extends StatefulWidget {
  const StudyPaperReader({
    super.key,
    required this.body,
    required this.page,
    required this.count,
    required this.navigation,
    required this.read,
    required this.jump,
    this.useSelection,
    this.toolbarGap,
  });
  final Widget body;
  final Widget? toolbarGap;
  final int page, count;
  final Future<Map> Function(String query, int first) navigation;
  final Future<String> Function(int page) read;
  final Future<void> Function(int page) jump;
  final Future<void> Function(int page, TextRange range, String quote, bool ask)? useSelection;
  @override
  State<StudyPaperReader> createState() => _StudyPaperReaderState();
}

class _StudyPaperReaderState extends State<StudyPaperReader> {
  _PaperTool? _tool;
  final _query = TextEditingController();
  final _pageInput = TextEditingController();
  final _entries = <({int page, String title})>[];
  TextRange? _range;
  int _request = 0, _next = 0;
  bool _busy = false;
  String _text = '';
  Object? _error;

  @override
  void didUpdateWidget(StudyPaperReader old) {
    super.didUpdateWidget(old);
    if (_tool == _PaperTool.text && old.page != widget.page) _load(_tool);
  }

  @override
  void dispose() {
    _query.dispose();
    _pageInput.dispose();
    super.dispose();
  }

  Future<void> _load(_PaperTool? tool, {int first = 1}) async {
    final request = ++_request;
    bool current() => mounted && request == _request;
    setState(() {
      _tool = tool;
      if (first == 1) _entries.clear();
      _next = 0;
      _range = null;
      _text = '';
      _error = null;
      _busy = tool != null;
    });
    if (tool == null) return;
    final query = tool == _PaperTool.search ? _query.text.trim() : '';
    try {
      if (tool == _PaperTool.text) {
        final text = await widget.read(widget.page);
        if (current()) setState(() => _text = text);
      } else if (tool == _PaperTool.contents || query.isNotEmpty) {
        final limit = _entries.length + 100;
        var page = first;
        do {
          final response = await widget.navigation(query, page);
          if (!current()) return;
          final following = response['next'] as int? ?? 0;
          final items = (response['items'] as List).whereType<Map>();
          setState(() {
            for (final row in items) {
              final page = row['page'], title = row['title'];
              if (page is int && page >= 1 && page <= widget.count && title is String) {
                _entries.add((page: page, title: title));
              }
            }
            _next = following > page && following <= widget.count ? following : 0;
          });
          page = _next;
        } while (page != 0 && _entries.length < limit && current());
      }
    } catch (e) {
      if (current()) setState(() => _error = e);
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _jump(int page) async {
    if (page < 1 || page > widget.count) return;
    try {
      await widget.jump(page);
      if (mounted) _load(null);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _use(bool ask) async {
    final range = _range;
    if (range == null || range.isCollapsed || _busy) return;
    final request = _request;
    setState(() => _busy = true);
    try {
      await widget.useSelection!(widget.page, range, range.textInside(_text), ask);
      if (mounted && request == _request) _load(null);
    } catch (e) {
      if (mounted && request == _request) setState(() => _error = e);
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Widget _button(_PaperTool mode, IconData icon, String label) => IconButton(
    tooltip: label,
    isSelected: _tool == mode,
    icon: Icon(icon),
    onPressed: () => _load(_tool == mode ? null : mode),
  );

  @override
  Widget build(BuildContext context) {
    final contents = _tool == _PaperTool.contents;
    return Column(
      children: [
        ?widget.toolbarGap,
        Row(
          mainAxisAlignment: widget.toolbarGap == null ? MainAxisAlignment.end : MainAxisAlignment.start,
          children: [
            _button(_PaperTool.contents, Icons.toc, l10n.outlineContents),
            _button(_PaperTool.search, Icons.search, l10n.studySearchPaper),
            _button(_PaperTool.text, Icons.text_snippet_outlined, l10n.studyPaperText),
          ],
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return Stack(
                fit: StackFit.expand,
                children: [
                  widget.body,
                  if (_tool != null)
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: SizedBox(
                        width: math.min(360, constraints.maxWidth),
                        child: Material(
                          elevation: 4,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: _tool == _PaperTool.text
                                ? Column(
                                    children: [
                                      if (_busy) const LinearProgressIndicator(),
                                      if (_error != null)
                                        Flexible(child: SingleChildScrollView(child: Text('$_error'))),
                                      Text(l10n.studyPaperPage(widget.page)),
                                      Expanded(
                                        child: SingleChildScrollView(
                                          child: SelectableText(
                                            _text,
                                            key: ValueKey('study-paper-text/${widget.page}'),
                                            onSelectionChanged: (s, _) => setState(
                                              () => _range = s.isValid && !s.isCollapsed
                                                  ? TextRange(start: s.start, end: s.end)
                                                  : null,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (!_busy && _error == null && _text.isEmpty) Text(l10n.studyPaperNoText),
                                      if (widget.useSelection != null)
                                        Wrap(
                                          alignment: WrapAlignment.end,
                                          children: [
                                            TextButton(
                                              onPressed: _range == null || _busy ? null : () => _use(false),
                                              child: Text(l10n.studyExcerpt),
                                            ),
                                            TextButton(
                                              onPressed: _range == null || _busy ? null : () => _use(true),
                                              child: Text(l10n.studyHandoutAside),
                                            ),
                                          ],
                                        ),
                                    ],
                                  )
                                : CustomScrollView(
                                    key: ValueKey(_tool),
                                    primary: false,
                                    slivers: [
                                      SliverList.list(
                                        children: [
                                          if (contents)
                                            TextField(
                                              controller: _pageInput,
                                              keyboardType: TextInputType.number,
                                              decoration: InputDecoration(
                                                labelText: l10n.studyGoToPage,
                                                hintText: '1 – ${widget.count}',
                                                suffixIcon: IconButton(
                                                  icon: const Icon(Icons.arrow_forward),
                                                  tooltip: l10n.studyGoToPage,
                                                  onPressed: () => _jump(int.tryParse(_pageInput.text) ?? 0),
                                                ),
                                              ),
                                              onSubmitted: (s) => _jump(int.tryParse(s) ?? 0),
                                            ),
                                          if (_tool == _PaperTool.search)
                                            TextField(
                                              controller: _query,
                                              maxLength: 200,
                                              decoration: InputDecoration(
                                                labelText: l10n.studySearchPaper,
                                                counterText: '',
                                                suffixIcon: IconButton(
                                                  tooltip: l10n.studySearchPaper,
                                                  icon: const Icon(Icons.search),
                                                  onPressed: () => _load(_PaperTool.search),
                                                ),
                                              ),
                                              onSubmitted: (_) => _load(_PaperTool.search),
                                            ),
                                          if (_busy) const LinearProgressIndicator(),
                                          if (_error != null) Text('$_error'),
                                        ],
                                      ),
                                      SliverList.builder(
                                        itemCount: _entries.isEmpty && contents ? widget.count : _entries.length,
                                        itemBuilder: (_, i) {
                                          final page = _entries.isEmpty ? i + 1 : _entries[i].page;
                                          return ListTile(
                                            title: Text(
                                              _entries.isEmpty ? l10n.studyPaperPage(page) : _entries[i].title,
                                            ),
                                            trailing: _entries.isEmpty ? null : Text('$page'),
                                            onTap: () => _jump(page),
                                          );
                                        },
                                      ),
                                      SliverList.list(
                                        children: [
                                          if (_tool == _PaperTool.search &&
                                              !_busy &&
                                              _query.text.isNotEmpty &&
                                              _entries.isEmpty &&
                                              _error == null)
                                            Text(l10n.studyPaperNoMatch),
                                          if (!_busy && _next > 0)
                                            TextButton(
                                              onPressed: () => _load(_tool, first: _next),
                                              child: Text(l10n.commonMore),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

typedef _Window = ({double height, double ratio});

/// Readers opening at the top can defer offscreen Markdown layout without
/// replacing the scroll controller or paper ink.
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
  late final bool lazy = widget.position.hasPixels && widget.position.pixels == 0;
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
              latexWorkaround: m.latexWorkaround,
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

typedef _Word = ({int start, int end, Rect rect});

/// Page-local coordinates so the render tree inverts camera zoom and card
/// rotation exactly once. The parent sizes this surface to the original sheet.
class PdfTextGeometry {
  PdfTextGeometry(this.text, List boxes) {
    for (final b in boxes.whereType<Map>()) {
      final start = b['start'], end = b['end'];
      if (start is! int || end is! int || start < 0 || end <= start || end > text.length) {
        continue;
      }
      if ([b['x'], b['y'], b['w'], b['h']].any((v) => v is! num || !v.isFinite)) {
        continue;
      }
      final r = Rect.fromLTWH(
        (b['x'] as num).toDouble(),
        (b['y'] as num).toDouble(),
        (b['w'] as num).toDouble(),
        (b['h'] as num).toDouble(),
      );
      if (r.isEmpty || r.left < 0 || r.top < 0 || r.right > 1 || r.bottom > 1) {
        continue;
      }
      _words.add((start: start, end: end, rect: r));
    }
  }
  final String text;
  final _words = <_Word>[];
  bool get isEmpty => _words.isEmpty;

  _Word? _nearest(Offset point, Size size, {required bool initial}) {
    _Word? best;
    var distance = initial ? 12.0 * 12 : double.infinity;
    for (final word in _words) {
      final r = word.rect;
      final dx = point.dx - point.dx.clamp(r.left * size.width, r.right * size.width);
      final dy = point.dy - point.dy.clamp(r.top * size.height, r.bottom * size.height);
      final d = dx * dx + dy * dy;
      if (d < distance) {
        best = word;
        distance = d;
      }
      if (d == 0) break;
    }
    return best;
  }

  SelectionContext? select(String cardId, int page, Size size, Offset from, Offset to) {
    final sheet = Offset.zero & size;
    if (size.isEmpty || !sheet.contains(from) || !sheet.contains(to)) return null;
    final a = _nearest(from, size, initial: true), b = _nearest(to, size, initial: false);
    if (a == null || b == null) return null;
    final start = math.min(a.start, b.start), end = math.max(a.end, b.end);
    if (end - start > 8192) return null;
    return SelectionContext.parse({
      'kind': 'pdf',
      'card_id': cardId,
      'page': page,
      'utf16_range': [start, end],
      'quote': text.substring(start, end),
      'rects': [
        for (final w in _words)
          if (w.start < end && w.end > start) [w.rect.left, w.rect.top, w.rect.width, w.rect.height],
      ],
    });
  }
}

class PdfTextSurface extends StatefulWidget {
  const PdfTextSurface({
    super.key,
    required this.cardId,
    required this.page,
    required this.load,
    required this.toolbar,
    required this.unavailable,
    this.onFrame,
  });
  final String cardId;
  final int page;
  final Future<PdfTextGeometry> Function() load;
  final Widget Function(SelectionContext selection, Offset global, VoidCallback dismiss) toolbar;
  final void Function(bool empty) unavailable;

  /// A drag that starts away from text frames a region in global coordinates.
  final void Function(Offset from, Offset to)? onFrame;
  @override
  State<PdfTextSurface> createState() => _PdfTextSurfaceState();
}

class _PdfTextSurfaceState extends State<PdfTextSurface> {
  late final _menu = ContextMenuController(
    onRemove: () {
      if (mounted && !_closing && _value != null) setState(() => _value = null);
    },
  );
  bool _closing = false;
  @override
  void dispose() {
    _closing = true;
    _menu.remove();
    super.dispose();
  }

  int _epoch = 0;
  Offset? _from, _to;
  PdfTextGeometry? _geometry;
  SelectionContext? _value;
  Rect? _frame;
  bool _framing = false;
  bool _ended = false;

  void _cancel() {
    _menu.remove();
    _epoch++;
    _from = null;
    if (_value != null || _frame != null) setState(() => _value = _frame = null);
  }

  void _drawFrame(RenderBox box, void Function(Offset from, Offset to) onFrame) {
    final sheet = Offset.zero & box.size;
    Offset inside(Offset p) => Offset(p.dx.clamp(0, sheet.right), p.dy.clamp(0, sheet.bottom));
    final from = inside(_from!), to = inside(_to!);
    setState(() => _frame = _ended ? null : Rect.fromPoints(from, to));
    if (!_ended) return;
    _from = null;
    onFrame(box.localToGlobal(from), box.localToGlobal(to));
  }

  Future<void> _start(Offset p) async {
    final epoch = ++_epoch;
    _from = _to = p;
    _ended = false;
    try {
      final page = _geometry ?? await widget.load();
      if (!mounted || epoch != _epoch) return;
      _geometry = page;
      final box = context.findRenderObject() as RenderBox;
      _framing = widget.onFrame != null && page._nearest(p, box.size, initial: true) == null;
      _update();
    } catch (_) {
      if (mounted && epoch == _epoch) widget.unavailable(false);
    }
  }

  void _update([Offset? to]) {
    if (to != null) _to = to;
    final geometry = _geometry;
    if (geometry == null || _from == null) return;
    final box = context.findRenderObject() as RenderBox;
    if (widget.onFrame case final onFrame? when _framing) return _drawFrame(box, onFrame);
    final selection = geometry.select(widget.cardId, widget.page, box.size, _from!, _to!);
    final before = _value?.toJson()['utf16_range'] as List<int>?;
    final after = selection?.toJson()['utf16_range'] as List<int>?;
    if (before?.first != after?.first || before?.last != after?.last) {
      setState(() => _value = selection);
    }
    if (!_ended) return;
    _from = null;
    if (geometry.isEmpty) widget.unavailable(true);
    if (selection != null) {
      final at = box.localToGlobal(_to!);
      _menu.show(
        context: context,
        contextMenuBuilder: (_) =>
            TapRegion(onTapOutside: (_) => _menu.remove(), child: widget.toolbar(selection, at, _menu.remove)),
      );
    }
  }

  void _finish() {
    _ended = true;
    _update();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (e) {
        if (_value != null || _from != null) _cancel();
      },
      child: RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        gestures: {
          PanGestureRecognizer: GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
            () => PanGestureRecognizer(supportedDevices: CanvasPointerPolicy.pointing),
            (r) {
              r.dragStartBehavior = DragStartBehavior.down;
              r.onStart = (d) => unawaited(_start(d.localPosition));
              r.onUpdate = (d) => _update(d.localPosition);
              r.onEnd = (_) => _finish();
              r.onCancel = _cancel;
            },
          ),
          LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(supportedDevices: const {PointerDeviceKind.touch}),
            (r) {
              r.onLongPressStart = (d) => unawaited(_start(d.localPosition));
              r.onLongPressMoveUpdate = (d) => _update(d.localPosition);
              r.onLongPressEnd = (_) => _finish();
              r.onLongPressCancel = _cancel;
            },
          ),
        },
        child: IgnorePointer(
          child: CustomPaint(
            painter: _SelectionPaint(_value, _frame, Theme.of(context).colorScheme.primary.withValues(alpha: .24)),
          ),
        ),
      ),
    );
  }
}

class _SelectionPaint extends CustomPainter {
  const _SelectionPaint(this.value, this.frame, this.color);
  final SelectionContext? value;
  final Rect? frame;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (frame != null) canvas.drawRect(frame!, paint);
    if (value == null) return;
    for (final r in value!.toJson()['rects'] as List) {
      canvas.drawRect(
        Rect.fromLTWH(
          r[0] * size.width as double,
          r[1] * size.height as double,
          r[2] * size.width as double,
          r[3] * size.height as double,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SelectionPaint old) => value != old.value || frame != old.frame || color != old.color;
}

/// Use native glyphs only when their non-space sequence matches the daemon
/// text in full. Repeated words then retain the correct occurrence.
List<Map> alignPdfBoxes(String text, List glyphs) {
  final out = <Map>[];
  var offset = 0;
  for (final raw in glyphs) {
    if (raw is! Map || raw['text'] is! String) return const [];
    final value = raw['text'] as String;
    if (value.trim().isEmpty) continue;
    while (offset < text.length && text[offset].trim().isEmpty) {
      offset++;
    }
    if (!text.startsWith(value, offset)) return const [];
    out.add({...raw, 'start': offset, 'end': offset + value.length});
    offset += value.length;
  }
  return text.substring(offset).trim().isEmpty ? out : const [];
}
