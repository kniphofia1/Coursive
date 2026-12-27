import 'canvas_config.dart';
import 'drawer_composer.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'study_ink_preview.dart';
import 'study_audio.dart' show DrawerVoice;
import 'canvas_ports.dart';
import 'study_ui_fabric_bridge.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../assistant/assistant_aurora.dart' show AssistantLiveText, AuroraEdge;
import '../assistant/assistant_controller.dart';
import '../assistant/attachment_composer.dart';
import '../assistant/bot_avatar.dart' show BotAvatar, BotMood, kBotMoodLabels, kDefaultBotShape;
import '../assistant/bot_page.dart' show BotPage;
import '../chat/chat_session_adapter.dart';
import '../chat/shared_chat_surface.dart';
import '../settings/model_picker.dart' show showModelPicker;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../chat/chat_message_view.dart' show chipQuoteSnippet, ChatMessageView;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'study_attachment.dart';
import 'study_card.dart';
import 'study_citations.dart';
import 'study_document.dart';

mixin CanvasDrawerView<W extends StatefulWidget> on CanvasDrawerBase<W> {
  final liveReply = ValueNotifier<int>(0);

  Widget _dropZone(Widget child) => DragTarget<StudySelectionDrop>(
    onAcceptWithDetails: (drop) => owner.transfer.acceptSnapshot(drop.data),
    builder: (_, _, _) => Focus(
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.escape) {
          dismiss();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: child,
    ),
  );

  BotMood _botMood(AssistantController? assistant) {
    if (busy) return BotMood.thinking;
    return assistant?.mood ?? BotMood.idle;
  }

  // Keep widget tests free of an infinite ticker while animating live in-app.
  bool _animate(BuildContext context) =>
      !(const bool.fromEnvironment('FLUTTER_TEST') ||
          (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST'))) &&
      !MediaQuery.disableAnimationsOf(context);

  Widget _botAvatar(
    BuildContext context,
    AssistantController? assistant, {
    required double size,
    bool followPointer = true,
  }) => BotAvatar(
    size: size,
    shape: assistant?.botShape ?? kDefaultBotShape,
    color: assistant?.botColor ?? 'theme',
    mood: _botMood(assistant),
    animate: _animate(context),
    followPointer: followPointer,
  );

  void _openBotPage(BuildContext context, AssistantController? assistant) {
    if (assistant == null) return;
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(builder: (_) => const BotPage()));
  }

  /// The collapsed drawer: the mascot in the same glass capsule as the app's
  /// assistant launcher, saying what it does while it answers.
  Widget _collapsedPill(BuildContext context, AssistantController? assistant) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final name = assistant?.botName ?? l10n.drawerTitle;
    final mood = _botMood(assistant);
    final live = busy && _animate(context);
    final label = busy ? l10n.assistantLauncherStatus(name, kBotMoodLabels[mood]!) : name;
    return Semantics(
      button: true,
      label: l10n.botMoodLabel(name, kBotMoodLabels[mood]!),
      child: Tooltip(
        message: name,
        child: SizedBox(
          height: CanvasChromeBase.topBarHeight,
          child: AuroraEdge(
            active: live,
            strong: busy,
            child: GlassSurface(
              key: const ValueKey('drawer-capsule'),
              radius: Corners.full,
              depth: GlassDepth.float,
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: open,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.md, 0),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _botAvatar(context, assistant, size: 24, followPointer: false),
                        const SizedBox(width: Space.sm),
                        AnimatedSize(
                          duration: Motion.durationOf(context, Motion.medium2),
                          curve: Motion.emphasized,
                          alignment: Alignment.centerLeft,
                          child: AssistantLiveText(
                            label,
                            live: live,
                            style: tt.labelLarge?.copyWith(color: cs.primary, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _header(BuildContext context, AssistantController? assistant) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final name = assistant?.botName ?? l10n.drawerCompactName;
    final style = IconButton.styleFrom(
      fixedSize: const Size.square(36),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.zero,
      iconSize: 18,
      foregroundColor: cs.onSurfaceVariant,
    );
    return SizedBox(
      key: const ValueKey('drawer-header'),
      height: 46,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm),
        child: Row(
          children: [
            Tooltip(
              message: name,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: assistant == null ? null : () => _openBotPage(context, assistant),
                child: SizedBox.square(
                  dimension: 36,
                  child: Center(child: _botAvatar(context, assistant, size: 24)),
                ),
              ),
            ),
            const SizedBox(width: Space.xs),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 80),
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
            ),
            Expanded(
              child: assistant == null
                  ? const SizedBox.shrink()
                  : Tooltip(
                      message: '${l10n.drawerOpenModel} · ${assistant.modelLabel}',
                      child: InkWell(
                        key: const ValueKey('assistant-model-picker'),
                        borderRadius: Corners.all(Corners.md),
                        onTap: busy
                            ? null
                            : () async {
                                await assistant.loadModels();
                                if (context.mounted) await showModelPicker(context);
                              },
                        child: SizedBox(
                          height: 36,
                          child: Row(
                            children: [
                              const SizedBox(width: Space.sm),
                              Flexible(
                                child: Text(
                                  assistant.modelLabel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: busy ? theme.disabledColor : cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.expand_more,
                                size: 18,
                                color: busy ? theme.disabledColor : cs.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
            IconButton(
              key: const ValueKey('drawer-new-chat'),
              tooltip: l10n.drawerNewChat,
              style: style,
              onPressed: (!busy && binding == 0 && (turns.isNotEmpty || copied.isNotEmpty))
                  ? () => _confirmNewChat(context)
                  : null,
              icon: const Icon(Icons.add_comment_outlined),
            ),
            PopupMenuButton<String>(
              key: const ValueKey('drawer-more'),
              tooltip: l10n.commonMore,
              style: style,
              icon: const Icon(Icons.more_horiz),
              onSelected: (value) {
                if (value == 'pin') {
                  togglePin();
                } else {
                  shortcutAction(value);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'pin', child: Text(pinned ? l10n.drawerUnpin : l10n.drawerPin)),
                const PopupMenuDivider(),
                PopupMenuItem(value: 'manage', child: Text(l10n.drawerManageShortcuts)),
                PopupMenuItem(value: 'reset', child: Text(l10n.drawerDefaults)),
                CheckedPopupMenuItem(
                  value: shortcutsHidden ? 'show' : 'hide',
                  checked: !shortcutsHidden,
                  child: Text(l10n.drawerShowShortcuts),
                ),
              ],
            ),
            IconButton(
              tooltip: l10n.drawerClose,
              style: style,
              onPressed: dismiss,
              icon: const Icon(Icons.last_page_rounded),
            ),
          ],
        ),
      ),
    );
  }

  Widget _welcome(BuildContext context, AssistantController? assistant) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final name = assistant?.botName ?? l10n.drawerTitle;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.xxl, Space.lg, Space.lg),
      child: Column(
        children: [
          GestureDetector(
            onTap: assistant == null ? null : () => _openBotPage(context, assistant),
            child: _botAvatar(context, assistant, size: 88),
          ),
          const SizedBox(height: Space.lg),
          Text(
            name,
            style: tt.titleLarge?.copyWith(fontWeight: FontWeight.w600),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: Space.xs),
          Text(
            l10n.drawerEmpty,
            style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  CanvasConversationAdapter get _sessionAdapter => _adapter();
  CanvasConversationAdapter _adapter({Map? tail, double height = 0}) => CanvasConversationAdapter(
    bind: (raw, newest) {
      final turn = raw as Map<String, dynamic>;
      final id = turn['id'] as String;
      final open = thinkingExpanded[id] ?? false;
      return CanvasTurnLinks(
        owner.chatActions,
        anchor: turnKey(id),
        prefill: (s) => input.text = s,
        pinBlock: turn['state'] != 'done'
            ? null
            : (block, state) => owner.drawer.keepDrawerBlock(turn, session, block, state),
        minimumHeight: identical(raw, tail) && id == anchorTurnId ? height : 0,
        thinkingOpen: open,
        binding: binding > 0,
        branch: turns.contains(turn) ? versionControls(turn) : null,
        activityOpen: activityExpanded.contains(id),
        toggleActivity: () => toggleActivity(id),
        toggleThinking: () => toggleThinking(id, open),
        enableVisuals: () => setVisuals(true),
        copied: () => owner.toast(l10n.commonCopied, kind: ToastKind.success),
        keep: () => owner.drawer.keepDrawerTurn(turn, session),
        correct: (scope) => owner.drawer.drawerSignal(
          'explicit_correction',
          id,
          session: session,
          summary: '${turn['question'] ?? ''}',
          scope: scope,
        ),
        regenerate: () => regenerate(turn),
        cite: owner.drawer.drawerCitation,
        undoQuiz: (quiz) => undoQuiz(turn, quiz),
      );
    },
    api: api,
    thread: session,
    core: core,
    canvas: canvas,
    turns: [...turns, ...copied],
    busy: busy,
    send: (text, retry) =>
        send(preset: retry == null ? null : text, retryTurn: retry?.cast<String, dynamic>()),
    cancel: stop,
    remove: detachFile,
  );
  Widget _composer(BuildContext context, BoxConstraints box) => SharedChatComposer(
    session: _sessionAdapter,
    input: input,
    place: owner.bars.placeChatCards,
    child: _chatInput(context, box),
  );
  Widget _modeMenu(BuildContext context) {
    final theme = Theme.of(context);
    final labels = {
      'chat': l10n.skillChat,
      'handout': l10n.skillHandout,
      'socratic': l10n.skillSocratic,
      'propose': l10n.skillPropose,
      'quiz': l10n.skillQuiz,
    };
    final label = studyMode == 'propose' ? l10n.drawerCompactDraft : labels[studyMode]!;
    return PopupMenuButton<String>(
      key: const ValueKey('study-skills'),
      enabled: !busy,
      tooltip: '${l10n.builtinSkills} · ${labels[studyMode]}',
      borderRadius: Corners.all(Corners.full),
      onSelected: (value) {
        switch (value) {
          case 'visual':
            setVisuals(!visuals);
          case 'delivery':
            toggleDelivery();
          case 'capture':
            owner.drawer.startConversation(allowImages: true);
          default:
            selectStudyMode(value);
        }
      },
      itemBuilder: (_) => [
        for (final e in labels.entries)
          CheckedPopupMenuItem(value: e.key, checked: studyMode == e.key, child: Text(e.value)),
        const PopupMenuDivider(),
        CheckedPopupMenuItem(
          key: const ValueKey('drawer-visuals'),
          value: 'visual',
          checked: visuals,
          child: Text(l10n.drawerSee),
        ),
        if (studyMode == 'propose')
          CheckedPopupMenuItem(value: 'delivery', checked: autoApply, child: Text(l10n.drawerApply)),
        if (owner.edits.regionSelection != null && snapshots.isEmpty)
          PopupMenuItem(value: 'capture', child: Text(l10n.drawerCapture)),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: Container(
          height: 28,
          decoration: fabricSurface(context, radius: Corners.full),
          padding: const EdgeInsets.only(left: Space.md, right: Space.xs),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(color: busy ? theme.disabledColor : null),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(Icons.arrow_drop_down, size: 18, color: busy ? theme.disabledColor : null),
            ],
          ),
        ),
      ),
    );
  }

  Widget _references(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant);
    Widget reference(Map chip, {bool ambient = false}) {
      final title = '${chip['label'] ?? ''}';
      final quote = chipQuoteSnippet(chip, maxChars: 26);
      final label = ambient
          ? '${l10n.workspaceCurrentView} · $title'
          : quote.isEmpty
          ? title
          : '“$quote” · $title';
      return InputChip(
        key: ambient ? const ValueKey('drawer-ambient-focus') : ValueKey('drawer-reference-${chip['id']}'),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        side: BorderSide.none,
        shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
        backgroundColor: cs.secondaryContainer.withValues(alpha: .45),
        avatar: Icon(
          ambient
              ? Icons.center_focus_strong_outlined
              : quote.isEmpty
              ? Icons.description_outlined
              : Icons.format_quote_rounded,
          size: 16,
        ),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        tooltip: quote.isEmpty ? label : '$title\n“${chipQuoteSnippet(chip, maxChars: 240)}”',
        deleteIcon: const Icon(Icons.close_rounded, size: 16),
        deleteButtonTooltipMessage: ambient ? l10n.commonHide : l10n.drawerRemove,
        onDeleted: busy ? null : () => ambient ? ignoreFocus(chip['id'] as String) : removeChip(chip),
      );
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 112),
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, entry) in snapshots.entries.indexed)
              Row(
                children: [
                  ClipRRect(
                    borderRadius: Corners.all(Corners.sm),
                    child: Image.memory(
                      entry.value.bytes,
                      key: ValueKey(i == 0 ? 'drawer-image-preview' : 'drawer-image-preview-$i'),
                      height: 36,
                      width: 56,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const SizedBox(
                        width: 56,
                        height: 36,
                        child: Icon(Icons.broken_image_outlined, size: 18),
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    child: FilterChip(
                      key: ValueKey('drawer-image-consent-$i'),
                      visualDensity: VisualDensity.compact,
                      selected: approvedImages.contains(entry.key),
                      onSelected: busy ? null : (on) => allowImage(entry.key, on),
                      label: Text(l10n.drawerSendImage, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: l10n.drawerRemove,
                    onPressed: busy ? null : () => removeChip(chips.firstWhere((c) => c['id'] == entry.key)),
                    icon: const Icon(Icons.close_rounded, size: 16),
                  ),
                ],
              ),
            ListenableBuilder(
              listenable: Listenable.merge([owner.document, owner.viewport.cameraRevision]),
              builder: (context, _) {
                final focus = ambientFocus;
                return Wrap(
                  spacing: Space.xs,
                  runSpacing: Space.xs,
                  children: [
                    if (focus != null) reference(focus, ambient: true),
                    for (final chip in chips)
                      if (!snapshots.containsKey(chip['id'])) reference(chip),
                  ],
                );
              },
            ),
            const AttachmentTray(),
          ],
        ),
      ),
    );
  }

  Widget _chatInput(BuildContext context, BoxConstraints box) {
    final cs = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: box.maxHeight * .62),
      child: SingleChildScrollView(
        primary: false,
        reverse: true,
        padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            topicActions(),
            suggestions(),
            if (problem != null)
              Container(
                margin: const EdgeInsets.only(bottom: Space.sm),
                padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
                decoration: ShapeDecoration(
                  color: cs.errorContainer,
                  shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.error_outline_rounded, size: 16, color: cs.onErrorContainer),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        problem!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onErrorContainer),
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.commonClose,
                      visualDensity: VisualDensity.compact,
                      icon: Icon(Icons.close_rounded, size: 16, color: cs.onErrorContainer),
                      onPressed: () => setState(() => problem = null),
                    ),
                  ],
                ),
              ),
            if (matches.isNotEmpty || cardMatches.isNotEmpty || lessonMatches.isNotEmpty) resourceMenu(),
            DrawerComposer(
              input: input,
              onChanged: search,
              busy: busy,
              submit: binding > 0 ? null : () => _sessionAdapter.submit(input.text),
              cancel: cancelling ? null : _sessionAdapter.stop,
              tray: _references(context),
              mode: _modeMenu(context),
              voice: DrawerVoice(
                api: api,
                enabled: !busy && owner.media.microphone == null,
                append: (words) {
                  final next = (input.text + words).characters.take(DrawerComposer.limit).toString();
                  input.value = TextEditingValue(
                    text: next,
                    selection: TextSelection.collapsed(offset: next.length),
                  );
                  search(next);
                },
                warn: (message) => owner.toast(message),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _history(BuildContext context, double minResponseHeight) {
    final prefs = context.watch<UiPrefs?>();
    final assistant = context.watch<AssistantController?>();
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(
          MediaQuery.textScalerOf(context).scale(1) * (prefs?.chatTextScale ?? 1.0),
        ),
      ),
      child: ListenableBuilder(
        listenable: scroll,
        builder: (context, child) {
          final positioned = scroll.hasClients && scroll.position.hasContentDimensions;
          final before = positioned && scroll.position.extentBefore > 1;
          return ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (rect) {
              final fraction = Space.lg / math.max(rect.height, Space.xxl);
              return LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  before ? Colors.transparent : Colors.black,
                  Colors.black,
                  Colors.black,
                  showScrollDown ? Colors.transparent : Colors.black,
                ],
                stops: [0, fraction, 1 - fraction, 1],
              ).createShader(rect);
            },
            child: child,
          );
        },
        child: SelectionArea(
          child: ValueListenableBuilder<int>(
            valueListenable: liveReply,
            builder: (context, _, _) => SharedChatSurface<Map>(
              session: _adapter(
                tail: busy && copied.isEmpty ? turns.lastOrNull : null,
                height: minResponseHeight,
              ),
              controller: scroll,
              anchored: true,
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.xl),
              empty: loaded && turns.isEmpty && copied.isEmpty ? _welcome(context, assistant) : null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget surface(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final assistant = context.watch<AssistantController?>();
    final prefs = context.watch<UiPrefs?>();
    if (!resizing && prefs != null && prefs.drawerWidth > 0) {
      prefWidth = prefs.drawerWidth;
    }
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, box) {
          final width = drawerWidth(box.maxWidth);
          final compact = box.maxWidth <= 420;
          final minResponseHeight = math.max(0.0, (box.maxHeight - 280) * 0.55);
          return Stack(
            children: [
              if (expanded && owner.reader.focusedMaterial == null)
                if (previewInk case final ink?) InkPreview(owner, ink, resizeInk),
              if (!expanded)
                Positioned(
                  top: owner.bars.topBarsInset + (owner.reader.focusedMaterial == null ? 0 : 116),
                  right: owner.reader.focusedMaterial == null
                      ? Space.sm + CanvasChromeBase.topBarHeight + Space.sm
                      : Space.md,
                  child: _collapsedPill(context, assistant),
                ),
              if (expanded)
                Positioned(
                  top: owner.bars.topBarsInset,
                  right: 0,
                  bottom: 0,
                  width: width,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 1, end: 0),
                    duration: Motion.durationOf(context, Motion.short4),
                    curve: Motion.emphasizedDecelerate,
                    builder: (context, t, child) =>
                        FractionalTranslation(translation: Offset(t, 0), child: child),
                    child: _dropZone(
                      SizedBox(
                        key: const ValueKey('canvas-drawer'),
                        width: width,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(0, 0, compact ? 0 : Space.sm, compact ? 0 : Space.sm),
                          child: AuroraEdge(
                            active: busy && _animate(context),
                            radius: compact ? 0 : Corners.xl,
                            child: GlassSurface(
                              depth: GlassDepth.panel,
                              radius: compact ? Corners.none : Corners.xl,
                              shadow: !compact,
                              tint: cs.surfaceContainerLow,
                              child: Stack(
                                children: [
                                  SafeArea(
                                    left: false,
                                    top: false,
                                    child: Column(
                                      children: [
                                        _header(context, assistant),
                                        Expanded(
                                          child: Stack(
                                            children: [
                                              _history(context, minResponseHeight),
                                              if (showScrollDown)
                                                Positioned(
                                                  right: Space.md,
                                                  bottom: Space.lg,
                                                  child: GlassSurface(
                                                    key: const ValueKey('drawer-scroll-bottom'),
                                                    depth: GlassDepth.float,
                                                    radius: Corners.full,
                                                    child: IconButton(
                                                      tooltip: l10n.drawerScrollToBottom,
                                                      visualDensity: VisualDensity.compact,
                                                      iconSize: 18,
                                                      onPressed: scrollToBottom,
                                                      icon: Icon(
                                                        Icons.arrow_downward_rounded,
                                                        color: cs.onSurface,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        _composer(context, box),
                                      ],
                                    ),
                                  ),
                                  if (!compact)
                                    Positioned(
                                      left: 0,
                                      top: 0,
                                      bottom: 0,
                                      width: Space.lg,
                                      child: Tooltip(
                                        message: l10n.drawerResize,
                                        waitDuration: Motion.long4,
                                        child: MouseRegion(
                                          cursor: SystemMouseCursors.resizeLeftRight,
                                          onEnter: (_) => setResizeHover(true),
                                          onExit: (_) => setResizeHover(false),
                                          child: GestureDetector(
                                            key: const ValueKey('drawer-resize-handle'),
                                            behavior: HitTestBehavior.translucent,
                                            onHorizontalDragUpdate: (d) =>
                                                resizeDrawer(d.delta.dx, box.maxWidth),
                                            onHorizontalDragEnd: (_) => finishResizeDrawer(prefs),
                                            onHorizontalDragCancel: () => finishResizeDrawer(prefs),
                                            child: AnimatedContainer(
                                              duration: Motion.durationOf(context, Motion.short2),
                                              alignment: Alignment.centerLeft,
                                              child: Container(
                                                width: resizing || resizeHover ? Space.xxs : 0,
                                                color: cs.primary.withValues(alpha: resizing ? 0.55 : 0.25),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _confirmNewChat(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.drawerNewChatConfirmTitle),
        content: Text(l10n.drawerNewChatConfirmBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.drawerNewChat)),
        ],
      ),
    );
    if (ok == true && mounted) {
      await clearConversation();
    }
  }
}

/// The saved card owns its original sidecar. Continuing copies its messages to
/// the canvas drawer only on the learner's next submission.
class CanvasHistoricalAside extends StatefulWidget {
  const CanvasHistoricalAside({super.key, required this.owner, required this.card});
  final CanvasScope owner;
  final StudyCard card;
  @override
  State<CanvasHistoricalAside> createState() => _HistoricalAsideState();
}

class _HistoricalAsideState extends State<CanvasHistoricalAside> {
  late final history = widget.owner.widget.api.studyConversation(
    widget.owner.widget.apiWorkspace,
    widget.card.conversationId,
  );
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: history,
    builder: (context, data) {
      if (data.hasError) return Text(l10n.chatReadFailure);
      if (!data.hasData) return const SizedBox.shrink();
      final draft = data.data['draft'] as String? ?? '';
      final owner = widget.owner;
      final inReader = owner.reader.readerHostsAside(widget.card);
      final turns = [
        for (final t in (data.data['turns'] as List? ?? []).whereType<Map>()) Map<String, dynamic>.from(t),
      ];
      for (final turn in turns) {
        studyUpgradeCitations(turn);
      }
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextButton.icon(
              icon: const Icon(Icons.open_in_new, size: 16),
              label: Text(l10n.drawerContinue),
              onPressed: () =>
                  widget.owner.drawer.panelKey.currentState?.continueFrom(widget.card, turns, draft),
            ),
            if (draft.isNotEmpty) ...[Text(l10n.drawerUnsentDraft), SelectableText(draft)],
            if (turns.isEmpty && draft.isEmpty) Text(l10n.drawerHistoricalEmpty),
            for (final t in turns)
              ChatMessageView(
                model: ChatMessageModel.canvas(
                  t,
                  fabricScope: '${widget.card.conversationId}/${t['id']}',
                  fabricStore: chatFabricState(widget.card),
                  links: CanvasTurnLinks(
                    owner.chatActions,
                    cite: owner.drawer.drawerCitation,
                    aside: !inReader,
                    reader: inReader,
                    viewport: inReader
                        ? null
                        : Listenable.merge([owner.viewport.cameraRevision, owner.input.pinching]),
                    enabled: inReader ? null : () => canvasFabricEnabled(owner),
                    scale: inReader ? null : () => canvasFabricScale(owner, widget.card),
                  ),
                ),
                busy: false,
              ),
          ],
        ),
      );
    },
  );
}
