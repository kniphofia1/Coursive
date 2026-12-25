import 'canvas_ports.dart';
import 'study_ui_fabric_bridge.dart';
import '../chat/chat_turn_actions.dart';
import '../../core/chat_core.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../assistant/attachment_composer.dart';
import '../chat/chat_session_adapter.dart';
import '../chat/shared_chat_surface.dart';
import '../settings/models_page.dart' show AssistantModelButton;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_attachment.dart';
import 'study_conversation_sources.dart';
import 'study_conversation_widgets.dart';
import 'study_document.dart';

class CanvasConversationCardView extends StatefulWidget {
  const CanvasConversationCardView({
    super.key,
    required this.owner,
    required this.input,
    required this.onSend,
    required this.onDrop,
    this.thread,
    this.turns = const [],
    this.asideAnswerVersion = 0,
    this.sources = const [],
    this.busy = false,
    this.loading = false,
    this.live,
    this.error,
    this.onStop,
    this.onRetry,
    this.branchActions,
    this.detachFile,
    required this.core,
    this.onRemoveSource,
    this.onPickSources,
    this.onInspectSources,
    this.onEditVideo,
    this.allowImages,
    this.onAllowImages,
    this.onDraft,
    this.attachments = const [],
    this.pendingSnapshots = const [],
    this.contextScope = 'selected',
    this.onContextScope,
    this.onRemoveAttachment,
    this.onSnapshotRetry,
    this.onRemovePending,
  });

  final CanvasScope owner;

  final TextEditingController input;
  final ValueChanged<String> onSend;
  final ValueChanged<String> onDrop;
  final StudyCard? thread;
  final List turns, sources;
  final int asideAnswerVersion;
  final bool busy, loading;
  final Map? live;
  final String? error;
  final VoidCallback? onStop, onPickSources, onInspectSources;
  final List attachments;
  final List<StudySnapshot> pendingSnapshots;
  final String contextScope;

  /// Turns 「全课程」 on or off; null while it cannot change.
  final ValueChanged<bool>? onContextScope;
  final ValueChanged<Map>? onRemoveAttachment;
  final ValueChanged<StudySnapshot>? onSnapshotRetry, onRemovePending;
  final ValueChanged<Map>? onRetry;
  final ChatBranch Function(Map)? branchActions;
  final Future<bool> Function(Map, Map)? detachFile;
  final ChatCoreController core;
  final ValueChanged<Map>? onRemoveSource, onEditVideo;

  /// Null hides the vision switch (no visual selection is bound).
  final bool? allowImages;
  final ValueChanged<bool>? onAllowImages;
  final VoidCallback? onDraft;

  @override
  State<CanvasConversationCardView> createState() => CanvasConversationCardViewState();
}

class CanvasConversationCardViewState extends State<CanvasConversationCardView> {
  final composer = GlobalKey();
  final _asideContent = GlobalKey();
  final _latestAnswer = GlobalKey();
  final _messages = ScrollController();
  bool _hover = false;
  bool _measuringAside = false;
  String? _focusSource;

  final _focus = FocusNode();

  CanvasScope get owner => widget.owner;

  @override
  void initState() {
    super.initState();
    owner.drawer.messageScroll[widget.thread?.id] = _messages;
    _focus.addListener(_focusChanged);
  }

  void _focusChanged() {
    owner.bars.revealKeyboardComposer();
    setState(() {});
  }

  @override
  void didUpdateWidget(CanvasConversationCardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final latest = widget.turns.lastOrNull as Map?;
    if (oldWidget.asideAnswerVersion != widget.asideAnswerVersion &&
        latest != null &&
        '${latest['answer'] ?? ''}'.isNotEmpty) {
      unawaited(_revealLatestAnswer(latest['id']));
    }
  }

