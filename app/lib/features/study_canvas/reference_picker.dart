import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../player/lecture_player.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../widgets/markdown_editing.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import 'canvas_search_panel.dart';
import 'study_document.dart';
import 'study_transform.dart';

MarkdownLink cardLink(String canvas, StudyCard c, {Rect? region, int? page, int? ms}) {
  final title = [
    c.headerTitle,
    c.title,
    c.text.split('\n').first,
    c.type,
  ].firstWhere((s) => s.trim().isNotEmpty, orElse: () => c.id);
  if (CoursiveRef.parse(c.portal) case final CanvasRef destination) {
    return MarkdownLink(title.characters.take(72).toString(), destination.external.toString());
  }
  final pdf = c.type == 'pdf' || c.type == 'pdfdoc';
  final media = ['video', 'lecture', 'audio'].contains(c.type);
  final crop = region?.intersect(c.visualBounds);
  Rect? rect;
  if (crop != null && !crop.isEmpty && (pdf || c.type == 'image')) {
    final surface = pdf ? InkSurface.pdf(c, c.pageAspect) : null;
    Offset convert(Offset p) {
      if (surface != null) return surface.local(p);
      final t = StudyCardTransform(c), local = t.toLocal(p);
      return Offset(local.dx / t.layoutSize.width, (local.dy - 36) / (t.layoutSize.height - 36));
    }

    final box = Rect.fromPoints(convert(crop.topLeft), convert(crop.bottomRight))
        .expandToInclude(Rect.fromPoints(convert(crop.topRight), convert(crop.bottomLeft)))
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
    if (!box.isEmpty && box.isFinite) rect = box;
  }
  final point =
      Locator.read({
        'card': c.id,
        'kind': pdf
            ? 'pdf'
            : media
            ? 'media'
            : c.type == 'image'
            ? 'image'
            : 'card',
        if (pdf) 'page': page ?? (c.page > 0 ? c.page : 1),
        if (media) 'from_ms': ms ?? 0,
        if (rect != null) 'region': [rect.left, rect.top, rect.width, rect.height],
      }) ??
      Locator.cardRef(c.id);
  return MarkdownLink(title.characters.take(72).toString(), CanvasRef.at(canvas, point).external.toString());
}

Future<MarkdownLink?> pickReference(
  BuildContext context,
  Api api, {
  StudyDocument? doc,
  String canvas = '',
  int playheadMs = 0,
  LecturePlayer? player,
  Map<String, int> videoTimes = const {},
  bool draggable = true,
  bool canvasOnly = false,
}) {
  // Popping a dialog route cancels every active pointer, including a drag
  // that needs to continue into the editor. Use a dismissible overlay instead.
  final result = Completer<MarkdownLink?>();
  final route = ModalRoute.of(context);
  late final OverlayEntry entry;
  late final LocalHistoryEntry history;
  MarkdownLink? selected;
  void remove() {
    if (result.isCompleted) return;
    entry.remove();
    entry.dispose();
    result.complete(selected);
  }

  void choose(MarkdownLink? link) {
    if (result.isCompleted) return;
    selected = link;
    if (route == null) {
      remove();
    } else {
      history.remove();
    }
  }

  history = LocalHistoryEntry(onRemove: remove, impliesAppBarDismissal: false);
  entry = OverlayEntry(
    builder: (context) => Stack(
      children: [
        ModalBarrier(
          color: Theme.of(context).colorScheme.scrim.withValues(alpha: .4),
          dismissible: true,
          onDismiss: () => choose(null),
        ),
        SafeArea(
          child: FocusScope(
            autofocus: true,
            child: _Picker(api, doc, canvas, playheadMs, player, videoTimes, draggable, canvasOnly, choose),
          ),
        ),
      ],
    ),
  );
  Overlay.of(context).insert(entry);
  route?.addLocalHistoryEntry(history);
  return result.future;
}

