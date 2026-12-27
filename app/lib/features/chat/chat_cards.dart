import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/reference_navigation.dart';
import '../../theme/tokens.dart';
import '../../widgets/horizontal_scroller.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import '../../widgets/states.dart';
import '../../core/study_reference.dart';
import '../../widgets/coursive_markdown.dart';
import '../../l10n/l10n.dart';

class AssistantOutlineCard extends StatelessWidget {
  const AssistantOutlineCard({
    super.key,
    required this.lectureId,
    required this.chapters,
    required this.onAction,
  });
  final String lectureId;
  final List chapters;
  final ValueChanged<Map<String, dynamic>> onAction;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Space.xs),
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Corners.xl),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.sm),
            child: Text(
              l10n.chatOutlineChapters(chapters.length),
              style: tt.labelLarge?.copyWith(color: cs.primary),
            ),
          ),
          for (final c in chapters.whereType<Map>())
            InkWell(
              onTap: () => onAction({
                'kind': 'seek',
                'lecture_id': lectureId,
                'seconds': ((c['start_ms'] as num?) ?? 0) ~/ 1000,
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 56,
                      child: Text(
                        fmtClock(((c['start_ms'] as num?) ?? 0).toInt()),
                        style: tt.labelMedium?.copyWith(
                          color: cs.primary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          height: 1.6,
                        ),
                      ),
                    ),
                    Expanded(child: Text('${c['title'] ?? ''}', style: tt.bodyMedium)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Thumbnails of the slides the assistant looked at.
class AssistantSlideStrip extends StatelessWidget {
  const AssistantSlideStrip({super.key, required this.lectureId, required this.slides, required this.mode});
  final String lectureId;
  final List<int> slides;
  final String mode;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final api = context.read<AppState>().api;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          height: 72,
          child: HorizontalScroller(
            fade: true,
            builder: (c) => ListView.separated(
              controller: c,
              scrollDirection: Axis.horizontal,
              itemCount: slides.length,
              separatorBuilder: (_, _) => const SizedBox(width: Space.sm),
              itemBuilder: (context, i) => Tooltip(
                message: l10n.chatSlideRef(slides[i]),
                child: InkWell(
                  borderRadius: BorderRadius.circular(Corners.md),
                  onTap: () => openRef(context, SlideRef(lectureId, slides[i]), lectureId: lectureId),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Corners.md),
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: Image.network(
                        slideImageUrl(api.baseUrl, api.token, lectureId, slides[i]),
                        fit: BoxFit.cover,
                        cacheHeight: 144,
                        errorBuilder: (_, _, _) => ColoredBox(
                          color: cs.surfaceContainerHighest,
                          child: const Icon(Icons.broken_image_outlined, size: 18),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (mode == 'described' || mode == 'unavailable')
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: Text(
              mode == 'described' ? l10n.chatVisionTranscribed : l10n.chatVisionUnavailable,
              style: tt.labelSmall?.copyWith(color: mode == 'unavailable' ? cs.error : cs.onSurfaceVariant),
            ),
          ),
      ],
    );
  }
}

/// A note the assistant saved, opening the reader.
class AssistantNoteCard extends StatelessWidget {
  const AssistantNoteCard({super.key, required this.note, required this.onAction});
  final Map<String, dynamic> note;
  final ValueChanged<Map<String, dynamic>> onAction;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.secondaryContainer,
      borderRadius: BorderRadius.circular(Corners.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onAction({'kind': 'open_note', 'note_id': note['id']}),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.md, Space.md),
          child: Row(
            children: [
              Icon(Icons.menu_book_rounded, color: cs.onSecondaryContainer),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${note['title'] ?? l10n.commonNotes}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleSmall?.copyWith(color: cs.onSecondaryContainer),
                    ),
                    Text(
                      l10n.chatSavedToLibrary,
                      style: tt.bodySmall?.copyWith(color: cs.onSecondaryContainer.withValues(alpha: 0.8)),
                    ),
                  ],
                ),
              ),
              Icon(Icons.arrow_forward_rounded, color: cs.onSecondaryContainer),
            ],
          ),
        ),
      ),
    );
  }
}

class AssistantActions extends StatelessWidget {
  const AssistantActions({super.key, required this.actions, required this.onAction});
  final List<Map<String, dynamic>> actions;
  final ValueChanged<Map<String, dynamic>> onAction;
  @override
  Widget build(BuildContext context) {
    IconData icon(String k) => switch (k) {
      'seek' => Icons.play_circle_outline_rounded,
      'open_lecture' => Icons.ondemand_video_rounded,
      'open_course' => Icons.school_outlined,
      'open_note' => Icons.description_outlined,
      'download' => Icons.download_outlined,
      'open_schedule' => Icons.event_note_outlined,
      _ => Icons.touch_app_outlined,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Wrap(
        spacing: Space.sm,
        runSpacing: Space.sm,
        children: [
          for (final a in actions)
            FilledButton.tonalIcon(
              onPressed: () => onAction(a),
              icon: Icon(icon('${a['kind']}'), size: 18),
              label: Text(
                '${a['label'] ?? ''}${a['kind'] == 'seek' && a['seconds'] != null ? ' · ${fmtClock(((a['seconds'] as num) * 1000).round())}' : ''}',
              ),
            ),
        ],
      ),
    );
  }
}

class AssistantCodeBlock extends StatelessWidget {
  const AssistantCodeBlock({super.key, required this.lang, required this.code});
  final String lang, code;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: Space.xs),
      decoration: fabricSurface(context, radius: Corners.md),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.md, Space.xxs, Space.xxs, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    lang.isEmpty ? l10n.drawerCode : lang,
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: l10n.commonCopy,
                  visualDensity: VisualDensity.compact,
                  iconSize: 16,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: code));
                    showToast(context, l10n.chatCodeCopied, kind: ToastKind.success);
                  },
                  icon: const Icon(Icons.copy_rounded),
                ),
              ],
            ),
          ),
          HorizontalScroller(
            buttons: false,
            builder: (c) => SizedBox(
              width: double.infinity,
              child: SingleChildScrollView(
                controller: c,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.md),
                child: Text(code, style: tt.bodySmall?.copyWith(fontFamily: 'monospace', height: 1.5)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
