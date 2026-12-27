import '../study_canvas/reading_glow.dart' show ReadingOrb, ReadingShimmer;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/loading.dart';
import '../../widgets/user_avatar.dart';
import '../plugins/plugin_views.dart';
import '../practice/quiz.dart';
import '../practice/quiz_models.dart';
import '../schedule/schedule_widgets.dart';
import '../assistant/assistant_controller.dart';
import '../assistant/bot_op_history.dart';
import 'chat_approval_card.dart';
import '../../l10n/l10n.dart';
import 'chat_cards.dart';
import 'drawer_failure.dart';
import 'chat_tool_card.dart';
import 'assistant_actions.dart';

import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../../core/app_state.dart';
import '../../core/profile.dart';
import '../../widgets/reading_selection_menu.dart';
import '../settings/models_page.dart' show showModelPicker;
import '../study_canvas/study_citations.dart';
import '../study_canvas/study_document.dart';
import '../study_canvas/study_conversation_widgets.dart';
import 'chat_session_adapter.dart';
import 'chat_turn_actions.dart';
import 'chat_citations.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';

class ChatMessageView extends StatelessWidget {
  const ChatMessageView({super.key, required this.model, required this.busy, this.attachments});
  final ChatMessageModel model;
  final bool busy;
  final Widget? attachments;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final prefs = context.watch<UiPrefs?>();
    final turn = model.turn ?? const {};
    final links = model.links;
    final question = model.question ?? '';
    final turnId = model.id;
    final pending = model.streaming;
    final answer = model.blocks.where((b) => b.kind == 'text').map((b) => b.text).join('\n\n');
    final state = '${turn['state'] ?? ''}';
    final thinkingOpen = links?.thinkingOpen ?? false;
    final onAction = model.onAction;
    final msg = model.assistant;
    final card = links?.onFollowup != null;
    final owner = links?.owner;
    final drawer = links?.regenerate != null;
    final userBubble = _Question(question: question, turn: turn);
    final thinking =
        '${turn['thinking'] ?? (turn['result'] is Map ? (turn['result'] as Map)['thinking'] : null) ?? ''}'
            .trim();
    final thinkingMs =
        (turn['thinking_ms'] ?? (turn['result'] is Map ? (turn['result'] as Map)['thinking_ms'] : null))
            as num?;
    final showThinking = thinking.isNotEmpty && (prefs?.showThinking ?? true);