  Future<void> _revealLatestAnswer(Object? turnId) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final thread = widget.thread;
      if (thread == null ||
          (thread.collapsed && !widget.owner.reader.readerHostsAside(thread)) ||
          widget.busy ||
          (widget.turns.lastOrNull as Map?)?['id'] != turnId ||
          !_messages.hasClients) {
        return;
      }
      final position = _messages.position;
      final answer = _latestAnswer.currentContext?.findRenderObject();
      if (answer != null && answer.attached) {
        // This list is reversed, so alignment 1 reveals the answer's top.
        await position.ensureVisible(answer, alignment: 1);
        return;
      }
      // While reading older turns, the lazy list may not have built this one.
      if (position.pixels == position.minScrollExtent) return;
      position.jumpTo(position.minScrollExtent);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    _focus.dispose();
    if (owner.drawer.messageScroll[widget.thread?.id] == _messages) {
      owner.drawer.messageScroll.remove(widget.thread?.id);
    }
    _messages.dispose();
    super.dispose();
  }

  void _send() {
    final text = widget.input.text.trim();
    if (text.isEmpty || widget.busy || widget.loading) return;
    widget.onSend(text);
  }

  void _measureAside() {
    if (_measuringAside) return;
    _measuringAside = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measuringAside = false;
      if (!mounted) return;
      final size = _asideContent.currentContext?.size;
      final card = widget.thread;
      if (size != null && card != null && !owner.reader.readerHostsAside(card)) {
        owner.scene.fitAsideHeight(card, size.height);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final card = widget.thread!;
    final inReader = owner.reader.readerHostsAside(card);
    final session = CanvasConversationAdapter(
      api: owner.widget.api,
      thread: card.conversationId,
      core: widget.core,
      canvas: owner.edits.canvasId,
      turns: widget.turns,
      live: widget.busy ? widget.live ?? const {} : null,
      progress: stepLabel(widget.live, widget.sources),
      bind: (turn, newest) => CanvasTurnLinks(
        owner.chatActions,
        branch: widget.branchActions?.call(turn),
        answerAnchor: newest && card.canvasAside ? _latestAnswer : null,
        history: widget.turns,
        aside: !inReader,
        reader: inReader,
        viewport: inReader ? null : Listenable.merge([owner.viewport.cameraRevision, owner.input.pinching]),
        enabled: inReader ? null : () => canvasFabricEnabled(owner),
        scale: inReader ? null : () => canvasFabricScale(owner, card),
        pinConversation: card.selectionAside ? null : card.conversationId,
        onFollowup: (text) {
          widget.input.text = text;
          widget.input.selection = TextSelection.collapsed(offset: text.length);
          _focus.requestFocus();
        },
        onHover: (id) => setState(() => _focusSource = id),
        focusSource: _focusSource,
        retry: widget.onRetry == null ? null : () => widget.onRetry!(turn),
      ),
      busy: widget.busy,
      send: (text, retry) async {
        if (retry == null) {
          widget.onSend(text);
        } else {
          widget.onRetry?.call(retry);
        }
      },
      cancel: () async => widget.onStop?.call(),
      remove: (turn, file) async => await widget.detachFile?.call(turn, file) ?? false,
    );
    if (card.collapsed && !inReader) return const SizedBox.shrink();
    final anchor = card.sources.firstOrNull;
    if (card.fitsAsideHeight && !inReader) _measureAside();
    return LayoutBuilder(
      builder: (context, bounds) => NotificationListener<SizeChangedLayoutNotification>(
        onNotification: (_) {
          if (card.fitsAsideHeight && !inReader) _measureAside();
          if (!inReader && _focus.hasFocus) owner.bars.revealKeyboardComposer();
          return false;
        },
        child: SizeChangedLayoutNotifier(
          child: Padding(
            key: _asideContent,
            padding: const EdgeInsets.all(Space.sm),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: widget.turns.isEmpty
                      ? SingleChildScrollView(
                          primary: false,
                          child: Text(
                            anchor?.quote ?? '',
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        )
                      : _conversation(context, session),
                ),
                const SizedBox(height: Space.xs),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.min(
                      math.max(0.0, bounds.maxHeight - Space.sm * 2 - Space.xs),
                      math.max(56, bounds.maxHeight * .56),
                    ),
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: SharedChatComposer(
                      session: session,
                      input: widget.input,
                      place: owner.bars.placeChatCards,
                      child: _composerPane(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _conversation(BuildContext context, CanvasConversationAdapter session) {
    return SharedChatSurface<Map>(
      session: session,
      controller: _messages,
      shrinkWrap: true,
      padding: const EdgeInsets.only(top: Space.sm),
    );
  }

  String _shotUrl(Map attachment) =>
      owner.widget.api.studyAttachmentUrl(owner.widget.apiWorkspace, '${attachment['id']}');

  Widget _composerPane(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final passage = widget.thread?.passageAside == true ? widget.thread!.sources.firstOrNull : null;
    final sources = widget.sources.cast<Map>().where(
      (s) => passage == null || (s['anchor'] as Map?)?['objectId'] != passage.objectId,
    );
    final showScope = passage == null && (widget.onContextScope != null || widget.contextScope == 'course');
    return DragTarget<Object>(
      onWillAcceptWithDetails: (details) {
        if (details.data is! String && details.data is! StudySelectionDrop) {
          return false;
        }
        if (widget.loading ||
            (details.data is StudySelectionDrop &&
                (passage != null || widget.thread?.selectionAside == true))) {
          return false;
        }
        setState(() => _hover = true);
        return true;
      },
      onLeave: (_) => setState(() => _hover = false),
      onAcceptWithDetails: (v) {
        setState(() => _hover = false);
        if (v.data is StudySelectionDrop) {
          owner.transfer.acceptSnapshot(v.data as StudySelectionDrop, threadId: widget.thread?.id);
        } else {
          widget.onDrop(v.data as String);
        }
      },
      builder: (context, _, _) => CanvasWell(
        key: composer,
        radius: innerRadius,
        color: wellOf(cs, strong: true),
        outline: _hover ? cs.primary : null,
        padding: const EdgeInsets.all(Space.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.attachments.isNotEmpty || widget.pendingSnapshots.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.xs, Space.sm),
                child: Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    for (final a in widget.attachments.cast<Map>())
                      CanvasShot(
                        key: ValueKey('study-shot-${a['id']}'),
                        image: NetworkImage(_shotUrl(a)),
                        onRemove: widget.busy ? null : () => widget.onRemoveAttachment?.call(a),
                      ),
                    for (final p in widget.pendingSnapshots)
                      CanvasShot(
                        key: ObjectKey(p),
                        image: MemoryImage(p.bytes),
                        uploading: p.uploading,
                        failed: p.error != null,
                        onRetry: () => widget.onSnapshotRetry?.call(p),
                        onRemove: p.uploading ? null : () => widget.onRemovePending?.call(p),
                      ),
                  ],
                ),
              ),
            if (sources.isNotEmpty || showScope || (passage == null && widget.loading))
              CanvasSourceTray(
                sources: sources.toList(),
                loading: widget.loading,
                reading: readingNow(widget.live, widget.sources),
                build: (s, {required bool row}) {
                  final id = '${(s['anchor'] as Map?)?['objectId']}';
                  final reading = readingNow(widget.live, widget.sources).contains(id);
                  void onHover(bool on) => setState(() => _focusSource = on ? id : null);
                  void onFocus() => owner.evidence.focusSource(StudyAnchor.fromJson(s['anchor'] as Map));
                  final onEditTime =
                      s['kind'] == 'video' && !widget.busy && !widget.loading && widget.onEditVideo != null
                      ? () => widget.onEditVideo!(s)
                      : null;
                  final onRemove = widget.busy || widget.loading || widget.onRemoveSource == null
                      ? null
                      : () => widget.onRemoveSource!(s);
                  return row
                      ? CanvasSourceRow(
                          source: s,
                          reading: reading,
                          onFocus: onFocus,
                          onHover: onHover,
                          onEditTime: onEditTime,
                          onRemove: onRemove,
                        )
                      : CanvasSourcePill(
                          source: s,
                          reading: reading,
                          onFocus: onFocus,
                          onHover: onHover,
                          onEditTime: onEditTime,
                          onRemove: onRemove,
                        );
                },
                trailing: [
                  if (showScope) AssistantModelButton(enabled: !widget.busy),
                  if (showScope)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: Space.xs),
                      child: Tooltip(
                        message: l10n.studyCourseScopeHint,
                        child: FilterChip(
                          key: const ValueKey('study-course-scope'),
                          avatar: const Icon(Icons.travel_explore_rounded, size: 16),
                          label: Text(l10n.studyCourseScopeChip),
                          selected: widget.contextScope == 'course',
                          showCheckmark: false,
                          visualDensity: VisualDensity.compact,
                          onSelected: widget.onContextScope,
                        ),
                      ),
                    ),
                  if (widget.allowImages != null)
                    Tooltip(
                      message: l10n.studyAllowImagesHint,
                      child: FilterChip(
                        avatar: const Icon(Icons.visibility_outlined, size: 16),
                        label: Text(l10n.studyAllowImages),
                        selected: widget.allowImages!,
                        showCheckmark: false,
                        visualDensity: VisualDensity.compact,
                        onSelected: widget.busy ? null : widget.onAllowImages,
                      ),
                    ),
                  if (widget.onInspectSources != null)
                    IconButton(
                      tooltip: l10n.studyInspectSources,
                      visualDensity: VisualDensity.compact,
                      onPressed: widget.onInspectSources,
                      icon: const Icon(Icons.manage_search_rounded, size: 20),
                    ),
                ],
              ),
            const AttachmentTray(),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const AttachmentButton(),
                if (passage == null)
                  IconButton(
                    style: composerControl(),
                    tooltip: l10n.studyPickSources,
                    onPressed: widget.busy || widget.loading ? null : widget.onPickSources,
                    icon: Icon(Icons.add_circle_outline_rounded, color: cs.onSurfaceVariant),
                  ),
                Expanded(
                  child: Focus(
                    // Enter sends, Shift+Enter breaks the line; an open IME
                    // composition keeps Enter for itself.
                    canRequestFocus: false,
                    onKeyEvent: (_, e) {
                      if (e is KeyDownEvent &&
                          e.logicalKey == LogicalKeyboardKey.escape &&
                          owner.evidence.goBack()) {
                        return KeyEventResult.handled;
                      }
                      if (e is! KeyDownEvent ||
                          (e.logicalKey != LogicalKeyboardKey.enter &&
                              e.logicalKey != LogicalKeyboardKey.numpadEnter) ||
                          HardwareKeyboard.instance.isShiftPressed ||
                          widget.input.value.composing.isValid) {
                        return KeyEventResult.ignored;
                      }
                      _send();
                      return KeyEventResult.handled;
                    },
                    child: TextField(
                      controller: widget.input,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: 4000,
                      style: tt.bodyLarge?.copyWith(height: 1.4),
                      textInputAction: TextInputAction.newline,
                      onChanged: (_) => widget.onDraft?.call(),
                      decoration: InputDecoration(
                        hintText: _hover ? l10n.studyComposerDrop : l10n.studyComposerHint,
                        counterText: '',
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        isDense: true,
                        visualDensity: VisualDensity.standard,
                        hintMaxLines: 1,
                        contentPadding: composerInputPadding(context, tt.bodyLarge?.copyWith(height: 1.4)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: Space.xs),
                AnimatedSwitcher(
                  duration: Motion.durationOf(context, Motion.short4),
                  transitionBuilder: (c, a) => FadeTransition(
                    opacity: a,
                    child: ScaleTransition(scale: Tween(begin: .25, end: 1.0).animate(a), child: c),
                  ),
                  child: widget.busy
                      ? IconButton.filledTonal(
                          key: const ValueKey('stop'),
                          style: composerControl(),
                          tooltip: l10n.studyStop,
                          onPressed: widget.onStop,
                          icon: const Icon(Icons.stop_rounded),
                        )
                      : IconButton.filled(
                          key: const ValueKey('send'),
                          style: composerControl(),
                          tooltip: l10n.studySend,
                          onPressed: widget.loading ? null : _send,
                          icon: const Icon(Icons.arrow_upward_rounded),
                        ),
                ),
              ],
            ),
            if (widget.error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.xs),
                child: Text(
                  widget.error!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: tt.bodySmall?.copyWith(color: cs.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
