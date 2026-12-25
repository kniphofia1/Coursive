import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'study_document.dart';

mixin CanvasDocumentParse on MaterialReaderBase {
  @override
  Widget pageLinks(StudyCard card) {
    final origin = card.originAnchor!;
    final pages = card.sources.where((a) => a.kind == 'pdf' && a.objectId == origin.cardId).toList();
    if (pages.isEmpty) return const SizedBox.shrink();
    if (pages.length == 1) {
      return _SourcePageChip(
        tooltip: l10n.studyBackToPassage,
        label: l10n.studySourcePage(pages.first.page),
        onTap: () => returnToPDF(card, pages.first),
      );
    }
    return PopupMenuButton<StudyAnchor>(
      tooltip: l10n.studyBackToPassage,
      padding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: Corners.all(Corners.lg)),
      onSelected: (a) => returnToPDF(card, a),
      itemBuilder: (context) {
        final cs = Theme.of(context).colorScheme;
        return [
          for (final a in pages)
            PopupMenuItem(
              value: a,
              height: 40,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.description_outlined, size: 16, color: cs.onSurfaceVariant),
                  const SizedBox(width: Space.sm),
                  Text(
                    l10n.studySourcePage(a.page),
                    style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                ],
              ),
            ),
        ];
      },
      child: _SourcePageChip(
        label: l10n.studySourcePage('${origin.first}–${origin.last}'),
        dropdown: true,
      ),
    );
  }

  @override
  Future<void> returnToPDF(StudyCard card, StudyAnchor a) async {
    if (document?.cardById(a.objectId)?.source != card.originAnchor!.source) {
      toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
      return;
    }
    await canvasScope.evidence.focusSource(a);
  }

  @override
  Future<void> convertPDF(StudyDocument d, StudyCard card) async {
    if (!d.editable(card.layer)) {
      toast(l10n.studyLocked, kind: ToastKind.warning);
      return;
    }
    if (!await canvasScope.mount.flush() || !context.mounted || document != d || !d.cards.contains(card)) {
      return;
    }
    final result = await showDialog<Map>(
      context: context,
      barrierDismissible: false,
      builder: (_) =>
          _ParsePages(api: widget.api, canvas: widget.apiWorkspace, path: widget.canvasPath, card: card),
    );
    if (!mounted || result == null || document != d || !d.cards.contains(card)) {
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
      toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
      return;
    }
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    final anchors = <StudyAnchor>[], sections = <String>[];
    for (final (i, row) in pages.indexed) {
      final page = origin.first + i;
      if (row is! Map ||
          row['page'] != page ||
          row['markdown'] is! String ||
          (row['markdown'] as String).trim().isEmpty) {
        toast(l10n.studyParseFailed, kind: ToastKind.error);
        return;
      }
      anchors.add(
        StudyAnchor(id: studyId(), kind: 'pdf', objectId: card.id, documentId: card.source, page: page),
      );
      if (pages.length > 1) sections.add('## ${l10n.studySourcePage(page)}');
      sections.add(row['markdown'] as String);
    }
    final text = sections.join('\n\n');
    if (utf8.encode(text).length > 800000) {
      toast(l10n.studyParseFailed, kind: ToastKind.error);
      return;
    }
    final created = StudyCard(
      id: studyId(),
      type: 'text',
      format: 'markdown',
      layer: card.layer,
      rect: canvasScope.drawer.placeNear(card.visualBounds, const Size(500, 460)),
      title: '${card.title.characters.take(100)} · Markdown',
      text: text,
      originAnchor: origin,
      sources: anchors,
    );
    d.checkpoint();
    d.cards.add(created);
    d.connections.add(StudyConnection(studyId(), card.id, created.id, 'Markdown'));
    d.changed();
    canvasScope.viewport.centerCard(created);
  }
}

class _SourcePageChip extends StatelessWidget {
  const _SourcePageChip({required this.label, this.tooltip, this.onTap, this.dropdown = false});
  final String label;
  final String? tooltip;
  final VoidCallback? onTap;
  final bool dropdown;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final content = Padding(
      padding: EdgeInsets.only(left: Space.sm, right: dropdown ? Space.xs : Space.sm),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.menu_book_rounded, size: 13, color: cs.onSecondaryContainer),
          const SizedBox(width: Space.xs),
          Text(
            label,
            style: tt.labelSmall?.copyWith(
              color: cs.onSecondaryContainer,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (dropdown) ...[
            const SizedBox(width: Space.xxs),
            Icon(Icons.keyboard_arrow_down_rounded, size: 15, color: cs.onSecondaryContainer),
          ],
        ],
      ),
    );
    Widget chip = Container(
      height: 26,
      margin: const EdgeInsets.symmetric(horizontal: Space.xxs),
      decoration: BoxDecoration(
        color: cs.secondaryContainer.withValues(alpha: .72),
        borderRadius: Corners.all(Corners.full),
      ),
      child: onTap == null
          ? Center(widthFactor: 1, child: content)
          : Material(
              type: MaterialType.transparency,
              borderRadius: Corners.all(Corners.full),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: onTap,
                borderRadius: Corners.all(Corners.full),
                child: Center(widthFactor: 1, child: content),
              ),
            ),
    );
    if (tooltip != null) {
      chip = Tooltip(message: tooltip!, child: chip);
    }
    return chip;
  }
}