    final children = <Widget>[
      if (model.activities.isNotEmpty && links != null)
        ChatActivityCard(
          rows: model.activities,
          pending: pending,
          open: links.activityOpen,
          onToggle: links.toggleActivity,
        ),
      if (showThinking && links?.toggleThinking != null)
        Container(
          key: ValueKey('drawer-thinking-$turnId'),
          margin: const EdgeInsets.only(bottom: Space.xs),
          decoration: fabricSurface(context, radius: Corners.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(Corners.md),
                onTap: links?.toggleThinking,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
                  child: Row(
                    children: [
                      Icon(Icons.psychology_outlined, size: 16, color: cs.onSurfaceVariant),
                      const SizedBox(width: Space.xs),
                      Expanded(
                        child: Text(
                          pending && answer.isEmpty
                              ? l10n.drawerThinking
                              : (thinkingMs != null && thinkingMs >= 500
                                    ? l10n.drawerThoughtFor(math.max(1, (thinkingMs / 1000).round()))
                                    : l10n.drawerThoughtProcess),
                          style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                        ),
                      ),
                      Icon(
                        thinkingOpen ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
              if (thinkingOpen)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.sm),
                  child: Text(
                    thinking,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.45),
                  ),
                ),
            ],
          ),
        ),
    ];
    // Bare timestamps refer to the lecture the turn's tools worked on, else the open player.
    var ctxLecture = '';
    for (final b in model.blocks) {
      var a = b.args;
      if (a is String) {
        a = a.startsWith('{')
            ? (() {
                try {
                  return jsonDecode(a as String);
                } catch (_) {
                  return null;
                }
              })()
            : null;
      }
      if (b.kind == 'tool' && a is Map && a['lecture_id'] != null) {
        ctxLecture = '${a['lecture_id']}';
      }
    }
    // A valid inline reference takes the place of its automatic tool card.
    // Keep the approval, undo and tool history controls in the host.
    late final inline = {
      for (final part in model.blocks
          .where((b) => b.kind == 'text')
          .expand((b) => fabricBlocks(b.text))
          .take(maxFabricBlocks))
        ?part.reference,
    };
    bool referenced(String kind, Object? id) =>
        id is String && answer.contains('ui:ref') && inline.contains((kind, id));
    final fabricIndex = FabricIndex();
    for (var i = 0; i < model.blocks.length; i++) {
      final b = model.blocks[i];
      final live = pending && i == model.blocks.length - 1;
      switch (b.kind) {
        case 'thinking':
          if ((prefs?.showThinking ?? true) && b.text.trim().isNotEmpty) {
            children.add(AssistantThinkingBlock(block: b, live: live));
          }
        case 'tool':
          if (onAction == null) break;
          children.add(ChatToolCard(block: b));
          if (b.actions.isNotEmpty) {
            children.add(AssistantActions(actions: b.actions, onAction: onAction));
          }
          final d = b.details;
          final op = b.appOp;
          if (op != null && !b.error) children.add(_appChip(context, b, op));
          final proposal = b.proposal;
          if (proposal != null) {
            final a = context.read<AssistantController>();
            children.add(
              ChatApprovalCard(
                key: ValueKey(proposal['id']),
                proposal: proposal,
                onApply: () => a.applyProposal(b),
                onDismiss: () => a.dismissProposal(b),
                onUndo: () => a.undoProposal(b),
              ),
            );
          }
          final result = d?['result'] as Map?;
          if (result?['note_id'] is String && result?['card_id'] is String) {
            children.add(
              AssistantActions(
                actions: [
                  {'kind': 'open_note', 'label': l10n.commonNotes, 'note_id': result!['note_id']},
                  {
                    'kind': 'open_canvas',
                    'label': l10n.studyOpenCanvas,
                    'lecture_id': result['lecture_id'],
                    'card_id': result['card_id'],
                  },
                ],
                onAction: onAction,
              ),
            );
          }
          if ((result?['item'] ?? d?['schedule']) is Map && b.name == 'mark_schedule') {
            final item = (result?['item'] ?? d?['schedule']) as Map;
            children.add(
              ScheduleChatCard(
                data: item.cast<String, dynamic>(),
                duplicate: (result?['duplicate'] ?? d?['duplicate']) == true,
              ),
            );
          }
          if (b.name == 'view_slides' && d?['slides'] is List) {
            children.add(
              AssistantSlideStrip(
                lectureId: '${d!['lecture_id'] ?? ''}',
                slides: [for (final x in d['slides'] as List) (x as num).toInt()],
                mode: '${d['mode'] ?? ''}',
              ),
            );
          }
          if (b.name == 'create_quiz' && (result?['quiz'] ?? d?['quiz']) is Map) {
            final q = Quiz(((result?['quiz'] ?? d?['quiz']) as Map).cast<String, dynamic>());
            if (!referenced('quiz', q.id)) {
              children.add(QuizCard(key: ValueKey(q.id), quiz: q, live: true));
            }
          }
          if (b.name == 'save_note' && (result?['note'] ?? d?['note']) is Map) {
            final note = (result?['note'] ?? d?['note']) as Map;
            children.add(AssistantNoteCard(note: note.cast<String, dynamic>(), onAction: onAction));
          }
          final view = d?['view'];
          if (view is Map && !referenced('plugin', b.id) && !referenced('plugin', view['id'])) {
            children.add(PluginView(view: view.cast<String, dynamic>()));
          }
          final timeline = result?['timeline'] ?? d?['timeline'];
          if (timeline is List && timeline.isNotEmpty &&
              !referenced('timeline', result?['lecture_id'] ?? d?['lecture_id'])) {
            children.add(
              AssistantOutlineCard(
                lectureId: '${result?['lecture_id'] ?? d?['lecture_id'] ?? ''}',
                chapters: jsonList(timeline),
                onAction: onAction,
              ),
            );
          }
        default:
          if (b.text.isNotEmpty) {
            children.add(ChatCitations(model: model, text: b.text, lecture: ctxLecture, live: live, fabricPrefix: fabricIndex.preceding,
              fabricRepeats: model.blocks.length == 1 ? const {} : fabricIndex.add(b.text)));
          }
      }
    }
    if (pending && (model.blocks.isEmpty || model.status != null)) {
      final label = Text(
        model.status ?? (drawer ? l10n.drawerBusy : l10n.chatThinking),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      );
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: Row(
            children: [
              if (card) const ReadingOrb() else const ExpressiveLoader(size: 22),
              const SizedBox(width: Space.sm),
              Flexible(
                child: card ? ReadingShimmer(active: true, color: cs.onSurfaceVariant, child: label) : label,
              ),
            ],
          ),
        ),
      );
    }
    children.addAll([
      if (drawer && pending && answer.isNotEmpty)
        Padding(
          key: const ValueKey('drawer-generating'),
          padding: const EdgeInsets.only(top: Space.xxs, bottom: Space.xxs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ExpressiveLoader(size: 16),
              const SizedBox(width: Space.xs),
              Text(l10n.drawerGenerating, style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant)),
            ],
          ),
        ),
      if (links?.enableVisuals != null)
        if (turn['result'] case {'recovery_action': {'type': final String type}})
          ActionChip(
            label: Text(type == 'enable_visuals' ? l10n.workspaceEnableRetry : l10n.workspaceConfigureVision),
            onPressed: busy
                ? null
                : () async {
                    if (type == 'enable_visuals') {
                      links!.enableVisuals!();
                      await links.regenerate!();
                    } else {
                      await showModelPicker(context);
                    }
                  },
          ),
      if (turn['result'] case {'quiz': final Map quiz}) ...[
        if (quiz['undone'] != true && !referenced('quiz', quiz['quiz_id']))
          QuizCard(
            quiz: Quiz({'id': quiz['quiz_id'], 'title': quiz['title'], 'count': quiz['count']}),
            dense: true,
          ),
        if (quiz['undone'] != true)
          TextButton(
            onPressed: links?.undoQuiz == null ? null : () => links!.undoQuiz!(quiz),
            child: Text(l10n.workspaceUndo),
          )
        else
          Text(l10n.commonUndone),
      ],
      if (turn['result'] case {'canvas_receipt': final Map receipt})
        if (drawer) ChatReceipt(owner: owner!, receipt: receipt),
      if (state == 'pending')
        Text(l10n.studyLegacyOperations, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
    ]);
    if (model.error != null && (model.error!.isNotEmpty || card)) {
      children.add(
        Container(
          margin: const EdgeInsets.only(top: Space.sm),
          padding: const EdgeInsets.all(Space.md),
          decoration: BoxDecoration(
            color: cs.errorContainer,
            borderRadius: BorderRadius.circular(Corners.md),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, size: 18, color: cs.onErrorContainer),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  model.error!.isEmpty ? l10n.studyTurnInterrupted
                      : drawer ? drawerFailure(model.error!) : model.error!,
                  style: tt.bodySmall?.copyWith(color: cs.onErrorContainer),
                ),
              ),
              if (links?.retry != null)
                TextButton(onPressed: busy ? null : links?.retry, child: Text(l10n.studyTurnRetry)),
            ],
          ),
        ),
      );
    }
    if (msg != null && !pending) {
      children.add(AssistantTurnActions(key: ObjectKey(msg), reply: msg, user: model.user));
    }
    if (!drawer && (!pending || card) && links?.branch != null) children.add(ChatTurnActions.branch(links!.branch!));
    if (drawer && !pending) {
      final review = studyAnswerNeedsDraft(turn);
      final binding = links!.binding;
      final style = IconButton.styleFrom(
        minimumSize: const Size.square(36),
        fixedSize: const Size.square(36),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        foregroundColor: cs.onSurfaceVariant,
        iconSize: 17,
        padding: EdgeInsets.zero,
      );
      if (answer.isNotEmpty || state == 'error' || state == 'cancelled' || links.branch != null) {
        children.add(
          Wrap(
            key: ValueKey('drawer-message-actions-$turnId'),
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (links.branch case final branch?) ChatTurnActions.branch(branch),
              if (answer.isNotEmpty)
                IconButton(
                  style: style,
                  tooltip: l10n.commonCopy,
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: studyPlainAnswer(answer)));
                    links.copied?.call();
                  },
                  icon: const Icon(Icons.copy_rounded),
                ),
              if (answer.isNotEmpty &&
                  state == 'done' &&
                  turn['result']?['canvas_receipt'] == null &&
                  turn['result']?['quiz'] == null)
                IconButton(
                  style: style,
                  tooltip: review ? l10n.drawerReview : l10n.drawerPaste,
                  onPressed: links.keep,
                  icon: Icon(review ? Icons.preview_outlined : Icons.note_add_outlined),
                ),
              if (question.isNotEmpty)
                IconButton(
                  key: ValueKey('drawer-regenerate-$turnId'),
                  style: style,
                  tooltip: state == 'error' ? l10n.drawerRetry : l10n.drawerRegenerate,
                  onPressed: (busy || binding) ? null : links.regenerate,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              if (answer.isNotEmpty && state == 'done')
                PopupMenuButton<String>(
                  tooltip: l10n.drawerCorrection,
                  style: style,
                  icon: const Icon(Icons.bookmark_add_outlined),
                  onSelected: links.correct,
                  itemBuilder: (_) => [
                    for (final pair in [('canvas', l10n.drawerCanvas), ('course', l10n.drawerCourse)])
                      PopupMenuItem(value: pair.$1, child: Text('${l10n.drawerCorrection} · ${pair.$2}')),
                  ],
                ),
            ],
          ),
        );
      }
    }
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final child in children)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs),
            child: child,
          ),
      ],
    );
    final response = Container(
      key: links?.answerAnchor,
      margin: const EdgeInsets.symmetric(vertical: Space.sm),
      padding: prefs?.chatBubbles == true || card
          ? const EdgeInsets.fromLTRB(Space.md, Space.md, Space.md, Space.xs)
          : null,
      decoration: prefs?.chatBubbles == true || card
          ? BoxDecoration(
              color: cs.surfaceContainer,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(Corners.sm),
                topRight: Radius.circular(Corners.xl),
                bottomLeft: Radius.circular(Corners.xl),
                bottomRight: Radius.circular(Corners.xl),
              ),
            )
          : null,
      child: card ? SelectionArea(contextMenuBuilder: readingSelectionMenu, child: content) : content,
    );
    final body = Column(
      key: drawer
          ? ValueKey('drawer-turn-$turnId')
          : turnId.isNotEmpty
          ? ValueKey(turnId)
          : null,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (model.question != null) KeyedSubtree(key: links?.anchor, child: userBubble),
        if (owner != null && (turn['attachments'] as List? ?? const []).isNotEmpty)
          Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.xs,
            runSpacing: Space.xs,
            children: [
              for (final shot in (turn['attachments'] as List).whereType<Map>())
                CanvasShot(
                  key: ValueKey('study-turn-shot-${shot['id']}'),
                  image: NetworkImage(owner.attachmentUrl('${shot['id']}')),
                ),
            ],
          ),
        ?attachments,
        if (children.isNotEmpty || (links?.minimumHeight ?? 0) > 0)
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: links?.minimumHeight ?? 0),
            child: Align(alignment: Alignment.topLeft, child: response),
          ),
      ],
    );
    return card ? SelectionArea(child: body) : body;
  }
}

