import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import 'assistant_controller.dart';
import 'assistant_presentation.dart';
import 'assistant_scope.dart';
import 'bot_avatar.dart';
import 'bot_page.dart';
import '../../l10n/l10n.dart';
import 'assistant_controls.dart';

class AssistantNavigation {
  const AssistantNavigation(this.placement, this.history, this.changeHistory);
  final AssistantPlacement placement;
  final bool history;
  final ValueChanged<bool> changeHistory;
  Widget header(BuildContext context, AssistantController a) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final isBot = a.view == 'bot';
    final course = a.course ?? a.pendingCourse;
    final screen =
        context.watch<ScreenContext?>()?.value ?? const <String, String>{};
    // One course at a time: the open conversation's, else the one on screen,
    // else the course agent last left for the bot.
    final screenCourse =
        (screen['course_id'] ?? '').isNotEmpty &&
            (screen['course'] ?? '').isNotEmpty
        ? (id: screen['course_id']!, title: screen['course']!)
        : null;
    final scopeCourse = isBot ? screenCourse ?? a.recentCourse : course;
    final status = !isBot && course != null && !a.busy
        ? l10n.courseAssistant
        : kBotMoodLabels[a.mood]!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.sm,
        Space.sm,
        Space.sm,
        Space.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(width: Space.xs),
              Tooltip(
                message: '${a.botName} · ${kBotMoodLabels[a.mood]}',
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => Navigator.of(
                    context,
                    rootNavigator: true,
                  ).push(MaterialPageRoute(builder: (_) => const BotPage())),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.xs),
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        BotAvatar(
                          size: 36,
                          shape: a.botShape,
                          color: a.botColor,
                          mood: a.mood,
                        ),
                        // A course badge while the bot talks as a course's agent.
                        Positioned(
                          right: -3,
                          bottom: -3,
                          child: AnimatedScale(
                            scale: !isBot && course != null ? 1 : 0,
                            duration: Motion.durationOf(
                              context,
                              Motion.medium4,
                            ),
                            curve: Curves.easeOutBack,
                            child: Container(
                              padding: const EdgeInsets.all(2.5),
                              decoration: ShapeDecoration(
                                color: cs.secondaryContainer,
                                shape: CircleBorder(
                                  side: BorderSide(
                                    color: cs.surfaceContainerLow,
                                    width: 2,
                                  ),
                                ),
                              ),
                              child: Icon(
                                Icons.school_rounded,
                                size: 11,
                                color: cs.onSecondaryContainer,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Space.xs),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(Corners.sm),
                  onTap: () => Navigator.of(
                    context,
                    rootNavigator: true,
                  ).push(MaterialPageRoute(builder: (_) => const BotPage())),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.xs,
                      vertical: 2,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          a.botName,
                          style: tt.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        AnimatedSwitcher(
                          duration: Motion.durationOf(context, Motion.medium2),
                          layoutBuilder: (current, previous) => Stack(
                            alignment: Alignment.centerLeft,
                            children: [...previous, ?current],
                          ),
                          child: Text(
                            status,
                            key: ValueKey(status),
                            style: tt.labelMedium?.copyWith(
                              color: a.busy ? cs.primary : cs.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (a.sessionId != null)
                IconButton(
                  tooltip: l10n.chatRefresh,
                  onPressed: a.busy || a.loadingSession
                      ? null
                      : () => a.openSession(a.sessionId!),
                  icon: const Icon(Icons.refresh),
                ),
              IconButton(
                tooltip: l10n.chatAllSessions,
                isSelected: history,
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  changeHistory(!history);
                  if (!history) a.refreshSessions();
                },
                icon: const Icon(Icons.history_rounded),
              ),
              IconButton(
                tooltip: l10n.chatNewSession,
                visualDensity: VisualDensity.compact,
                onPressed: a.busy
                    ? null
                    : () {
                        changeHistory(false);
                        a.newChat();
                      },
                icon: const Icon(Icons.add_comment_outlined),
              ),
              if (placement != AssistantPlacement.embedded)
                IconButton(
                  tooltip: placement == AssistantPlacement.docked
                      ? l10n.commonCollapse
                      : l10n.commonClose,
                  onPressed: () {
                    if (placement == AssistantPlacement.docked) {
                      context.read<UiPrefs>().update(
                        (p) => p.assistantDocked = false,
                      );
                    } else {
                      Navigator.of(context).maybePop();
                    }
                  },
                  icon: Icon(
                    placement == AssistantPlacement.docked
                        ? Icons.last_page_rounded
                        : Icons.close_rounded,
                    color: cs.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          const SizedBox(height: Space.xs),
          Row(
            children: [
              const SizedBox(width: Space.sm),
              if (!isBot || scopeCourse != null)
                // A cap rather than a flex share, so the model chip keeps the rest.
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 240),
                  child: Padding(
                    padding: const EdgeInsets.only(right: Space.sm),
                    child: AssistantScopeSwitch(
                      key: const ValueKey('assistant-scope'),
                      onBot: isBot,
                      bot: (
                        leading: const Icon(Icons.auto_awesome_rounded),
                        label: a.botName,
                        tooltip: l10n.assistantScopeBot(a.botName),
                        onTap: a.busy ? null : a.showBot,
                      ),
                      other: scopeCourse == null
                          ? (
                              leading: const Icon(
                                Icons.chat_bubble_outline_rounded,
                              ),
                              label: l10n.assistantScopeChat,
                              tooltip: l10n.assistantScopeChat,
                              onTap: null,
                            )
                          : (
                              leading: const Icon(Icons.school_rounded),
                              label: scopeCourse.title.isEmpty
                                  ? l10n.courseAssistant
                                  : scopeCourse.title,
                              tooltip: l10n.assistantLauncherCourse(
                                scopeCourse.title,
                              ),
                              onTap: a.busy
                                  ? null
                                  : () => a.openCourseAgent(
                                      scopeCourse.id,
                                      scopeCourse.title,
                                    ),
                            ),
                    ),
                  ),
                ),
              Flexible(child: AssistantModelChip(a: a)),
              if (a.stats?['context'] is Map) AssistantContextMeter(a: a),
            ],
          ),
        ],
      ),
    );
  }

  Widget historyPanel(BuildContext context, AssistantController a) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Material(
      color: cs.surfaceContainerHigh,
      elevation: 2,
      borderRadius: const BorderRadius.horizontal(
        right: Radius.circular(Corners.xl),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.lg,
              Space.md,
              Space.sm,
              Space.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(l10n.chatAllSessions, style: tt.titleSmall),
                ),
                IconButton(
                  onPressed: () => changeHistory(false),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          Expanded(child: _sessionList(context, a)),
        ],
      ),
    );
  }

  /// Course agents grouped by course, then other chats and scheduled runs.
  Widget _sessionList(BuildContext context, AssistantController a) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final groups = <String, List<ChatSession>>{};
    for (final s in a.sessions) {
      final g = switch (s.kind) {
        'course' => s.course.isEmpty ? l10n.courseAssistant : s.course,
        'task' => l10n.commonScheduledTasks,
        _ => l10n.chatOtherSessions,
      };
      groups.putIfAbsent(g, () => []).add(s);
    }
    final order = [
      ...groups.keys.where(
        (k) => k != l10n.chatOtherSessions && k != l10n.commonScheduledTasks,
      ),
      if (groups.containsKey(l10n.chatOtherSessions)) l10n.chatOtherSessions,
      if (groups.containsKey(l10n.commonScheduledTasks))
        l10n.commonScheduledTasks,
    ];
    if (order.isEmpty) {
      return Center(
        child: Text(
          l10n.chatNoSessions,
          style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      children: [
        for (final g in order) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.md,
              Space.md,
              Space.xs,
            ),
            child: Text(
              g,
              style: tt.labelLarge?.copyWith(color: cs.primary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          for (final s in groups[g]!) _sessionTile(context, a, s),
        ],
      ],
    );
  }

  Widget _sessionTile(
    BuildContext context,
    AssistantController a,
    ChatSession s,
  ) {
    final cs = Theme.of(context).colorScheme;
    final on = s.id == a.sessionId;
    return ListTile(
      selected: on,
      selectedTileColor: cs.secondaryContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Corners.full),
      ),
      title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(l10n.chatSessionMeta(fmtRelative(s.modified), s.messages)),
      trailing: s.kind == 'bot'
          ? null
          : IconButton(
              icon: const Icon(Icons.delete_outline_rounded, size: 20),
              tooltip: l10n.commonDelete,
              onPressed: () => a.deleteSession(s.id),
            ),
      onTap: () {
        a.openSession(s.id);
        changeHistory(false);
      },
    );
  }
}
