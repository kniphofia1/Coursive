import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/plugins.dart';
import '../../theme/tokens.dart';
import '../../widgets/loading.dart';
import '../../widgets/plugin_glyph.dart';
import '../assistant/assistant_controller.dart';
import '../../l10n/l10n.dart';

final _toolLabels = {
  'app_guide': (l10n.toolHelp, Icons.menu_book_outlined),
  'current_context': (l10n.toolCurrentContext, Icons.visibility_outlined),
  'list_courses': (l10n.toolListCourses, Icons.school_outlined),
  'list_lectures': (l10n.toolListLectures, Icons.event_note_outlined),
  'read_transcript': (l10n.toolReadTranscript, Icons.subject_rounded),
  'lecture_info': (l10n.toolLectureDetail, Icons.info_outline_rounded),
  'search_library': (l10n.toolSearchLibrary, Icons.manage_search_rounded),
  'list_notes': (l10n.toolListNotes, Icons.notes_rounded),
  'read_note': (l10n.toolReadNote, Icons.description_outlined),
  'save_note': (l10n.toolSaveNote, Icons.save_outlined),
  'suggest_actions': (l10n.toolPrepare, Icons.touch_app_outlined),
  'find_tools': (l10n.toolFindTools, Icons.extension_outlined),
  'mark_schedule': (l10n.toolMarkSchedule, Icons.event_available_outlined),
  'list_schedule': (l10n.toolListSchedule, Icons.event_note_outlined),
  'update_schedule': (l10n.toolEditSchedule, Icons.edit_calendar_outlined),
  'read_timeline': (l10n.toolReadOutline, Icons.view_timeline_outlined),
  'generate_timeline': (l10n.outlineGenerate, Icons.view_timeline_outlined),
  'save_timeline': (l10n.toolSaveOutline, Icons.view_timeline_outlined),
  'list_courseware': (l10n.toolListCourseware, Icons.folder_open_outlined),
  'read_courseware': (l10n.toolReadCourseware, Icons.article_outlined),
  'search_courseware': (l10n.toolSearchCourseware, Icons.plagiarism_outlined),
  'list_course_files': (l10n.toolListCourseware, Icons.folder_open_outlined),
  'read_course_file': (l10n.toolReadCourseware, Icons.article_outlined),
  'organize_course_files': (l10n.toolOrganizeCourses, Icons.drive_file_move_outlined),
  'view_slides': (l10n.toolListSlides, Icons.slideshow_outlined),
  'view_images': (l10n.toolViewImage, Icons.image_outlined),
  'create_quiz': (l10n.toolCreateQuiz, Icons.quiz_outlined),
  'list_quizzes': (l10n.toolListQuizzes, Icons.quiz_outlined),
  'read_quiz_results': (l10n.toolReadAttempts, Icons.fact_check_outlined),
  'open_page': (l10n.toolOpenPage, Icons.open_in_new_rounded),
  'player': (l10n.toolControlPlayer, Icons.smart_display_outlined),
  'read_settings': (l10n.toolReadSettings, Icons.tune_rounded),
  'change_settings': (l10n.toolChangeSettings, Icons.tune_rounded),
  'list_downloads': (l10n.toolListDownloads, Icons.downloading_rounded),
  'manage_downloads': (l10n.toolManageDownloads, Icons.downloading_rounded),
  'download': (l10n.toolDownload, Icons.download_outlined),
  'delete_files': (l10n.toolPrepareDelete, Icons.delete_sweep_outlined),
  'manage_course': (l10n.toolOrganizeCourses, Icons.school_outlined),
  'sync_courses': (l10n.toolSyncCourses, Icons.sync_rounded),
  'create_task': (l10n.toolCreateTask, Icons.schedule_rounded),
  'propose_task': (l10n.toolCreateTask, Icons.schedule_rounded), // before spec 0016
  'toggle_plugin': (l10n.toolTogglePlugin, Icons.extension_outlined),
  'memory_list': (l10n.toolListMemory, Icons.psychology_alt_outlined),
  'memory_read': (l10n.toolRecall, Icons.psychology_alt_outlined),
  'memory_write': (l10n.toolRemember, Icons.edit_note_rounded),
  'memory_edit': (l10n.toolEditMemory, Icons.edit_note_rounded),
  'memory_append': (l10n.toolRemember, Icons.edit_note_rounded),
  'memory_delete': (l10n.toolForget, Icons.auto_delete_outlined),
};

class AssistantThinkingBlock extends StatefulWidget {
  const AssistantThinkingBlock({super.key, required this.block, required this.live});
  final ChatBlock block;
  final bool live;
  @override
  State<AssistantThinkingBlock> createState() => _ThinkingBlockState();
}