class _Question extends StatelessWidget {
  const _Question({required this.question, required this.turn});
  final String question;
  final Map turn;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final archivedChips = (turn['chips'] as List? ?? []).whereType<Map>().toList();
    final archivedQuotes = [
      for (final c in archivedChips)
        if (chipQuoteSnippet(c, maxChars: 120).isNotEmpty) chipQuoteSnippet(c, maxChars: 120),
    ];
    final hasUserAvatar = context.watch<UserProfile?>() != null && context.watch<AppState?>() != null;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        Flexible(
          child: Container(
            margin: const EdgeInsets.only(top: Space.md, bottom: Space.sm, left: Space.xxl),
            padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
            decoration: BoxDecoration(
              color: cs.primaryContainer,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(Corners.xl),
                topRight: Radius.circular(Corners.xl),
                bottomLeft: Radius.circular(Corners.xl),
                bottomRight: Radius.circular(Corners.sm),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (archivedChips.isNotEmpty) ...[
                  Wrap(
                    spacing: Space.xs,
                    runSpacing: Space.xs,
                    children: [
                      for (final c in archivedChips)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
                          decoration: BoxDecoration(
                            color: cs.surface.withValues(alpha: 0.45),
                            borderRadius: BorderRadius.circular(Corners.full),
                          ),
                          child: Text(
                            '${c['label']}',
                            style: tt.labelSmall?.copyWith(color: cs.onPrimaryContainer),
                          ),
                        ),
                    ],
                  ),
                  if (archivedQuotes.isNotEmpty) ...[
                    const SizedBox(height: Space.xs),
                    for (final q in archivedQuotes)
                      Container(
                        margin: const EdgeInsets.only(bottom: Space.xxs),
                        padding: const EdgeInsets.only(left: Space.sm),
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(color: cs.onPrimaryContainer.withValues(alpha: 0.35), width: Space.xxs),
                          ),
                        ),
                        child: Text(
                          '“$q”',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onPrimaryContainer.withValues(alpha: 0.82),
                            height: 1.35,
                          ),
                        ),
                      ),
                  ],
                  const SizedBox(height: Space.xs),
                ],
                Text(question, style: tt.bodyMedium?.copyWith(color: cs.onPrimaryContainer, height: 1.5)),
              ],
            ),
          ),
        ),
        if (hasUserAvatar)
          const Padding(
            padding: EdgeInsets.only(left: Space.sm, bottom: Space.sm),
            child: UserAvatar(size: 28),
          ),
      ],
    );
  }
}

