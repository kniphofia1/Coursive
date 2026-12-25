import '../chat/chat_session_adapter.dart';
import '../chat/shared_chat_surface.dart';
import 'assistant_navigation.dart';
import 'assistant_welcome.dart';
import 'attachment_composer.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/space.dart' as domain;
import '../../core/app_state.dart';
import '../../core/shell_navigation.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/reading_selection_menu.dart';
import '../../widgets/states.dart';
import '../courses/course_page.dart';
import '../courses/download_sheet.dart';
import '../library/markdown_material.dart';
import '../player/player_page.dart';
import '../settings/models_page.dart';
import 'assistant_controller.dart';
import 'assistant_presentation.dart';
import 'runtime_setup.dart';
import '../../l10n/l10n.dart';
import 'assistant_controls.dart';
export 'assistant_controls.dart' show ApprovalModeChip;

/// Resident assistant: docked beside the shell on wide windows, full screen on
/// phones, and as a tab inside the player.
class AssistantPanel extends StatefulWidget {
  const AssistantPanel(this.placement, {super.key});

  final AssistantPlacement placement;

  @override
  State<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends State<AssistantPanel> {
  final _scroll = ScrollController();
  final _input = TextEditingController();
  final _focus = FocusNode();
  bool _history = false;
  AssistantNavigation get _navigation =>
      AssistantNavigation(widget.placement, _history, (next) => setState(() => _history = next));
  String? _thread;
  bool _restoring = false;
  Timer? _draftTimer;
  void Function()? _pendingDraft;
  void _flushDraft() {
    _draftTimer?.cancel();
    _pendingDraft?.call();
    _pendingDraft = null;
  }

  void _bindDraft(AssistantController a) {
    final key = a.thread;
    if (_thread == key) return;
    _flushDraft();
    _thread = key;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || _thread != key) return;
      _restoring = true;
      _input.clear();
      _restoring = false;
      final text = await a.core.draft(key);
      if (!mounted || _thread != key || _input.text.isNotEmpty) return;
      _restoring = true;
      _input.text = text;
      _restoring = false;
    });
  }

  bool _atBottom = true;
  StreamSubscription? _ops;

  @override
  void initState() {
    super.initState();
    final assistant = context.read<AssistantController>();
    _input.addListener(() {
      final key = _thread;
      if (_restoring || key == null) return;
      final text = _input.text;
      _draftTimer?.cancel();
      _pendingDraft = () => unawaited(assistant.core.saveDraft(key, text));
      if (text.isEmpty) {
        _flushDraft();
      } else {
        _draftTimer = Timer(const Duration(milliseconds: 300), _flushDraft);
      }
    });
    _focus.addListener(() => assistant.setComposerFocused(_focus.hasFocus));
    // A full-screen panel steps aside when the bot opens a tab behind it.
    if (widget.placement == AssistantPlacement.fullscreen) {
      _ops = assistant.appOps.listen((op) {
        const tabs = {
          'home',
          'courses',
          'course',
          'note',
          'schedule',
          'downloads',
          'library',
          'tasks',
          'plugins',
          'settings',
        };
        if (!mounted || op['op'] != 'open' || !tabs.contains(op['target'])) {
          return;
        }
        final route = ModalRoute.of(context);
        if (route != null) Navigator.of(context).removeRoute(route);
      });
    }
    _scroll.addListener(() {
      final b = !_scroll.hasClients || _scroll.position.pixels <= 48;
      if (b != _atBottom) setState(() => _atBottom = b);
    });
    final a = context.read<AssistantController>();
    if (a.ready && a.models == null) a.loadModels();
    if (a.ready && a.sessions.isEmpty) a.refreshSessions();
  }

  @override
  void dispose() {
    _flushDraft();
    _ops?.cancel();
    _scroll.dispose();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _reference(AssistantController a) async {
    final key = a.thread;
    try {
      final api = a.app.api;
      final spaces = await api.spaces();
      final canvases = (await api.listCanvases() as List).whereType<Map>();
      if (!mounted || key != a.thread) return;
      final choice = await showModalBottomSheet<MapEntry<String, String>>(
        context: context,
        builder: (c) {
          Widget ref(String id, String title) =>
              ListTile(title: Text(title), onTap: () => Navigator.pop(c, MapEntry(id, title)));
          return SafeArea(
            child: ListView(
              children: [
                for (final space in spaces.where((s) => s.state == 'active'))
                  ExpansionTile(
                    title: Text(space.personal ? l10n.spacePersonal : space.title),
                    children: [
                      for (final m in space.timelines) ref(m['id'], m['title']),
                      for (final row in canvases.where((m) => space.canvases.contains(m['id'])))
                        ref(row['id'], row['title']),
                      for (final root in space.roots)
                        FutureBuilder<Map>(
                          future: api.listCanvasFolder(root),
                          builder: (_, result) {
                            if (result.hasError) {
                              return Text(l10n.chatReferenceFailed);
                            }
                            return Column(
                              children: [
                                for (final f in (result.data?['items'] as List? ?? []).whereType<Map>())
                                  if (f['directory'] != true)
                                    ListTile(
                                      title: Text(f['path']),
                                      onTap: () async {
                                        try {
                                          final file = await api.post('/api/attachments/reference', {
                                            'target': root,
                                            'path': f['path'],
                                          }) as Map;
                                          if (!mounted || key != a.thread) {
                                            return;
                                          }
                                          if (a.core.files.length >= 12) {
                                            if (c.mounted) {
                                              showToast(c, l10n.attLimit, kind: ToastKind.warning);
                                            }
                                            return;
                                          }
                                          setState(() => a.core.files.add(file));
                                          await a.core.persistFiles(api, key);
                                          if (c.mounted) Navigator.pop(c);
                                          if (mounted && _input.text.endsWith('@')) {
                                            _input.text = _input.text.substring(0, _input.text.length - 1);
                                          }
                                        } catch (e) {
                                          if (c.mounted) {
                                            showToast(c, l10n.chatReferenceFailed, kind: ToastKind.error);
                                          }
                                        }
                                      },
                                    ),
                              ],
                            );
                          },
                        ),
                    ],
                  ),
              ],
            ),
          );
        },
      );
      if (mounted && choice != null && key == a.thread) {
        a.reference(choice.key, choice.value);
        if (_input.text.endsWith('@')) {
          _input.text = _input.text.substring(0, _input.text.length - 1);
        }
      }
    } catch (e) {
      if (mounted) {
        showToast(context, errorText(e, fallback: l10n.chatReferenceFailed), kind: ToastKind.error);
      }
    }
  }

  void _send() {
    final a = context.read<AssistantController>();
    if (a.core.pendingFiles > 0) return showToast(context, l10n.attUpload);
    final t = _input.text;
    if (!a.core.canSend(_input.value) || a.busy || a.loadingSession) return;
    _input.clear();
    AssistantSessionAdapter(a).submit(t);
    _toBottom();
  }

  void _toBottom() {
    if (!_scroll.hasClients) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(0, duration: Motion.short4, curve: Motion.emphasized);
    }
  }

  void runAction(Map<String, dynamic> act) {
    final players = context.read<PlayerHub>();
    // Without its own lecture an action belongs to the open player, else the lecture on screen.
    final own = '${act['lecture_id'] ?? ''}';
    final lectureId = own.isNotEmpty ? own : context.read<ScreenContext>().value['lecture_id'] ?? '';
    final courseId = '${act['course_id'] ?? ''}';
    final secs = (act['seconds'] as num?)?.toInt();
    final root = Navigator.of(context, rootNavigator: true);
    void leaveFullscreenPanel() {
      if (widget.placement == AssistantPlacement.fullscreen) {
        Navigator.of(context).maybePop();
      }
    }

    switch (act['kind']) {
      case 'seek':
        final p = players.value;
        if (p != null && (own.isEmpty || p.lectureId == own)) {
          p.seekTo((secs ?? 0) * 1000);
          leaveFullscreenPanel();
          revealPlayer(p);
        } else if (lectureId.isNotEmpty) {
          leaveFullscreenPanel();
          root.push(
            MaterialPageRoute(
              builder: (_) => PlayerPage(lectureId: lectureId, startMs: (secs ?? 0) * 1000),
            ),
          );
        } else {
          showToast(context, l10n.playerNoLectureAtTime, kind: ToastKind.warning);
        }
      case 'open_lecture':
        if (lectureId.isEmpty) {
          return showToast(context, l10n.botNoLecture, kind: ToastKind.warning);
        }
        leaveFullscreenPanel();
        root.push(
          MaterialPageRoute(
            builder: (_) => PlayerPage(lectureId: lectureId, startMs: secs == null ? null : secs * 1000),
          ),
        );
      case 'open_canvas':
        final cardId = '${act['card_id'] ?? ''}';
        if (lectureId.isEmpty || cardId.isEmpty) {
          return showToast(context, l10n.botNoLecture, kind: ToastKind.warning);
        }
        leaveFullscreenPanel();
        root.push(
          MaterialPageRoute(
            builder: (_) => PlayerPage(lectureId: lectureId, canvasCardId: cardId),
          ),
        );
      case 'open_course':
        if (courseId.isEmpty) {
          return showToast(context, l10n.botNoCourse, kind: ToastKind.warning);
        }
        leaveFullscreenPanel();
        if (widget.placement == AssistantPlacement.embedded) root.maybePop();
        ShellNav.push(Tabs.courses, CoursePage(courseId: courseId));
      case 'open_note':
        final id = '${act['note_id'] ?? ''}';
        if (id.isEmpty) {
          return showToast(context, l10n.botNoNote, kind: ToastKind.warning);
        }
        leaveFullscreenPanel();
        if (widget.placement == AssistantPlacement.embedded) root.maybePop();
        ShellNav.push(Tabs.library, MarkdownMaterialPage.note(id));
      case 'download':
        if (lectureId.isEmpty) {
          return showToast(context, l10n.botNoDownload, kind: ToastKind.warning);
        }
        showDownloadSheet(
          context,
          [lectureId],
          kinds: [for (final k in (act['kinds'] as List?) ?? const []) '$k'],
        );
      case 'open_schedule':
        leaveFullscreenPanel();
        if (widget.placement == AssistantPlacement.embedded) root.maybePop();
        ShellNav.goTo(Tabs.schedule);
      default:
        showToast(context, l10n.botUnsupported, kind: ToastKind.warning);
    }
  }

  @override
  Widget build(BuildContext context) {
    final a = context.watch<AssistantController>();
    _bindDraft(a);
    final session = AssistantSessionAdapter(a, onAction: runAction, prefill: (s) => _input.text = s, space: a.ready ? _space(a) : null);
    final cs = Theme.of(context).colorScheme;
    return Column(
      children: [
        _navigation.header(context, a),
        if (a.references.isNotEmpty)
          Wrap(
            children: [
              for (final ref in a.references.entries)
                InputChip(label: Text(ref.value), onDeleted: () => a.reference(ref.key, null)),
            ],
          ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: _body(context, a, session)),
              // Session history slides over the conversation.
              AnimatedPositioned(
                duration: Motion.durationOf(context, Motion.medium4),
                curve: Motion.emphasized,
                top: 0,
                bottom: 0,
                left: _history ? 0 : -400,
                width: 320,
                child: IgnorePointer(ignoring: !_history, child: _navigation.historyPanel(context, a)),
              ),
              if (!_atBottom)
                Positioned(
                  right: Space.lg,
                  bottom: Space.md,
                  child: FloatingActionButton.small(
                    heroTag: null,
                    backgroundColor: cs.surfaceContainerHighest,
                    onPressed: _toBottom,
                    child: const Icon(Icons.arrow_downward_rounded),
                  ),
                ),
            ],
          ),
        ),
        if (a.ready) SharedChatComposer(session: session, input: _input, child: _composer(context, a)),
      ],
    );
  }

  Widget _body(BuildContext context, AssistantController a, AssistantSessionAdapter session) {
    if (!a.ready) {
      if (a.agentState != 'disabled' && a.agentState != 'crashed') {
        return CenteredLoader(label: l10n.assistantStarting);
      }
      final cs = Theme.of(context).colorScheme;
      return ListView(
        padding: const EdgeInsets.all(Space.lg),
        children: [
          Text(l10n.assistantNotStarted, style: Theme.of(context).textTheme.titleMedium),
          if (a.agentError.isNotEmpty) ...[
            const SizedBox(height: Space.xs),
            Text(
              a.agentError,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          const SizedBox(height: Space.lg),
          const Center(child: RuntimeSetupCard()),
        ],
      );
    }
    if (a.models != null && a.selected == null) {
      return EmptyState(
        icon: Icons.key_outlined,
        title: l10n.assistantSetupModel,
        body: l10n.assistantSetupModelBody,
        action: FilledButton.icon(
          onPressed: () => Navigator.of(
            context,
            rootNavigator: true,
          ).push(MaterialPageRoute(builder: (_) => const ModelsPage())),
          icon: const Icon(Icons.tune_rounded),
          label: Text(l10n.assistantSetupModelAction),
        ),
      );
    }
    if (a.loadingSession) return const CenteredLoader();
    if (a.messages.isEmpty) {
      return assistantWelcome(context, a, (s) {
        _input.text = s;
        _send();
      });
    }
    final prefs = context.watch<UiPrefs>();

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(MediaQuery.textScalerOf(context).scale(1) * prefs.chatTextScale),
      ),
      child: SelectionArea(
        contextMenuBuilder: readingSelectionMenu,
        child: SharedChatSurface<ChatMessage>(
          session: session,
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.lg),
        ),
      ),
    );
  }

  String? _space(AssistantController a) {
    final id = a.course?.id ?? a.pendingCourse?.id;
    return context.read<AppState>().courses.where((c) => c.id == id).firstOrNull?.spaceId;
  }

  Widget _composer(BuildContext context, AssistantController a) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final screen = context.watch<ScreenContext>().value;
    final player = context.watch<PlayerHub>().value;
    final ctxLabel = player != null
        ? l10n.chatContextPlaying
        : l10n.chatContextScreen(screen['course'] ?? screen['screen'] ?? '');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, Space.md),
      child: Container(
        decoration: BoxDecoration(
          color: cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(Corners.xl),
        ),
        padding: const EdgeInsets.fromLTRB(Space.xs, Space.sm, Space.sm, Space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                // Centre the 14px icon over the attachment button below.
                SizedBox(width: (composerLine(context) - 14) / 2),
                Icon(
                  player != null ? Icons.play_circle_outline_rounded : Icons.my_location_rounded,
                  size: 14,
                  color: cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    ctxLabel,
                    style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: Space.sm),
                ApprovalModeChip(mode: a.approval, onChanged: (m) => assistantSetApproval(context, a, m)),
              ],
            ),
            const AttachmentTray(),
            AssistantModeChips(context_: {'session_id': a.sessionId}),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                const AttachmentButton(),
                AssistantPlusMenu(
                  context_: {'session_id': a.sessionId},
                  onPrompt: (p) {
                    if (a.busy) return;
                    a.send(p);
                    _toBottom();
                  },
                ),
                Expanded(
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.enter): _send,
                      const SingleActivator(LogicalKeyboardKey.tab, shift: true): () =>
                          assistantSetApproval(context, a, a.approval == 'ask' ? 'auto' : 'ask'),
                    },
                    child: TextField(
                      controller: _input,
                      onChanged: (v) {
                        if (v.endsWith('@') && _input.value.composing.isCollapsed) {
                          _reference(a);
                        }
                      },
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 6,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: l10n.chatInputHint,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        filled: false,
                        isDense: true,
                        visualDensity: VisualDensity.standard,
                        hintMaxLines: 1,
                        contentPadding: composerInputPadding(context, tt.bodyLarge, horizontal: Space.xs),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: Space.xs),
                ListenableBuilder(
                  listenable: _input,
                  builder: (context, _) => AnimatedSwitcher(
                    duration: Motion.durationOf(context, Motion.short4),
                    transitionBuilder: (c, an) => ScaleTransition(scale: an, child: c),
                    child: a.busy
                        ? IconButton.filledTonal(
                            key: const ValueKey('stop'),
                            style: composerControl(),
                            tooltip: l10n.commonStop,
                            onPressed: AssistantSessionAdapter(a).stop,
                            icon: const Icon(Icons.stop_rounded),
                          )
                        : IconButton.filled(
                            key: const ValueKey('send'),
                            style: composerControl(),
                            tooltip: l10n.chatSend,
                            onPressed: _input.text.trim().isEmpty ? null : _send,
                            icon: const Icon(Icons.arrow_upward_rounded),
                          ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// The approval mode at the end of the composer's context line, like the
/// permission modes of coding agents: 询问 turns the assistant's changes into
/// cards the user applies, 自动 runs them with 撤销. Shift+Tab in the
/// composer switches it. Only the accent marks 自动; nothing is filled, so
/// the send button stays the one filled action.