class _ThinkingBlockState extends State<AssistantThinkingBlock> {
  bool? _open;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final open = _open ?? widget.live;
    return AnimatedContainer(
      duration: Motion.durationOf(context, Motion.medium2),
      curve: Motion.emphasized,
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh.withValues(alpha: open ? 1 : 0.6),
        borderRadius: BorderRadius.circular(Corners.lg),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(Corners.lg),
            onTap: () => setState(() => _open = !open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  widget.live
                      ? const ExpressiveLoader(size: 16)
                      : Icon(Icons.psychology_outlined, size: 16, color: cs.onSurfaceVariant),
                  const SizedBox(width: Space.sm),
                  Text(
                    widget.live ? l10n.chatThinkingNow : l10n.chatThinkingProcess,
                    style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  const SizedBox(width: 4),
                  AnimatedRotation(
                    turns: open ? 0.5 : 0,
                    duration: Motion.durationOf(context, Motion.medium1),
                    child: Icon(Icons.expand_more_rounded, size: 18, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: Motion.durationOf(context, Motion.medium2),
            curve: Motion.emphasized,
            alignment: Alignment.topCenter,
            child: open
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.md),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: SingleChildScrollView(
                        reverse: widget.live,
                        child: Text(
                          widget.block.text.trim(),
                          style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.6),
                        ),
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class ChatToolCard extends StatefulWidget {
  const ChatToolCard({super.key, required this.block});
  final ChatBlock block;
  @override
  State<ChatToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends State<ChatToolCard> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final plugins = context.watch<PluginStore>();
    final plugin = plugins.toolPlugin(b.name);
    final (label, icon) =
        _toolLabels[b.name] ??
        (plugin != null
            ? ('${plugin['title']} · ${plugins.toolLabel(b.name) ?? b.name}', pluginIcon(plugin['icon']))
            : (b.name, Icons.build_outlined));
    final args = b.args == null ? '' : const JsonEncoder.withIndent('  ').convert(b.args);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(Corners.full),
          onTap: () => setState(() => _open = !_open),
          child: AnimatedContainer(
            duration: Motion.durationOf(context, Motion.medium1),
            padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 6),
            decoration: BoxDecoration(
              color: b.error
                  ? cs.errorContainer
                  : cs.secondaryContainer.withValues(alpha: b.running ? 1 : 0.55),
              borderRadius: BorderRadius.circular(Corners.full),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                b.running
                    ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(
                        b.error ? Icons.error_outline_rounded : icon,
                        size: 15,
                        color: b.error ? cs.onErrorContainer : cs.onSecondaryContainer,
                      ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: tt.labelMedium?.copyWith(
                    color: b.error ? cs.onErrorContainer : cs.onSecondaryContainer,
                  ),
                ),
                if (b.ms > 0)
                  Text(
                    ' · ${b.ms < 1000 ? '${b.ms}ms' : '${(b.ms / 1000).toStringAsFixed(1)}s'}',
                    style: tt.labelSmall?.copyWith(color: cs.onSecondaryContainer.withValues(alpha: 0.7)),
                  ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: Motion.durationOf(context, Motion.medium2),
          curve: Motion.emphasized,
          alignment: Alignment.topLeft,
          child: _open
              ? Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: Space.xs),
                  padding: const EdgeInsets.all(Space.md),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(Corners.md),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (args.isNotEmpty && args != '{}') ...[
                        Text(l10n.toolArgs, style: tt.labelSmall?.copyWith(color: cs.primary)),
                        Text(args, style: tt.bodySmall?.copyWith(fontFamily: 'monospace')),
                        const SizedBox(height: Space.sm),
                      ],
                      if (b.result.isNotEmpty) ...[
                        Text(l10n.toolResult, style: tt.labelSmall?.copyWith(color: cs.primary)),
                        Text(
                          b.result,
                          style: tt.bodySmall?.copyWith(fontFamily: 'monospace'),
                          maxLines: 30,
                          overflow: TextOverflow.fade,
                        ),
                      ],
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// Chapters the assistant generated, each one a jump into the recording.

class ChatActivityCard extends StatelessWidget {
  const ChatActivityCard({
    super.key,
    required this.rows,
    required this.pending,
    required this.open,
    required this.onToggle,
  });
  final List<Map> rows;
  final bool pending, open;
  final VoidCallback? onToggle;
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ActionChip(
          avatar: const Icon(Icons.manage_search, size: 16),
          onPressed: onToggle,
          label: Text(
            pending
                ? '${rows.last['summary']}…'
                : l10n.workspaceSteps(rows.where((r) => r['status'] == 'done').length),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (open)
          for (final row in rows)
            Row(
              children: [
                Icon(switch (row['status']) {
                  'done' => Icons.check,
                  'failed' => Icons.error_outline,
                  _ => Icons.more_horiz,
                }, size: 14),
                const SizedBox(width: Space.xs),
                Expanded(child: Text('${row['summary']}', style: Theme.of(context).textTheme.bodySmall)),
              ],
            ),
      ],
    );
  }
}