String chipQuoteSnippet(Map chip, {int maxChars = 36}) {
  final anchor = chip['anchor'];
  final raw = (chip['quote'] ?? (anchor is Map ? anchor['quote'] : null) ?? '')
      .toString()
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (raw.isEmpty) return '';
  final chars = raw.characters;
  if (chars.length <= maxChars) return raw;
  return '${chars.take(maxChars)}…';
}

Widget _appChip(BuildContext context, ChatBlock b, Map<String, dynamic> op) {
  final a = context.read<AssistantController>();
  final undoable = '${op['proposal_id'] ?? ''}'.isNotEmpty;
  final icon = switch (op['op']) {
    'open' => Icons.open_in_new_rounded,
    'player' => Icons.smart_display_outlined,
    _ => Icons.check_circle_outline_rounded,
  };
  return AppOpChip(
    label: appOpLabel(op),
    icon: icon,
    done: op['undone'] == true,
    actionLabel: op['op'] == 'open' ? l10n.commonBack : l10n.commonUndo,
    doneLabel: op['op'] == 'open' ? l10n.toolReturned : l10n.commonUndone,
    onAction: op['op'] == 'open'
        ? (BotOpHistory.canGoBackFrom(op) ? () async => BotOpHistory.back() : null)
        : undoable
        ? () => a.undoApplied(b)
        : null,
  );
}