typedef _PagePreset = ({String label, String value, int first, int last});

class _ParsePages extends StatefulWidget {
  const _ParsePages({required this.api, required this.canvas, required this.path, required this.card});
  final Api api;
  final String canvas, path;
  final StudyCard card;
  @override
  State<_ParsePages> createState() => _ParsePagesState();
}

class _ParsePagesState extends State<_ParsePages> {
  late final TextEditingController range = TextEditingController(text: '$_currentPage');
  String? runtimeError;
  String message = '';
  bool busy = false;
  Map? review;
  Completer<({bool ok, bool allPages})>? decision;

  int get _pageCount => math.max(1, widget.card.pageCount);
  int get _currentPage => widget.card.page.clamp(1, _pageCount);

  @override
  void dispose() {
    range.dispose();
    if (decision?.isCompleted == false) decision!.complete((ok: false, allPages: false));
    super.dispose();
  }

  (int, int)? _parseRange(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(RegExp(r'[-–~]'));
    if (parts.length > 2) return null;
    final first = int.tryParse(parts.first.trim());
    final last = int.tryParse(parts.last.trim());
    if (first == null || last == null || first < 1 || last < first || last > _pageCount) {
      return null;
    }
    return (first, last);
  }

  List<_PagePreset> _presets() {
    final current = _currentPage, total = _pageCount;
    final list = <_PagePreset>[
      (label: l10n.studyParsePresetCurrent(current), value: '$current', first: current, last: current),
    ];
    if (total > 1) {
      final nextEnd = math.min(total, current + 4);
      if (nextEnd > current && !(current == 1 && nextEnd == total)) {
        list.add((
          label: l10n.studyParsePresetNext(nextEnd - current + 1),
          value: '$current-$nextEnd',
          first: current,
          last: nextEnd,
        ));
      }
      list.add((label: l10n.studyParsePresetAll(total), value: '1-$total', first: 1, last: total));
    }
    return list;
  }

  void _applyRange(String value) {
    setState(() {
      range.value = TextEditingValue(text: value, selection: TextSelection.collapsed(offset: value.length));
      runtimeError = null;
    });
  }

  void _cancel() {
    if (decision?.isCompleted == false) decision!.complete((ok: false, allPages: false));
    Navigator.pop(context);
  }

  void _approve({bool allPages = false}) {
    if (decision?.isCompleted == false) decision!.complete((ok: true, allPages: allPages));
  }

