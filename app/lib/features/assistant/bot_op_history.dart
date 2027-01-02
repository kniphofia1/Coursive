import 'package:flutter/foundation.dart';

import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';

final kOpenTargets = <String, String>{
  'home': l10n.screenHome,
  'courses': l10n.commonCourses,
  'course': l10n.commonCourses,
  'lecture': l10n.commonLecture,
  'canvas': l10n.studyOpenCanvas,
  'note': l10n.commonNotes,
  'schedule': l10n.commonSchedule,
  'downloads': l10n.commonDownload,
  'library': l10n.screenLibrary,
  'sources': l10n.sourcesTitle,
  'lms': l10n.lmsTitle,
  'tasks': l10n.commonScheduledTasks,
  'plugins': l10n.commonPlugins,
  'settings': l10n.commonSettings,
  'activity': l10n.commonActivity,
  'usage': l10n.commonUsage,
  'bot': 'Bot',
};

/// A short label for an operation's chip.
String appOpLabel(Map<String, Object?> op) => switch (op['op']) {
  'open' => l10n.botOpened((kOpenTargets[op['target']] ?? op['target']) as Object),
  'player' => switch (op['action']) {
    'play' => l10n.botResumed,
    'pause' => l10n.botPaused,
    'seek' => l10n.botSeeked,
    _ => l10n.botRateSet(op['rate'] as Object),
  },
  _ => '${op['label'] ?? l10n.commonDone}',
};

/// Navigation history for app operations, kept separate from screen builders.
abstract final class BotOpHistory {
  static int? _backTab;
  static int? _pushedTab;
  static bool _rootPushed = false;
  static Map<String, Object?>? _lastOpen;

  static bool get canGoBack => _backTab != null;

  static bool canGoBackFrom(Map<String, Object?> op) => canGoBack && mapEquals(_target(op), _lastOpen);

  /// The operation without what its chip adds.
  static Map<String, Object?> _target(Map<String, Object?> op) =>
      Map.of(op)..removeWhere((key, _) => const {'label', 'ran', 'proposal_id'}.contains(key));

  static void beginOpen(Map<String, Object?> op) {
    _lastOpen = _target(op);
    _backTab = ShellNav.current;
    _pushedTab = null;
    _rootPushed = false;
  }

  static void recordPushedTab(int tab) => _pushedTab = tab;

  static void recordRootPushed() => _rootPushed = true;

  static void back() {
    final tab = _backTab;
    if (tab == null) return;
    if (_rootPushed) rootNavigatorKey.currentState?.maybePop();
    if (_pushedTab != null) ShellNav.pop(_pushedTab!);
    if (tab != ShellNav.current) ShellNav.goTo(tab);
    _backTab = null;
    _pushedTab = null;
    _rootPushed = false;
    _lastOpen = null;
  }
}
