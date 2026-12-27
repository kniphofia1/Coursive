import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';
import '../../widgets/coursive_markdown.dart';
import '../library/markdown_material.dart';
import '../library/canvas_navigation.dart';
import '../player/player_page.dart';

/// Canvas card, transcript, note and courseware matches from /api/unified-search. With a
/// canvas or pack, matches from other courses fold under one heading.
class UnifiedResults extends StatefulWidget {
  const UnifiedResults({
    super.key,
    required this.api,
    required this.query,
    this.hasCourseMatches = false,
    this.canvas,
    this.pack,
  });
  final bool hasCourseMatches;
  final Api api;
  final String query;
  final String? canvas, pack;
  @override
  State<UnifiedResults> createState() => _UnifiedResultsState();
}

class _UnifiedResultsState extends State<UnifiedResults> {
  List<Map> hits = [];
  Object? error;
  bool loading = false;
  int version = 0;
  Timer? debounce;
  @override
  void initState() {
    super.initState();
    schedule();
  }

  @override
  void didUpdateWidget(UnifiedResults old) {
    super.didUpdateWidget(old);
    if (old.api != widget.api ||
        old.query != widget.query ||
        old.canvas != widget.canvas ||
        old.pack != widget.pack) {
      schedule();
    }
  }

  void schedule() {
    final token = ++version;
    debounce?.cancel();
    hits = [];
    error = null;
    loading = widget.query.trim().isNotEmpty;
    if (!loading) return;
    debounce = Timer(const Duration(milliseconds: 180), () async {
      try {
        final rows = (await widget.api.unifiedSearch(
          widget.query,
          canvasId: widget.canvas,
          packId: widget.pack,
        ) as List).cast<Map>();
        if (mounted && token == version) {
          setState(() {
            hits = rows;
            loading = false;
          });
        }
      } catch (e) {
        if (mounted && token == version) {
          setState(() {
            error = e;
            loading = false;
          });
        }
      }
    });
  }

  @override
  void dispose() {
    debounce?.cancel();
    super.dispose();
  }

  void open(Map h) async {
    switch (h['kind']) {
      case 'card':
        final canvas = h['canvas_id'] as String;
        final summary = await widget.api.canvasSummary(canvas);
        if (mounted) await openCanvasSummary(context, summary, initialCardId:h['card_id'] as String?);
      case 'note':
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => MarkdownMaterialPage.note(h['note_id']),
          ),
        );
      case 'transcript':
        seekOrOpenMs(context, h['lecture_id'], h['start_ms'] as int? ?? 0);
      case 'courseware':
        openLibraryFile(context, h['path']);
    }
  }

  Widget row(Map h) {
    final (icon, kind) = switch (h['kind']) {
      'card' => (
        Icons.gesture,
        l10n.searchKindCard(h['canvas_title'] as String? ?? ''),
      ),
      'transcript' => (Icons.subtitles_outlined, l10n.searchKindTranscript),
      'note' => (Icons.edit_note, l10n.searchKindNote),
      _ => (Icons.description_outlined, l10n.searchKindCourseware),
    };
    final path = (h['path'] as String? ?? '').replaceAll('\\', '/');
    final filename = path.split('/').last;
    final snippet = (h['snippet'] as String? ?? '').trim();
    return ListTile(
      leading: Icon(icon),
      title: Text(
        h['title'] as String? ?? '',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Chip(
            label: Text(
              h['kind'] == 'courseware' && filename.isNotEmpty
                  ? filename
                  : kind,
              overflow: TextOverflow.ellipsis,
            ),
            visualDensity: VisualDensity.compact,
          ),
          if (snippet.isNotEmpty)
            Text(snippet, maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
      onTap: () => open(h),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null) {
      return ErrorState(
        error: UserFacingError(l10n.shelfSearchFailed),
        onRetry: () => setState(schedule),
      );
    }
    if (hits.isEmpty && widget.hasCourseMatches) return const SizedBox.shrink();
    if (hits.isEmpty) return Center(child: Text(l10n.readerNoMatches));
    final scoped = widget.canvas != null || widget.pack != null;
    return ListView(
      children: [
        for (final h in hits)
          if (!scoped || h['tier'] != 4) row(h),
        if (scoped && hits.any((h) => h['tier'] == 4))
          ExpansionTile(
            title: Text(l10n.searchOtherCourses),
            children: [
              for (final h in hits)
                if (h['tier'] == 4) row(h),
            ],
          ),
      ],
    );
  }
}