/// Dragging the handle preserves the original destination, including a portal's
/// remote canvas, and never copies any media URL into the Markdown document.
class ReferenceHandle extends StatelessWidget {
  const ReferenceHandle(this.link, {super.key, this.onStart});
  final MarkdownLink link;
  final VoidCallback? onStart;
  @override
  Widget build(BuildContext context) => Draggable<MarkdownLink>(
    data: link,
    rootOverlay: true,
    dragAnchorStrategy: pointerDragAnchorStrategy,
    onDragStarted: onStart,
    feedback: GlassSurface(
      depth: GlassDepth.float,
      radius: Corners.md,
      padding: const EdgeInsets.all(Space.sm),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .7),
        child: Text(link.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
    child: Tooltip(
      message: l10n.mdDrag,
      child: const Padding(padding: EdgeInsets.all(Space.sm), child: Icon(Icons.add_link, size: 18)),
    ),
  );
}

class _Picker extends StatefulWidget {
  const _Picker(
    this.api,
    this.doc,
    this.canvas,
    this.playheadMs,
    this.player,
    this.videoTimes,
    this.draggable,
    this.canvasOnly,
    this.close,
  );
  final Api api;
  final StudyDocument? doc;
  final String canvas;
  final int playheadMs;
  final LecturePlayer? player;
  final Map<String, int> videoTimes;
  final bool draggable, canvasOnly;
  final ValueChanged<MarkdownLink?> close;
  @override
  State<_Picker> createState() => _PickerState();
}

/// Keep the state of each request independent. In particular paging through
/// canvas titles must not invalidate a slower full-text search.
class _Results<T> {
  bool loading = true, failed = false;
  List<T> rows = [];
  String get status => loading
      ? l10n.commonLoading
      : !failed && rows.isEmpty
      ? l10n.readerNoMatches
      : '';
}

class _PickerState extends State<_Picker> {
  final _clipboard = _Results<MarkdownLink>();
  final _expanded = <String, _Results<StudyCard>>{};
  var _canvases = _Results<Map>();
  var _hits = _Results<Map>();
  Timer? _delay;
  String _query = '';
  int _offset = 0;
  bool _more = false;

  @override
  void initState() {
    super.initState();
    _readClipboard();
    _listCanvases();
  }

  @override
  void dispose() {
    _delay?.cancel();
    super.dispose();
  }

  void _search(String input) {
    _delay?.cancel();
    setState(() {
      _query = input.trim();
      _canvases = _Results<Map>();
      _hits = _Results<Map>();
      _expanded.clear();
      _offset = 0;
      _more = false;
    });
    _delay = Timer(Motion.short3, () {
      if (_query.isNotEmpty) _findCards();
      _listCanvases();
    });
  }

  Future<void> _load<T>(_Results<T> target, Future<List<T>> Function() request) async {
    if (!target.loading) {
      setState(() {
        target.loading = true;
        target.failed = false;
      });
    }
    try {
      final rows = await request();
      if (!mounted) return;
      setState(() {
        target.rows = rows;
        target.loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        target.loading = false;
        target.failed = true;
      });
    }
  }

  void _readClipboard() => _load(_clipboard, () async {
    final text = await Clipboard.getData(Clipboard.kTextPlain);
    final link = MarkdownLink.clipboard(text?.text);
    return [if (link != null && (!widget.canvasOnly || CoursiveRef.parse(link.url) is CanvasRef)) link];
  });

  void _findCards() => _load(_hits, () async {
    final raw = await widget.api.unifiedSearch(_query, canvasId: widget.canvas) as List;
    final seen = <(String, String)>{};
    return [
      for (final row in raw.whereType<Map>())
        if (row case {'kind': 'card', 'canvas_id': String id, 'card_id': String card})
          if (id != widget.canvas && id.isNotEmpty && card.isNotEmpty && seen.add((id, card))) row,
    ];
  });

  void _listCanvases() {
    final target = _canvases;
    _load(target, () async {
      const pageSize = 40;
      final raw = await widget.api.listCanvases(query: _query, limit: pageSize, offset: _offset) as List;
      if (target != _canvases) return [];
      _more = raw.length == pageSize;
      _offset += raw.length;
      final ids = {widget.canvas, for (final row in target.rows) row['id']};
      return [
        ...target.rows,
        for (final row in raw.whereType<Map>())
          if (row['id'] case String id when id.isNotEmpty && ids.add(id)) row,
      ];
    });
  }

  void _toggleCanvas(String id) {
    if (_expanded.containsKey(id)) {
      setState(() => _expanded.remove(id));
      return;
    }
    setState(() => _expanded[id] = _Results<StudyCard>());
    _loadCanvas(id);
  }

  void _loadCanvas(String id) => _load(_expanded[id]!, () async {
    final raw = await widget.api.studyCanvas(id);
    final doc = StudyDocument.fromJson(raw);
    try {
      return doc.cards.where((c) => doc.visible(c.layer)).toList();
    } finally {
      doc.dispose();
    }
  });

  Widget? drag(MarkdownLink link) => widget.draggable ? ReferenceHandle(link, onStart: () => widget.close(null)) : null;
  MarkdownLink forCard(String canvas, StudyCard c) => cardLink(
    canvas,
    c,
    ms: canvas != widget.canvas ? 0 : widget.videoTimes[c.id] ?? (c.type == 'lecture' ? widget.playheadMs : 0),
  );

