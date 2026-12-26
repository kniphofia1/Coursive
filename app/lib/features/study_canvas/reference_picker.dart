import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../player/lecture_player.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../widgets/markdown_editing.dart';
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
    builder: (_) => Stack(
      children: [
        ModalBarrier(color: Colors.black54, dismissible: true, onDismiss: () => choose(null)),
        SafeArea(
          child: FocusScope(
            autofocus: true,
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => choose(null)},
              child: _Picker(api, doc, canvas, playheadMs, player, videoTimes, draggable, choose),
            ),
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
    feedback: Material(
      elevation: 3,
      borderRadius: BorderRadius.circular(12),
      child: Padding(padding: const EdgeInsets.all(8), child: Text(link.label.characters.take(36).toString())),
    ),
    child: Tooltip(
      message: l10n.mdDrag,
      child: const Padding(padding: EdgeInsets.all(6), child: Icon(Icons.add_link, size: 18)),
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
    this.close,
  );
  final Api api;
  final StudyDocument? doc;
  final String canvas;
  final int playheadMs;
  final LecturePlayer? player;
  final Map<String, int> videoTimes;
  final bool draggable;
  final ValueChanged<MarkdownLink?> close;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final remote = <String, List<StudyCard>>{};
  List<Map> rows = [], hits = [];
  MarkdownLink hitLink(Map h) =>
      MarkdownLink(h['title'] ?? h['card_id'], CanvasRef(h['canvas_id'], h['card_id']).external.toString());
  Future<void> search(int token) async {
    if (query.isEmpty) return;
    try {
      final all = await widget.api.unifiedSearch(query, canvasId: widget.canvas) as List;
      if (!mounted || token != generation) return;
      setState(
        () => hits = all
            .whereType<Map>()
            .where((h) => h['kind'] == 'card' && h['canvas_id'] != widget.canvas && h['card_id'] is String)
            .toList(),
      );
    } catch (_) {
      /* Local references remain available offline. */
    }
  }

  MarkdownLink? clip;
  Timer? delay;
  String query = '';
  int generation = 0;
  bool more = false, failed = false;
  @override
  void initState() {
    super.initState();
    fetch();
    Clipboard.getData(Clipboard.kTextPlain).then((data) {
      if (mounted) setState(() => clip = MarkdownLink.clipboard(data?.text));
    });
  }

  Future<void> fetch({bool next = false}) async {
    final token = ++generation;
    if (!next) unawaited(search(token));
    try {
      final raw = await widget.api.listCanvases(query: query, limit: 40, offset: next ? rows.length : 0) as List;
      if (!mounted || generation != token) return;
      setState(() {
        failed = false;
        more = raw.length == 40;
        rows = [if (next) ...rows, ...raw.whereType<Map>()];
      });
    } catch (_) {
      if (mounted && token == generation) setState(() => failed = true);
    }
  }

  Future<void> load(String id) async {
    if (remote.containsKey(id)) return;
    try {
      final raw = await widget.api.studyCanvas(id);
      if (!mounted) return;
      final doc = StudyDocument.fromJson(raw);
      setState(() => remote[id] = doc.cards.where((c) => doc.visible(c.layer)).toList());
      doc.dispose();
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  @override
  void dispose() {
    delay?.cancel();
    super.dispose();
  }

  void choose(MarkdownLink link) => widget.close(link);
  Widget? drag(MarkdownLink link) => widget.draggable ? ReferenceHandle(link, onStart: () => widget.close(null)) : null;
  MarkdownLink forCard(String canvas, StudyCard c) => cardLink(
    canvas,
    c,
    ms: canvas != widget.canvas ? 0 : widget.videoTimes[c.id] ?? (c.type == 'lecture' ? widget.playheadMs : 0),
  );

  Widget thumbnail(String url) => Image.network(
    url,
    width: 54,
    height: 40,
    cacheWidth: 108,
    fit: BoxFit.cover,
    errorBuilder: (_, _, _) => const Icon(Icons.image_not_supported_outlined),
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

  Widget tile(StudyCard c, String canvas) {
    final link = forCard(canvas, c);
    final pdf = ['pdf', 'pdfdoc'].contains(c.type), media = ['video', 'lecture', 'audio'].contains(c.type);
    return ListTile(
      leading: c.type == 'image' && c.path.isNotEmpty
          ? thumbnail(widget.api.fileUrl(c.path))
          : Icon(
              pdf
                  ? Icons.picture_as_pdf
                  : media
                  ? Icons.play_circle_outline
                  : Icons.article_outlined,
            ),
      title: Text(link.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      onTap: () => choose(link),
      trailing: pdf || media
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 86,
                  child: TextField(
                    key: ValueKey('$canvas/${c.id}'),
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: InputDecoration(hintText: pdf ? l10n.mdPage : l10n.mdSecond, isDense: true),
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
                      choose(cardLink(canvas, c, page: n, ms: n * 1000));
                    },
                  ),
                ),
                ?drag(link),
              ],
            )
          : drag(link),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lessons = lectureItems().where((e) => e.link.label.toLowerCase().contains(query.toLowerCase())).toList();
    final local =
        widget.doc?.cards
            .where(
              (c) =>
                  widget.doc!.visible(c.layer) &&
                  [c.title, c.headerTitle, c.text, c.type].any((v) => v.toLowerCase().contains(query.toLowerCase())),
            )
            .toList() ??
        [];
    return AlertDialog(
      title: Text(l10n.mdReference),
      content: SizedBox(
        width: 480,
        height: 420,
        child: Column(
          children: [
            TextField(
              autofocus: true,
              decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: l10n.mdReferenceSearch),
              onChanged: (v) {
                delay?.cancel();
                generation++;
                setState(() {
                  query = v.trim();
                  hits = [];
                });
                delay = Timer(const Duration(milliseconds: 180), fetch);
              },
              onSubmitted: (_) {
                if (local.isNotEmpty) {
                  choose(forCard(widget.canvas, local.first));
                  return;
                }
                if (lessons.isNotEmpty) {
                  choose(lessons.first.link);
                  return;
                }
                if (hits.isNotEmpty) {
                  choose(hitLink(hits.first));
                  return;
                }
                for (final entry in remote.entries) {
                  for (final c in entry.value) {
                    if (cardLink(entry.key, c).label.toLowerCase().contains(query.toLowerCase())) {
                      choose(cardLink(entry.key, c));
                      return;
                    }
                  }
                }
              },
            ),
            if (clip != null)
              ListTile(
                leading: const Icon(Icons.content_paste),
                title: Text(l10n.mdPasteRef),
                onTap: () => choose(clip!),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: local.length + rows.length + hits.length + lessons.length + 1,
                itemBuilder: (_, i) {
                  if (i < local.length) return tile(local[i], widget.canvas);
                  if (i < local.length + lessons.length) {
                    final entry = lessons[i - local.length];
                    return ListTile(
                      leading: entry.thumbnail == null
                          ? const Icon(Icons.bookmark_border)
                          : thumbnail(entry.thumbnail!()),
                      title: Text(entry.link.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: drag(entry.link),
                      onTap: () => choose(entry.link),
                    );
                  }
                  i -= lessons.length;
                  if (i < local.length + hits.length) {
                    final h = hits[i - local.length];
                    return ListTile(
                      leading: const Icon(Icons.dashboard_outlined),
                      title: Text(hitLink(h).label),
                      subtitle: Text(h['canvas_title'] ?? ''),
                      trailing: drag(hitLink(h)),
                      onTap: () => choose(hitLink(h)),
                    );
                  }
                  i -= hits.length;
                  if (i == local.length + rows.length) {
                    return more || failed
                        ? TextButton(
                            onPressed: () => fetch(next: !failed),
                            child: Text(failed ? l10n.commonRetry : l10n.studySelectionMore),
                          )
                        : const SizedBox.shrink();
                  }
                  final row = rows[i - local.length], id = row['id'] as String;
                  if (id == widget.canvas) return const SizedBox.shrink();
                  return ExpansionTile(
                    key: PageStorageKey(id),
                    title: Text(row['title'] ?? id),
                    onExpansionChanged: (open) {
                      if (open) load(id);
                    },
                    children: [
                      if (!remote.containsKey(id) && !failed) const LinearProgressIndicator(),
                      for (final c in remote[id] ?? const <StudyCard>[]) tile(c, id),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<String?> editReference(
  BuildContext context,
  MarkdownLink entry,
  VoidCallback jump,
  Future<MarkdownLink?> Function() pick,
) async {
  var label = entry.label, url = entry.url;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text(l10n.mdReference),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: label,
                onChanged: (value) => label = value,
                decoration: InputDecoration(labelText: l10n.mdLabel),
              ),
              ListTile(
                leading: const Icon(Icons.open_in_new),
                title: Text(l10n.mdJump),
                onTap: () {
                  Navigator.pop(ctx);
                  jump();
                },
              ),
              ListTile(
                leading: const Icon(Icons.link),
                title: Text(l10n.mdTarget),
                subtitle: Text(Uri.tryParse(url)?.host ?? '', maxLines: 1),
                onTap: () async {
                  final replacement = await pick();
                  if (ctx.mounted && replacement != null) update(() => url = replacement.url);
                },
              ),
              ListTile(
                leading: const Icon(Icons.copy),
                title: Text(l10n.mdCopy),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: url));
                  Navigator.pop(ctx);
                },
              ),
              ListTile(
                leading: const Icon(Icons.link_off),
                title: Text(l10n.mdUnlink),
                onTap: () => Navigator.pop(ctx, label),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          FilledButton(
            onPressed: () {
              if (label.trim().isNotEmpty) Navigator.pop(ctx, MarkdownLink(label, url).source);
            },
            child: Text(l10n.commonSave),
          ),
        ],
      ),
    ),
  );
}
