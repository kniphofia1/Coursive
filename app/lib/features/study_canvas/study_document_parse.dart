part of 'study_canvas.dart';

extension _DocumentParse on StudyCanvasState {
  Widget _pageLinks(StudyCard card) {
    final origin = card.originAnchor!;
    final pages = card.sources
        .where((a) => a.kind == 'pdf' && a.objectId == origin.cardId)
        .toList();
    if (pages.isEmpty) return const SizedBox.shrink();
    if (pages.length == 1) {
      return TextButton(
        onPressed: () => _returnToPDF(card, pages.first),
        child: Text(l10n.studySourcePage(pages.first.page)),
      );
    }
    return PopupMenuButton<StudyAnchor>(
      tooltip: l10n.studyBackToPassage,
      onSelected: (a) => _returnToPDF(card, a),
      itemBuilder: (_) => [
        for (final a in pages)
          PopupMenuItem(value: a, child: Text(l10n.studySourcePage(a.page))),
      ],
      child: Text(l10n.studySourcePage('${origin.first}–${origin.last}')),
    );
  }

  Future<void> _returnToPDF(StudyCard card, StudyAnchor a) async {
    if (document?.cardById(a.objectId)?.source != card.originAnchor!.source) {
      _toast(l10n.studyEvidenceStale);
      return;
    }
    await _focusSource(a);
  }

  Future<void> _convertPDF(StudyDocument d, StudyCard card) async {
    if (!d.editable(card.layer)) {
      _toast(l10n.studyLocked);
      return;
    }
    if (!await flush() ||
        !mounted ||
        document != d ||
        !d.cards.contains(card)) {
      return;
    }
    final result = await showDialog<Map>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _ParsePages(
        api: widget.api,
        canvas: widget.apiWorkspace,
        path: widget.canvasPath,
        card: card,
      ),
    );
    if (!mounted ||
        result == null ||
        document != d ||
        !d.cards.contains(card)) {
      return;
    }
    final origin = PdfOrigin.read(result['origin_anchor']);
    final pages = result['pages'];
    if (origin == null ||
        origin.source != card.source ||
        origin.cardId != card.id ||
        origin.last > card.pageCount ||
        pages is! List ||
        pages.length != origin.last - origin.first + 1 ||
        !d.editable(card.layer)) {
      _toast(l10n.studyEvidenceStale);
      return;
    }
    if (d.cards.length + d.pluginObjects.length >= 2000) {
      _toast(l10n.studyCardLimit);
      return;
    }
    final anchors = <StudyAnchor>[], sections = <String>[];
    for (final (i, row) in pages.indexed) {
      final page = origin.first + i;
      if (row is! Map ||
          row['page'] != page ||
          row['markdown'] is! String ||
          (row['markdown'] as String).trim().isEmpty) {
        _toast(l10n.studyParseFailed);
        return;
      }
      anchors.add(
        StudyAnchor(
          id: studyId(),
          kind: 'pdf',
          objectId: card.id,
          documentId: card.source,
          page: page,
        ),
      );
      if (pages.length > 1) sections.add('## ${l10n.studySourcePage(page)}');
      sections.add(row['markdown'] as String);
    }
    final text = sections.join('\n\n');
    if (utf8.encode(text).length > 800000) {
      _toast(l10n.studyParseFailed);
      return;
    }
    final created = StudyCard(
      id: studyId(),
      type: 'text',
      format: 'markdown',
      layer: card.layer,
      rect: _placeNear(card.visualBounds, const Size(500, 460)),
      title: '${card.title.characters.take(100)} · Markdown',
      text: text,
      originAnchor: origin,
      sources: anchors,
    );
    d.checkpoint();
    d.cards.add(created);
    d.connections.add(
      StudyConnection(studyId(), card.id, created.id, 'Markdown'),
    );
    d.changed();
    _centerCard(created);
  }
}