  Widget thumbnail(String url) => ClipRRect(
    borderRadius: Corners.all(Corners.sm),
    child: Image.network(
      url,
      width: 44,
      height: 32,
      cacheWidth: 88,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const Icon(Icons.image_not_supported_outlined, size: 18),
    ),
  );

  // Use the lecture player's existing cache and authorized image loader.
  // Keep image loading lazy, even for lectures with thousands of slides.
  Iterable<({MarkdownLink link, String Function()? thumbnail})> lectureItems() sync* {
    final player = widget.player;
    if (player == null || player.lectureId.isEmpty) return;
    final id = player.lectureId;
    for (final b in player.bookmarks) {
      final clock = fmtClock(b.tMs);
      final label = b.label.trim().isEmpty ? '${l10n.commonBookmarks} · $clock' : '${b.label} · $clock';
      final link = MarkdownLink(
        label,
        Uri(
          scheme: 'coursive',
          host: 'lecture',
          pathSegments: [id],
          queryParameters: {'t': '${b.tMs ~/ 1000}', 'start_ms': '${b.tMs}'},
        ).toString(),
      );
      yield (link: link, thumbnail: null);
    }
    for (final slide in player.slides) {
      final link = MarkdownLink(
        l10n.noteSlideRef(slide.idx, fmtClock(slide.tSec * 1000)),
        Uri(scheme: 'coursive', host: 'slide', pathSegments: [id, '${slide.idx}']).toString(),
      );
      yield (link: link, thumbnail: () => player.slideUrl(slide));
    }
  }

  CanvasSearchEntry _card(StudyCard c, String canvas) {
    final link = forCard(canvas, c);
    final pdf = c.type == 'pdf' || c.type == 'pdfdoc';
    final media = ['video', 'lecture', 'audio'].contains(c.type);
    return CanvasSearchEntry(
      'card/${Uri.encodeComponent(canvas)}/${c.id}',
      link.label,
      pdf
          ? Icons.picture_as_pdf_outlined
          : media
          ? Icons.play_circle_outline
          : Icons.article_outlined,
      () => widget.close(link),
      leading: c.type == 'image' && c.path.isNotEmpty ? (_) => thumbnail(widget.api.fileUrl(c.path)) : null,
      trailing: (_) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (pdf || media)
            SizedBox(
              width: 88,
              child: TextField(
                key: ValueKey('$canvas/${c.id}'),
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: Theme.of(context).textTheme.bodySmall,
                decoration: InputDecoration(
                  contentPadding: const EdgeInsets.all(Space.sm),
                  hintText: pdf ? l10n.mdPage : l10n.mdSecond,
                  isDense: true,
                ),
                onSubmitted: (value) {
                  final n = int.tryParse(value);
                  if (n == null ||
                      n < 0 ||
                      (media && n > 604800) ||
                      (pdf &&
                          (n == 0 ||
                              n > 5000 ||
                              c.pageCount > 0 && n > c.pageCount ||
                              c.type == 'pdf' && n != c.page))) {
                    return;
                  }
                  widget.close(cardLink(canvas, c, page: n, ms: n * 1000));
                },
              ),
            ),
          ?drag(link),
        ],
      ),
    );
  }

  Iterable<CanvasSearchEntry> _otherCanvases() sync* {
    if (_query.isNotEmpty) {
      yield CanvasSearchEntry.header(l10n.canvasSearchCards, _hits.status);
      for (final h in _hits.rows) {
        final link = MarkdownLink(
          h['title'] ?? h['card_id'],
          CanvasRef(h['canvas_id'], h['card_id']).external.toString(),
        );
        yield CanvasSearchEntry(
          'hit/${link.url}',
          link.label,
          Icons.article_outlined,
          () => widget.close(link),
          detail: h['canvas_title'] ?? '',
          trailing: (_) => drag(link) ?? const SizedBox.shrink(),
        );
      }
      if (_hits.failed) yield CanvasSearchEntry.retry('cards', _findCards);
    }

    yield CanvasSearchEntry.header(l10n.canvasSearchOther, _canvases.status);
    for (final row in _canvases.rows) {
      final id = row['id'] as String;
      final contents = _expanded[id];
      yield CanvasSearchEntry(
        'canvas/$id',
        row['title'] ?? id,
        Icons.dashboard_outlined,
        () => _toggleCanvas(id),
        detail: contents?.status ?? '',
        trailing: (_) => Icon(contents == null ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 18),
      );
      if (contents == null) continue;
      if (contents.failed) yield CanvasSearchEntry.retry('canvas/$id', () => _loadCanvas(id));
      for (final card in contents.rows) {
        yield _card(card, id);
      }
    }
    if (_canvases.failed) {
      yield CanvasSearchEntry.retry('canvases', _listCanvases);
    } else if (_more && !_canvases.loading) {
      yield CanvasSearchEntry('more', l10n.studySelectionMore, Icons.expand_more_rounded, _listCanvases);
    }
  }

  @override
  Widget build(BuildContext context) {
    final needle = _query.toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(needle);
    final local = widget.doc?.cards.where(
      (c) => widget.doc!.visible(c.layer) && [c.title, c.headerTitle, c.text, c.type].any(matches),
    );
    final lessons = lectureItems().indexed.where((pair) => matches(pair.$2.link.label));
    final clip = _clipboard.rows.where((link) => matches(link.label)).firstOrNull;
    return CanvasSearchPanel(
      fieldKey: const ValueKey('canvas-reference-search'),
      hint: l10n.mdReferenceSearch,
      action: widget.canvasOnly ? l10n.commonChoose : l10n.canvasSearchInsert,
      onClose: () => widget.close(null),
      onQuery: _search,
      entries: [
        if (local != null) ...[
          CanvasSearchEntry.header(l10n.canvasSearchHere, local.isEmpty ? l10n.readerNoMatches : ''),
          for (final card in local) _card(card, widget.canvas),
        ],
        if (!widget.canvasOnly && widget.player != null) ...[
          CanvasSearchEntry.header(l10n.canvasSearchLessons, lessons.isEmpty ? l10n.readerNoMatches : ''),
          for (final (index, lesson) in lessons)
            CanvasSearchEntry(
              'lesson/$index',
              lesson.link.label,
              Icons.bookmark_outline,
              () => widget.close(lesson.link),
              leading: lesson.thumbnail == null ? null : (_) => thumbnail(lesson.thumbnail!()),
              trailing: widget.draggable ? (_) => drag(lesson.link)! : null,
            ),
        ],
        ..._otherCanvases(),
        CanvasSearchEntry.header(
          l10n.canvasSearchClipboard,
          _clipboard.loading
              ? l10n.commonLoading
              : clip == null && !_clipboard.failed
              ? l10n.canvasSearchNoLink
              : '',
        ),
        if (_clipboard.failed) CanvasSearchEntry.retry('clipboard', _readClipboard),
        if (clip != null)
          CanvasSearchEntry('clipboard', clip.label, Icons.content_paste_rounded, () => widget.close(clip)),
      ],
    );
  }
}

