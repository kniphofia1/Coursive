import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import 'assistant_controller.dart';

/// How the host presents the resident assistant.
enum AssistantPlacement { docked, fullscreen, embedded }

typedef AssistantViewBuilder = Widget Function(AssistantPlacement placement);

Widget buildAssistantView(BuildContext context, AssistantPlacement placement) =>
    context.read<AssistantViewBuilder>()(placement);

/// Opens the assistant: docks it on wide windows, full screen on phones.
void openAssistantPanel(BuildContext context) {
  if (context.sizeClass.index >= SizeClass.expanded.index) {
    context.read<UiPrefs>().update((p) => p.assistantDocked = true);
    return;
  }
  Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (context) => Scaffold(
        body: SafeArea(
          child: buildAssistantView(context, AssistantPlacement.fullscreen),
        ),
      ),
    ),
  );
}

/// Opens a course's agent in the assistant (the course page's 课程助手).
Future<void> openCourseAssistant(
  BuildContext context,
  String courseId,
  String title,
) async {
  final a = context.read<AssistantController>();
  openAssistantPanel(context);
  await a.openCourseAgent(courseId, title);
}

/// Shows the assistant over the current screen on the root navigator.
Future<void> showAssistantSheet(BuildContext context) {
  return showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.85,
      child: buildAssistantView(context, AssistantPlacement.embedded),
    ),
  );
}

/// Sends [prompt] to the assistant and shows it in a sheet over the current
/// screen, so the student keeps their place.
Future<void> askInSheet(BuildContext context, String prompt) async {
  final a = context.read<AssistantController>();
  if (!a.ready || a.busy) {
    showToast(
      context,
      a.busy ? l10n.quizAssistantBusy : l10n.quizAssistantNotReady,
    );
    return;
  }
  unawaited(a.send(prompt));
  await showAssistantSheet(context);
}