class _ParsePages extends StatefulWidget {
  const _ParsePages({
    required this.api,
    required this.canvas,
    required this.path,
    required this.card,
  });
  final Api api;
  final String canvas, path;
  final StudyCard card;
  @override
  State<_ParsePages> createState() => _ParsePagesState();
}

class _ParsePagesState extends State<_ParsePages> {
  late final range = TextEditingController(
    text: '${math.max(1, widget.card.page)}',
  );
  String? error;
  String message = '';
  bool busy = false;
  Map? review;
  Completer<bool>? decision;

  @override
  void dispose() {
    range.dispose();
    if (decision?.isCompleted == false) decision!.complete(false);
    super.dispose();
  }

  Future<void> start() async {
    final values = range.text
        .split(RegExp(r'[-–]'))
        .map((n) => int.tryParse(n.trim()) ?? 0)
        .toList();
    if (values.length > 2 ||
        values.first < 1 ||
        values.last < values.first ||
        values.last > widget.card.pageCount) {
      setState(() => error = l10n.studyParseRange);
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    final api = widget.api,
        canvas = widget.canvas,
        path = '${widget.path}/document-parse';
    final origin = PdfOrigin(
      widget.card.id,
      widget.card.source,
      values.first,
      values.last,
    );
    String? running;
    try {
      final task = await api.post(path, origin.json());
      final id = running = task['id'] as String;
      while (mounted) {
        final status = await api.studyMediaTask(canvas, id);
        if (!mounted) return;
        if (status['state'] != 'running') {
          running = null;
          if (status['state'] != 'done') {
            throw FormatException(
              status['message'] as String? ?? l10n.studyParseFailed,
            );
          }
          final result = status['result'] as Map;
          if (!mapEquals(
            origin.json(),
            PdfOrigin.read(result['origin_anchor'])?.json(),
          )) {
            throw const FormatException();
          }
          Navigator.pop(context, result);
          return;
        }
        setState(() {
          message = status['message'] as String? ?? '';
          review = status['review'] as Map?;
        });
        if (review != null) {
          final answer = decision = Completer<bool>();
          if (!await answer.future || !mounted) return;
          final challenge = review!['challenge'];
          setState(() => review = null);
          await api.post('$path/$id', {'challenge': challenge});
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          review = null;
          error = e is FormatException && e.message.isNotEmpty
              ? e.message
              : l10n.studyParseFailed;
        });
      }
    } finally {
      if (running != null) {
        try {
          await api.cancelStudyMedia(canvas, running);
        } on Exception {
          // A disconnected job expires without further upload consent.
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final request = review;
    return AlertDialog(
      title: Text(l10n.studyConvertMarkdown),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.card.title),
              TextField(
                controller: range,
                enabled: !busy,
                decoration: InputDecoration(
                  labelText: l10n.studyParseRange,
                  errorText: error,
                  errorMaxLines: 4,
                ),
                onSubmitted: (_) => start(),
              ),
              if (busy) ...[const SizedBox(height: 12), Text(message)],
              if (busy && request == null) const LinearProgressIndicator(),
              if (request != null) ...[
                Text(
                  request['bytes'] == 0
                      ? l10n.studyParseCloud
                      : l10n.studyParseUpload,
                ),
                Text(
                  "MinerU · ${request['mode']} · ${l10n.studySourcePage(request['page'])} · ${request['bytes']} B",
                ),
                SelectableText('${request['destination']}'),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (decision?.isCompleted == false) decision!.complete(false);
            Navigator.pop(context);
          },
          child: Text(l10n.commonCancel),
        ),
        if (!busy)
          FilledButton(onPressed: start, child: Text(l10n.studyParseStart)),
        if (request != null)
          FilledButton(
            onPressed: () {
              if (decision?.isCompleted == false) decision!.complete(true);
            },
            child: Text(l10n.studyParseApprove),
          ),
      ],
    );
  }
}
