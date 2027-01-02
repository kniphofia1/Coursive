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

/// done, unchanged, stale, refused or failed, and the settings that were read
/// or replaced (docs/specs/0061-capability-gateway.md).
typedef OpOutcome = ({String state, String reason, Map<String, Object?>? values});

/// Runs operations and remembers where the user was, for 返回.
abstract final class BotOps {
  /// Whether the last opened page can be left with [back].
  static bool get canGoBack => BotOpHistory.canGoBack;

  /// Whether [op] opened the page [back] would leave (older chips cannot).
  static bool canGoBackFrom(Map<String, Object?> op) => BotOpHistory.canGoBackFrom(op);

  /// Returns what happened. A failure also shows to the learner.
  static Future<OpOutcome> run(BuildContext context, Map<String, Object?> op) async {
    OpOutcome failed(String state, String reason) {
      if (context.mounted) showToast(context, reason, kind: ToastKind.warning);
      return (state: state, reason: reason, values: null);
    }

    switch (op['op']) {
      case 'open':
        if (!_open(context, op)) return failed('refused', l10n.commonFailed);
      case 'player':
        final h = context.read<PlayerHub>().value;
        if (h is! LecturePlayer || (op['lecture_id'] != null && h.lectureId != op['lecture_id'])) {
          return failed('refused', l10n.botNoLecture);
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
          if (execute == null || !await execute(op)) return failed('stale', l10n.studySelectionChanged);
        } catch (_) {
          return failed('failed', l10n.studySelectionChanged);
        }
      case 'prefs':
        final set = (op['set'] as Map?)?.cast<String, Object?>();
        if (set != null && set.isNotEmpty) context.read<UiPrefs>().applyJson(set);
      case 'settings':
        return _settings(context.read<UiPrefs>(), op) ?? failed('failed', l10n.commonFailed);
      default:
        return (state: 'refused', reason: '${op['op']}', values: null);
    }
    return (state: 'done', reason: '', values: null);
  }

  /// Reads the settings named in `read`, or replaces those in `set` and
  /// returns what they were. With `expected`, an undo, a setting that has
  /// another value by now stays and is returned instead.
  static OpOutcome? _settings(UiPrefs prefs, Map<String, Object?> op) {
    final now = prefs.toJson();
    if (op['read'] case final List<Object?> keys) {
      return (state: 'done', reason: '', values: {for (final key in keys) '$key': now[key]});
    }
    final set = (op['set'] as Map).cast<String, Object?>();
    final expected = (op['expected'] as Map?)?.cast<String, Object?>();
    final change = <String, Object?>{}, kept = <String, Object?>{};
    for (final MapEntry(:key, :value) in set.entries) {
      if (now[key] == value) continue;
      final mine = expected == null || now[key] == expected[key];
      (mine ? change : kept)[key] = value;
    }
    final before = {for (final key in change.keys) key: now[key]};
    if (change.isNotEmpty && !prefs.applyJson(change)) return null;
    return (
      state: change.isEmpty ? 'unchanged' : 'done',
      reason: '',
      values: expected == null ? before : {for (final key in kept.keys) key: now[key]},
    );
  }

  static bool _open(BuildContext context, Map<String, Object?> op) {
    final target = '${op['target']}';
    BotOpHistory.beginOpen(op);
    final tab = _tabTargets[target];
    // Tabs sit under full-screen routes (the compact assistant, a sheet, the
    // player): close them so the page shows, as the chat's buttons do.
    if (tab != null || const {'course', 'note', 'sources', 'lms'}.contains(target)) {
      rootNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    }
    if (tab != null) {
      ShellNav.goTo(tab);
      final day = DateTime.tryParse('${op['day'] ?? ''}');
      if (target == 'schedule' && day != null) context.read<ScheduleFocus>().value = day;
      final section = op['section'];
      if (target == 'settings' && section is String) context.read<SettingsFocus>().value = section;
      return true;
    }
    void pushTab(int t, Widget page) {
      ShellNav.push(t, page);
      BotOpHistory.recordPushedTab(t);
    }

    void pushRoot(Widget page) {
      rootNavigatorKey.currentState?.push(MaterialPageRoute<void>(builder: (_) => page));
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
      default:
        return false;
    }
    return true;
  }

  /// Leaves the page the bot opened and returns to the tab the user was on.
  static void back() => BotOpHistory.back();
}