enum _RefAction { jump, rename, rebind, copy, unlink }

Future<String?> editReference(
  BuildContext context,
  MarkdownLink entry,
  Offset anchor,
  VoidCallback jump,
  Future<MarkdownLink?> Function() pick,
) async {
  final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
  final point = overlay.globalToLocal(anchor);
  final action = await showMenu<_RefAction>(
    context: context,
    position: RelativeRect.fromRect(point & Size.zero, Offset.zero & overlay.size),
    elevation: 0,
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    shape: RoundedSuperellipseBorder(
      borderRadius: Corners.all(Corners.lg),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    items: [
      for (final (value, icon, title) in [
        (_RefAction.jump, Icons.open_in_new_rounded, l10n.mdJump),
        (_RefAction.rename, Icons.edit_outlined, l10n.commonRename),
        (_RefAction.rebind, Icons.link_rounded, l10n.mdTarget),
        (_RefAction.copy, Icons.copy_rounded, l10n.mdCopy),
        (_RefAction.unlink, Icons.link_off_rounded, l10n.mdUnlink),
      ])
        PopupMenuItem(
          value: value,
          height: 44,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16),
              const SizedBox(width: Space.md),
              Flexible(child: Text(title, style: Theme.of(context).textTheme.bodyMedium)),
            ],
          ),
        ),
    ],
  );
  if (!context.mounted || action == null) return null;
  switch (action) {
    case _RefAction.jump:
      jump();
      return null;
    case _RefAction.copy:
      await Clipboard.setData(ClipboardData(text: entry.url));
      return null;
    case _RefAction.unlink:
      return entry.label;
    case _RefAction.rebind:
      final next = await pick();
      return next == null ? null : MarkdownLink(entry.label, next.url).source;
    case _RefAction.rename:
      var label = entry.label;
      return showDialog<String>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) {
            void save() {
              if (label.isNotEmpty) Navigator.pop(ctx, MarkdownLink(label, entry.url).source);
            }

            return AlertDialog(
              title: Text(l10n.mdLabel),
              content: TextFormField(
                autofocus: true,
                initialValue: label,
                onChanged: (value) => update(() => label = value.trim()),
                onFieldSubmitted: (_) => save(),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
                FilledButton(onPressed: label.isEmpty ? null : save, child: Text(l10n.commonSave)),
              ],
            );
          },
        ),
      );
  }
}