  Future<void> start() async {
    final parsed = _parseRange(range.text);
    if (parsed == null) {
      setState(() => runtimeError = null);
      return;
    }
    setState(() {
      busy = true;
      runtimeError = null;
      message = '';
    });
    final api = widget.api, canvas = widget.canvas, path = '${widget.path}/document-parse';
    final origin = PdfOrigin(widget.card.id, widget.card.source, parsed.$1, parsed.$2);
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
            throw FormatException(status['message'] as String? ?? l10n.studyParseFailed);
          }
          final result = status['result'] as Map;
          if (!mapEquals(origin.json(), PdfOrigin.read(result['origin_anchor'])?.json())) {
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
          final answer = decision = Completer<({bool ok, bool allPages})>();
          final choice = await answer.future;
          if (!choice.ok || !mounted) return;
          final challenge = review!['challenge'];
          setState(() => review = null);
          await api.post('$path/$id', {
            'challenge': challenge,
            if (choice.allPages) 'all_pages': true,
          });
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          review = null;
          runtimeError = e is FormatException && e.message.isNotEmpty ? e.message : l10n.studyParseFailed;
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

  ({String? counter, String label, double? fraction}) _parseProgress(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return (counter: null, label: l10n.studyParseWorking, fraction: null);
    final match = RegExp(r'^(\d+)\s*/\s*(\d+)\s*·\s*(.+)$').firstMatch(trimmed);
    if (match == null) return (counter: null, label: trimmed, fraction: null);
    final done = int.tryParse(match.group(1)!) ?? 0;
    final total = int.tryParse(match.group(2)!) ?? 0;
    final stage = match.group(3)!.trim();
    final fraction = total > 1 && done > 0 ? ((done - 0.5) / total).clamp(0.05, 0.95) : null;
    return (counter: '$done / $total', label: stage.isEmpty ? l10n.studyParseWorking : stage, fraction: fraction);
  }

  String _rangeSummary((int, int) parsed) => parsed.$1 == parsed.$2
      ? l10n.studyParseSummarySingle(parsed.$1)
      : l10n.studyParseSummaryRange(parsed.$1, parsed.$2, parsed.$2 - parsed.$1 + 1);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final request = review;
    final parsed = _parseRange(range.text);
    final rangeError = range.text.trim().isNotEmpty && parsed == null ? l10n.studyParseRange : null;

    Widget body;
    if (request != null) {
      body = _ReviewPanel(key: ValueKey('review-${request['challenge']}'), request: request);
    } else if (busy) {
      final p = _parseProgress(message);
      body = Container(
        key: const ValueKey('running'),
        padding: const EdgeInsets.all(Space.lg),
        decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: Corners.all(Corners.lg)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    p.label,
                    style: tt.titleSmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (p.counter != null) ...[
                  const SizedBox(width: Space.sm),
                  Text(
                    p.counter!,
                    style: tt.labelMedium?.copyWith(
                      color: cs.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: Space.md),
            LinearProgressIndicator(
              value: p.fraction,
              minHeight: 6,
              borderRadius: Corners.all(Corners.full),
            ),
            if (parsed != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                _rangeSummary(parsed),
                style: tt.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ],
        ),
      );
    } else {
      final presets = _presets();
      body = Column(
        key: const ValueKey('setup'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              for (final preset in presets)
                ChoiceChip(
                  showCheckmark: false,
                  visualDensity: VisualDensity.compact,
                  label: Text(
                    preset.label,
                    style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                  ),
                  selected: parsed != null && parsed.$1 == preset.first && parsed.$2 == preset.last,
                  onSelected: (_) => _applyRange(preset.value),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          TextField(
            controller: range,
            textInputAction: TextInputAction.done,
            style: tt.bodyLarge?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            decoration: InputDecoration(
              filled: true,
              fillColor: cs.surfaceContainerHighest.withValues(alpha: .55),
              labelText: l10n.studyParseRange,
              prefixIcon: const Icon(Icons.auto_stories_rounded, size: 18),
              errorText: rangeError,
              errorMaxLines: 2,
              border: OutlineInputBorder(borderRadius: Corners.all(Corners.md), borderSide: BorderSide.none),
              focusedBorder: OutlineInputBorder(
                borderRadius: Corners.all(Corners.md),
                borderSide: BorderSide(color: cs.primary, width: 1.5),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: Corners.all(Corners.md),
                borderSide: BorderSide(color: cs.error, width: 1.2),
              ),
              focusedErrorBorder: OutlineInputBorder(
                borderRadius: Corners.all(Corners.md),
                borderSide: BorderSide(color: cs.error, width: 1.5),
              ),
            ),
            onChanged: (_) => setState(() => runtimeError = null),
            onSubmitted: (_) => start(),
          ),
          if (parsed != null) ...[
            const SizedBox(height: Space.sm),
            Row(
              children: [
                Icon(Icons.check_circle_outline_rounded, size: 15, color: cs.primary),
                const SizedBox(width: Space.xs),
                Expanded(
                  child: Text(
                    _rangeSummary(parsed),
                    style: tt.labelMedium?.copyWith(
                      color: cs.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: Space.sm),
          Text(l10n.studyParseNote, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.45)),
          if (runtimeError != null) ...[
            const SizedBox(height: Space.md),
            Container(
              padding: const EdgeInsets.all(Space.md),
              decoration: BoxDecoration(color: cs.errorContainer, borderRadius: Corners.all(Corners.md)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded, size: 18, color: cs.onErrorContainer),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      runtimeError!,
                      style: tt.bodySmall?.copyWith(color: cs.onErrorContainer, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(Space.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: GlassSurface(
          radius: Corners.xl,
          depth: GlassDepth.float,
          padding: const EdgeInsets.all(Space.xl),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: cs.primaryContainer,
                        borderRadius: Corners.all(Corners.md),
                      ),
                      child: Icon(Icons.document_scanner_rounded, size: 20, color: cs.onPrimaryContainer),
                    ),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l10n.studyConvertMarkdown, style: tt.titleMedium),
                          const SizedBox(height: Space.xxs),
                          Text(
                            '${widget.card.title} · ${l10n.studyParseTotalPages(_pageCount)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: Space.xs),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: l10n.commonClose,
                      onPressed: _cancel,
                      icon: const Icon(Icons.close_rounded, size: 20),
                    ),
                  ],
                ),
                const SizedBox(height: Space.lg),
                AnimatedSize(
                  duration: Motion.durationOf(context, Motion.medium2),
                  curve: Motion.emphasized,
                  alignment: Alignment.topCenter,
                  child: AnimatedSwitcher(
                    duration: Motion.durationOf(context, Motion.short4),
                    switchInCurve: Motion.emphasizedDecelerate,
                    switchOutCurve: Motion.emphasizedAccelerate,
                    child: body,
                  ),
                ),
                const SizedBox(height: Space.xl),
                Builder(
                  builder: (context) {
                    final totalPages = parsed == null ? 1 : parsed.$2 - parsed.$1 + 1;
                    final requestBytes = (request?['bytes'] as num?)?.toInt() ?? 0;
                    final showApproveAll = request != null && (totalPages > 1 || requestBytes == 0);
                    return Wrap(
                      alignment: WrapAlignment.end,
                      spacing: Space.sm,
                      runSpacing: Space.sm,
                      children: [
                        TextButton(onPressed: _cancel, child: Text(l10n.commonCancel)),
                        if (!busy)
                          FilledButton(
                            onPressed: parsed == null ? null : start,
                            child: Text(l10n.studyParseStart),
                          ),
                        if (request != null && showApproveAll) ...[
                          OutlinedButton(
                            onPressed: () => _approve(allPages: false),
                            child: Text(l10n.studyParseApprove),
                          ),
                          FilledButton(
                            onPressed: () => _approve(allPages: true),
                            child: Text(
                              totalPages > 1
                                  ? l10n.studyParseApproveAll(totalPages)
                                  : l10n.studyParseApprovePage,
                            ),
                          ),
                        ] else if (request != null)
                          FilledButton(
                            onPressed: () => _approve(allPages: false),
                            child: Text(l10n.studyParseApprove),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReviewPanel extends StatelessWidget {
  const _ReviewPanel({super.key, required this.request});
  final Map request;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final bytes = (request['bytes'] as num?)?.toInt() ?? 0;
    final mode = '${request['mode'] ?? ''}';
    final modeLabel = switch (mode) {
      'precise' => l10n.mineruModePrecise,
      'flash' => l10n.mineruModeLite,
      _ => mode,
    };
    final destination = '${request['destination'] ?? ''}';
    final uri = Uri.tryParse(destination);
    final isHttps = uri?.scheme == 'https';
    final host = uri?.host.toLowerCase();
    final differentHost =
        bytes > 0 && host != null && host.isNotEmpty && host != 'mineru.net' && !host.endsWith('.mineru.net');

    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: Corners.all(Corners.lg)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                bytes == 0 ? Icons.cloud_outlined : Icons.cloud_upload_rounded,
                size: 20,
                color: cs.primary,
              ),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  bytes == 0 ? l10n.studyParseCloud : l10n.studyParseUpload,
                  style: tt.bodyMedium?.copyWith(height: 1.4),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.md),
          _MetaRow(
            label: l10n.studyParseServiceLabel,
            value: modeLabel.isEmpty ? 'MinerU' : 'MinerU · $modeLabel',
          ),
          const SizedBox(height: Space.xs),
          _MetaRow(label: l10n.studyParsePageLabel, value: l10n.studySourcePage(request['page'])),
          if (bytes > 0) ...[
            const SizedBox(height: Space.xs),
            _MetaRow(label: l10n.studyParseSizeLabel, value: fmtBytes(bytes)),
          ],
          const SizedBox(height: Space.md),
          Text(
            l10n.studyParseDestinationLabel,
            style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
          ),
          const SizedBox(height: Space.xs),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
            decoration: BoxDecoration(
              color: cs.surfaceContainerLowest,
              borderRadius: Corners.all(Corners.md),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    isHttps ? Icons.lock_outline_rounded : Icons.warning_amber_rounded,
                    size: 14,
                    color: isHttps ? cs.primary : cs.error,
                  ),
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  child: SelectableText(
                    destination,
                    style: tt.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: cs.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (differentHost) ...[
            const SizedBox(height: Space.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: cs.onSurfaceVariant),
                const SizedBox(width: Space.xs),
                Expanded(
                  child: Text(
                    l10n.bridgeDifferentUploadHost,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  const _MetaRow({required this.label, required this.value});
  final String label, value;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(label, style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
        ),
        const SizedBox(width: Space.sm),
        Expanded(
          child: Text(
            value,
            style: tt.bodyMedium?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
      ],
    );
  }
}
