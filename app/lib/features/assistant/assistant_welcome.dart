import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../theme/tokens.dart';
import 'assistant_controller.dart';
import 'bot_avatar.dart';
import 'bot_page.dart';
import '../../l10n/l10n.dart';

Widget assistantWelcome(
  BuildContext context,
  AssistantController a,
  ValueChanged<String> choose,
) {
  final cs = Theme.of(context).colorScheme;
  final tt = Theme.of(context).textTheme;
  final screen = context.watch<ScreenContext>().value;
  final inPlayer = context.watch<PlayerHub>().value != null;
  final isBot = a.view == 'bot';
  final course = a.pendingCourse ?? a.course;
  final downloading = context.select<AppState, bool>(
    (app) => app.activeJobCount > 0,
  );
  final connected = context.select<AppState, bool>(
    (app) => app.plugins.any(
      (p) =>
          p.enabled &&
          p.available &&
          p.sources.any(
            (s) => s.signedIn && !s.capabilities.contains('url_import'),
          ),
    ),
  );
  final suggestions = [
    if (downloading) l10n.suggestPauseDownloads,
    if (connected && isBot && (screen['course_id'] ?? '').isNotEmpty)
      l10n.suggestDownloadRecent,
    if (inPlayer && isBot) l10n.suggestSpeed,
    if (inPlayer && !isBot) ...[
      l10n.suggestSummarizeLecture,
      l10n.suggestReviewNotes,
      l10n.suggestConceptElsewhere,
    ],
    if (!inPlayer && !isBot && course != null) ...[
      l10n.suggestCourseRecent,
      if (connected) l10n.suggestUnwatched,
      l10n.suggestQuizCourse,
    ],
    if (!isBot && connected && course == null) l10n.suggestRecentUnwatched,
    l10n.suggestMaterialSummary,
    l10n.suggestCanvasQuiz,
    l10n.suggestStudyPlan,
    if (isBot) l10n.suggestRemember else l10n.suggestWhatCanYouDo,
    if (isBot) l10n.suggestBiggerText else l10n.suggestSearchMidterm,
  ];
  final (title, body) = isBot
      ? (l10n.botIntroTitle(a.botName), l10n.botIntroBody)
      : course != null
      ? (
          l10n.courseAssistantTitle(
            course.title.isEmpty
                ? l10n.commonCourses
                : l10n.courseTitleQuoted(course.title),
          ),
          l10n.courseAssistantIntro(a.botName),
        )
      : (l10n.chatWelcomeTitle, l10n.chatWelcomeBody);
  return ListView(
    padding: const EdgeInsets.all(Space.xl),
    children: [
      const SizedBox(height: Space.lg),
      Center(
        child: isBot
            ? GestureDetector(
                onTap: () => Navigator.of(
                  context,
                  rootNavigator: true,
                ).push(MaterialPageRoute(builder: (_) => const BotPage())),
                child: BotAvatar(
                  size: 112,
                  shape: a.botShape,
                  color: a.botColor,
                  mood: a.mood,
                ),
              )
            : Container(
                width: 72,
                height: 72,
                decoration: ShapeDecoration(
                  color: course != null
                      ? cs.secondaryContainer
                      : cs.tertiaryContainer,
                  shape: const StarBorder(
                    points: 6,
                    innerRadiusRatio: 0.72,
                    pointRounding: 0.6,
                    valleyRounding: 0.4,
                  ),
                ),
                child: Icon(
                  course != null
                      ? Icons.school_rounded
                      : Icons.auto_awesome_rounded,
                  color: course != null
                      ? cs.onSecondaryContainer
                      : cs.onTertiaryContainer,
                  size: 30,
                ),
              ),
      ),
      const SizedBox(height: Space.lg),
      Text(title, style: tt.headlineSmall, textAlign: TextAlign.center),
      const SizedBox(height: Space.xs),
      Text(
        body,
        style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
        textAlign: TextAlign.center,
      ),
      if (!isBot &&
          course == null &&
          (screen['course_id'] ?? '').isNotEmpty) ...[
        const SizedBox(height: Space.md),
        Center(
          child: FilledButton.tonalIcon(
            onPressed: () => a.openCourseAgent(
              screen['course_id']!,
              screen['course'] ?? '',
              fresh: true,
            ),
            icon: const Icon(Icons.school_outlined, size: 18),
            label: Text(
              l10n.chatSwitchCourse(screen['course'] ?? l10n.chatCurrentCourse),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
      const SizedBox(height: Space.xl),
      for (final s in suggestions.take(isBot ? 4 : 5))
        Padding(
          padding: const EdgeInsets.only(bottom: Space.sm),
          child: Material(
            color: cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(Corners.lg),
            child: InkWell(
              borderRadius: BorderRadius.circular(Corners.lg),
              onTap: () {
                choose(s);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.lg,
                  vertical: Space.md,
                ),
                child: Row(
                  children: [
                    Expanded(child: Text(s, style: tt.bodyMedium)),
                    Icon(
                      Icons.north_east_rounded,
                      size: 16,
                      color: cs.onSurfaceVariant,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
