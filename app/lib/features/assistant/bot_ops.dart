import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/shell_navigation.dart';
import '../../theme/prefs.dart';
import '../../widgets/states.dart';
import '../activity/activity_page.dart';
import '../courses/course_page.dart';
import '../library/markdown_material.dart';
import '../lms/lms_page.dart';
import '../player/lecture_player.dart';
import '../player/player_page.dart';
import '../schedule/schedule_store.dart';
import '../settings/settings_focus.dart';
import '../sources/sources_page.dart';
import '../usage/usage_page.dart';
import 'bot_op_history.dart';
import 'bot_page.dart';
import '../../l10n/l10n.dart';
export 'bot_op_history.dart';

// The app side of the bot operating the app (details.app of its tools,
// docs/specs/0007-resident-bot-and-course-agents.md): navigation, the open
// player and preferences.

const _tabTargets = {
  'home': Tabs.home,
  'courses': Tabs.courses,
  'schedule': Tabs.schedule,
  'downloads': Tabs.downloads,
  'library': Tabs.library,
  'tasks': Tabs.tasks,
  'plugins': Tabs.plugins,
  'settings': Tabs.settings,
};

/// Runs operations and remembers where the user was, for 返回.
abstract final class BotOps {
  /// Whether the last opened page can be left with [back].
  static bool get canGoBack => BotOpHistory.canGoBack;

  /// Whether [op] opened the page [back] would leave (older chips cannot).
  static bool canGoBackFrom(Map<String, dynamic> op) => BotOpHistory.canGoBackFrom(op);

  static Future<void> run(BuildContext context, Map<String, dynamic> op) async {
    switch (op['op']) {
      case 'open':
        _open(context, op);
      case 'player':
        final h = context.read<PlayerHub>().value;
        if (h is! LecturePlayer || (op['lecture_id'] != null && h.lectureId != op['lecture_id'])) {
          showToast(context, l10n.botNoLecture, kind: ToastKind.warning);
          return;
        }
        switch (op['action']) {
          case 'play':
            await h.play();
          case 'pause':
            await h.pause();
          case 'seek':
            h.seekTo((((op['seconds'] as num?) ?? 0) * 1000).round());
          case 'speed':
            h.setRate(((op['rate'] as num?) ?? 1).toDouble());
        }
      case 'canvas':
        final player = context.read<PlayerHub>().value;
        final execute = player is LecturePlayer ? player.canvasCommand : null;
        try {
          final completed = execute != null && await execute(op);
          if (!completed && context.mounted) showToast(context, l10n.studySelectionChanged, kind: ToastKind.warning);
        } catch (_) {
          if (context.mounted) showToast(context, l10n.studySelectionChanged, kind: ToastKind.warning);
        }
      case 'prefs':
        final set = (op['set'] as Map?)?.cast<String, dynamic>();
        if (set != null && set.isNotEmpty) context.read<UiPrefs>().applyJson(set);
    }
  }

  static void _open(BuildContext context, Map<String, dynamic> op) {
    final target = '${op['target']}';
    BotOpHistory.beginOpen(op);
    final tab = _tabTargets[target];
    // Tabs sit under full-screen routes (the compact assistant, a sheet, the
    // player): close them so the page shows, as the chat's buttons do.
    if (tab != null || const {'course', 'note', 'sources', 'lms'}.contains(target)) rootNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    if (tab != null) {
      ShellNav.goTo(tab);
      final day = DateTime.tryParse('${op['day'] ?? ''}');
      if (target == 'schedule' && day != null) context.read<ScheduleFocus>().value = day;
      final section = op['section'];
      if (target == 'settings' && section is String) context.read<SettingsFocus>().value = section;
      return;
    }
    void pushTab(int t, Widget page) {
      ShellNav.push(t, page);
      BotOpHistory.recordPushedTab(t);
    }

    void pushRoot(Widget page) {
      rootNavigatorKey.currentState?.push(MaterialPageRoute(builder: (_) => page));
      BotOpHistory.recordRootPushed();
    }

    switch (target) {
      case 'course':
        pushTab(Tabs.courses, CoursePage(courseId: '${op['course_id']}'));
      case 'note':
        pushTab(Tabs.library, MarkdownMaterialPage.note('${op['note_id']}'));
      case 'sources':
        pushTab(Tabs.courses, const SourcesPage());
      case 'lms':
        pushTab(Tabs.courses, const LmsPage());
      case 'lecture':
        final t = (op['t'] as num?)?.round();
        pushRoot(PlayerPage(lectureId: '${op['lecture_id']}', startMs: t == null ? null : t * 1000));
      case 'canvas':
        pushRoot(PlayerPage(lectureId: '${op['lecture_id']}', canvasCardId: ''));
      case 'activity':
        pushRoot(const ActivityPage());
      case 'usage':
        pushRoot(const UsagePage());
      case 'bot':
        pushRoot(const BotPage());
    }
  }

  /// Leaves the page the bot opened and returns to the tab the user was on.
  static void back() => BotOpHistory.back();
}
