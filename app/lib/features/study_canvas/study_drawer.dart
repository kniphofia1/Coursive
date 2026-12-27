import 'canvas_config.dart';
import 'drawer_topics.dart';
import 'canvas_ports.dart';
import 'study_drawer_view.dart';
import 'study_drawer_workspace.dart';
import '../chat/chat_turn_actions.dart';
import '../../core/api.dart';
import '../../core/chat_core.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as file_path;

import 'study_attachment.dart';
import 'study_document.dart';

class CanvasDrawer extends StatefulWidget {
  const CanvasDrawer({super.key, required this.owner, this.onWidthChanged});
  final VoidCallback? onWidthChanged;
  final CanvasScope owner;
  @override State<CanvasDrawer> createState() => CanvasDrawerState();
}

class CanvasDrawerState extends CanvasDrawerBase<CanvasDrawer> with TickerProviderStateMixin, CanvasDrawerView<CanvasDrawer>, CanvasDrawerWorkspace<CanvasDrawer>, DrawerTopics<CanvasDrawer> {
  @override CanvasScope get owner => widget.owner;
  @override late final Api api;
  @override late final String canvas, workspace;
  @override late final String session = 'drawer-${drawerHash(canvas)}';
  @override final core = ChatCoreController();
  @override final input = TextEditingController();
  @override final scroll = ScrollController();
  @override final chips = <Map<String, dynamic>>[];
  @override final approvedImages = <String>{};
  @override final snapshots = <String, StudySnapshot>{};
  @override List<Map<String, dynamic>> turns = [];
  @override final copied = <Map<String, dynamic>>[];
  @override List<String> matches = [];
  @override List<StudyCard> cardMatches = [];
  @override List<Map> lessonMatches = [];
  @override String? ignoredFocus;
  @override String studyMode = 'propose';
  @override void selectStudyMode(String mode) => setState(() => studyMode = mode);
  @override bool localVisuals = true, localAutoApply = false;
  @override final activityExpanded = <String>{};
  @override Future<void> undoQuiz(Map turn, Map quiz) async {
    try {
      final result = await api.post('${api.canvasPath(canvas)}/workspace-quiz/undo', {
        'session_id': session,
        'turn_id': turn['id'],
        'quiz_id': quiz['quiz_id'],
      }) as Map;
      if (!mounted) return;
      if (result['undone'] != true) {
        owner.toast(l10n.bridgeRetained, kind: ToastKind.warning);
        return;
      }
      setState(() => quiz['undone'] = true);
      await _save(turns);
    } catch (e) {
      if (mounted) owner.toast(l10n.studyUndoFailure, kind: ToastKind.error);
    }
  }

  @override void toggleActivity(String id) => setState(() {
    if (!activityExpanded.remove(id)) activityExpanded.add(id);
  });
  @override void ignoreFocus(String id) => setState(() => ignoredFocus = id);
  @override bool expanded = false, pinned = false, busy = false, loaded = false;
  double? _dragWidth;
  @override double prefWidth = 0;
  @override bool resizing = false;
  @override bool resizeHover = false;
  final _turnKeys = <String, GlobalKey>{};
  @override final thinkingExpanded = <String, bool>{};
  @override String? anchorTurnId;
  @override bool showScrollDown = false;

  @override GlobalKey turnKey(String id) => _turnKeys.putIfAbsent(id, GlobalKey.new);

  @override double drawerWidth(double width) {
    if (width <= 420) return width;
    final maxW = math.max(360.0, math.min(680.0, width * 0.65));
    final custom = _dragWidth ?? (prefWidth > 0 ? prefWidth : null);
    if (custom != null) return custom.clamp(340.0, maxW);
    return math.min(width, (width * .38).clamp(360.0, 420.0));
  }

  @override void setResizeHover(bool hover) {
    if (resizeHover != hover) setState(() => resizeHover = hover);
  }

  @override void resizeDrawer(double delta, double viewportWidth) {
    if (viewportWidth <= 420) return;
    final maxW = math.max(360.0, math.min(680.0, viewportWidth * 0.65));
    final current = drawerWidth(viewportWidth);
    final anchor = _turnKeys[anchorTurnId]?.currentContext?.findRenderObject();
    final viewport = anchor == null ? null : RenderAbstractViewport.maybeOf(anchor);
    final position = scroll.hasClients ? scroll.position : null;
    final previous = viewport != null && anchor is RenderBox && position != null
        ? viewport.getOffsetToReveal(anchor, 0).offset - position.pixels
        : null;
    if (previous != null &&
        anchor is RenderBox &&
        previous + anchor.size.height > 0 &&
        previous < position!.viewportDimension) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !scroll.hasClients || !anchor.attached || !viewport!.attached) {
          return;
        }
        final target = viewport.getOffsetToReveal(anchor, 0).offset - previous;
        scroll.jumpTo(target.clamp(scroll.position.minScrollExtent, scroll.position.maxScrollExtent));
      });
    }
    setState(() {
      resizing = true;
      _dragWidth = (current - delta).clamp(340.0, maxW);
    });
    widget.onWidthChanged?.call();
  }

  @override void finishResizeDrawer(UiPrefs? prefs) {
    final next = _dragWidth;
    setState(() {
      resizing = false;
      if (next != null) prefWidth = next;
      _dragWidth = null;
    });
    if (next != null && prefs != null) {
      prefs.update((p) => p.drawerWidth = next);
    }
  }

  void _updateScrollDown() {
    if (!mounted || !scroll.hasClients) return;
    final pos = scroll.position;
    final far = pos.maxScrollExtent - pos.pixels > 48;
    if (far != showScrollDown) setState(() => showScrollDown = far);
  }

  void _scheduleScrollCheck() => WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollDown());

  void _scrollToTurn(String id, {bool jumped = false}) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final ctx = _turnKeys[id]?.currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.0,
          duration: Motion.durationOf(context, Motion.short4),
          curve: Curves.easeOutCubic,
        ).whenComplete(_updateScrollDown),
      );
    } else if (!jumped && scroll.hasClients) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      _scrollToTurn(id, jumped: true);
    } else {
      _updateScrollDown();
    }
  });

  @override void scrollToBottom() {
    if (!mounted || !scroll.hasClients) return;
    final target = scroll.position.maxScrollExtent;
    final dur = Motion.durationOf(context, Motion.short4);
    if (dur == Duration.zero) {
      scroll.jumpTo(target);
      _updateScrollDown();
    } else {
      unawaited(
        scroll.animateTo(target, duration: dur, curve: Curves.easeOutCubic).whenComplete(_updateScrollDown),
      );
    }
  }

  @override void toggleThinking(String turnId, bool currentOpen) =>
      setState(() => thinkingExpanded[turnId] = !currentOpen);

  @override Future<void> clearConversation() async {
    if (busy || binding > 0) return;
    try {
      await ensureLoaded();
    } catch (error) {
      if (mounted) setState(() => problem = errorText(error, fallback: l10n.chatReadFailure));
      return;
    }
    if (!mounted || busy) return;
    // The drawer has a stable address. Move the previous tree to its own
    // sidecar before reusing that address with a fresh root and order.
    setState(() => busy = true);
    final previous = List.of(turns);
    final before = core.store.snapshot(previous);
    try {
      if (previous.isNotEmpty || core.store.inactive.isNotEmpty) {
        final archive = 'drawer-${ChatCoreController.runId()}';
        await api.saveStudyConversation(workspace, archive, {
          'id': archive,
          'revision': 0,
          'version': 2,
          'context_scope': 'selected',
          'draft': input.text,
          ...before,
        });
      }
      if (!mounted) return;
      core.store.startThread(turns);
      await _save(turns);
      copied.clear();
      anchorTurnId = null;
      _turnKeys.clear();
      thinkingExpanded.clear();
      showScrollDown = false;
      problem = null;
    } catch (error) {
      core.store.restore(before);
      turns = previous;
      problem = errorText(error, fallback: l10n.drawerSaveFailed);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override Future<bool> detachFile(Map turn, Map file) async {
    if (busy || !turns.contains(turn)) return false;
    final previous = turn['files'] as List;
    setState(() {
      busy = true;
      turn['files'] = List.of(previous)..remove(file);
    });
    try {
      await _save(turns);
      return true;
    } catch (_) {
      turn['files'] = previous;
      rethrow;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override ChatBranch versionControls(ChatTurn turn) {
    final store = core.store;
    final versions = store.versions(turns, turn);
    return ChatBranch(
      versions: versions,
      index: versions.indexOf(turn['id']),
      busy: busy || binding > 0,
      select: (id) async {
        if (busy || !turns.contains(turn)) return;
        final old = List.of(turns);
        final before = store.snapshot(turns);
        setState(() {
          busy = true;
          store.select(turns, turn, id);
        });
        try {
          await _save(turns);
        } catch (e) {
          store.restore(before);
          turns = old;
          problem = errorText(e, fallback: l10n.chatBranchFailed);
        } finally {
          if (mounted) setState(() => busy = false);
        }
      },
      edit: () async {
        final value = await editChatQuestion(context, turn['question']);
        if (mounted && value != null) {
          await send(preset: value, retryTurn: turn);
        }
      },
    );
  }

  @override Future<void> regenerate(Map<String, dynamic> turn) async {
    if (busy || binding > 0) return;
    final question = '${turn['question'] ?? ''}'.trim();
    if (question.isEmpty) return;
    await send(preset: question, retryTurn: turn);
  }

  @override bool get dismissible => expanded && !pinned;
  @override int revision = 0, searchTicket = 0, binding = 0;
  @override bool cancelling = false;
  @override void beginFocus() => setState(() => binding++);
  @override void finishFocus() => setState(() => binding--);
  @override Future<void> stop() async {
    if (cancelling) return;
    setState(() => cancelling = true);
    final id = run;
    if (id != null) {
      try {
        await api.cancelCanvasRun(id);
      } catch (error) {
        if (mounted) {
          setState(() {
            cancelling = false;
            problem = errorText(error);
          });
        }
      }
    }
  }

  @override String? problem, run;
  @override Future<void>? loading;
  @override Timer? debounce, draftTimer;
  @override String? pendingDraft;
  @override String observedText = '';
  @override bool restoringDraft = false;
  static final _sessionWrites = Expando<Map<String, Future<void>>>();

  @override void initState() {
    super.initState();
    // Bind the client and session while this canvas is mounted.
    api = owner.widget.api;
    workspace = owner.widget.apiWorkspace;
    canvas = owner.edits.canvasId;
    unawaited(loadShortcuts());
    input.addListener(_draftChanged);
    scroll.addListener(_updateScrollDown);
  }

  @override Map<String, Future<void>> get writes => _sessionWrites[api] ??= {};

  Future<void> _enqueue(Future<void> Function() write) {
    final writes = this.writes;
    final next = (writes[session] ?? Future<void>.value()).then((_) => write());
    final settled = next.catchError((Object _) {});
    writes[session] = settled;
    settled.then((_) {
      if (identical(writes[session], settled)) writes.remove(session);
    });
    return next;
  }

  void _draftChanged() {
    if (input.text == observedText) return;
    observedText = input.text;
    if (restoringDraft) return;
    pendingDraft = input.text;
    draftTimer?.cancel();
    draftTimer = Timer(const Duration(milliseconds: 300), persistDraft);
  }

  @override void persistDraft() {
    draftTimer?.cancel();
    final draft = pendingDraft;
    if (draft == null) return;
    pendingDraft = null;
    unawaited(
      _enqueue(() async {
        for (var attempt = 0; ; attempt++) {
          final current = await api.studyConversation(workspace, session) as Map;
          if ((current['draft'] ?? '') == draft) return;
          try {
            final saved = await api.saveStudyConversation(workspace, session, {
              ...current,
              'version': 2,
              'context_scope': 'selected',
              'draft': draft,
            });
            // A draft-only write can merge with a newer history. Leave our full-turn
            // revision stale in that case so a later send cannot replace those turns.
            if (revision == current['revision']) {
              revision = saved['revision'] as int;
            }
            return;
          } on ApiError catch (error) {
            if (error.status != 409 || attempt >= 2) rethrow;
          }
        }
      }).catchError((Object error) {
        if (mounted) {
          setState(() {
            if (input.text == draft) pendingDraft = draft;
            problem = errorText(error, fallback: l10n.drawerSaveFailed);
          });
        }
      }),
    );
  }

  @override void open() {
    if (!expanded) {
      setState(() => expanded = true);
      widget.onWidthChanged?.call();
    }
    unawaited(
      ensureLoaded().catchError((Object error) {
        if (mounted) setState(() => problem = errorText(error, fallback: l10n.chatReadFailure));
      }),
    );
  }

  @override void togglePin() => setState(() => pinned = !pinned);

  @override void dismiss() {
    if (!expanded) return;
    resizeInk(null);
    setState(() => expanded = false);
    widget.onWidthChanged?.call();
  }

  @override Future<void> ensureLoaded() async {
    if (loaded) return;
    final pending = loading ??= _load();
    try {
      await pending;
    } finally {
      if (identical(loading, pending)) loading = null;
    }
  }

  Future<void> _load() async {
    await writes[session];
    final sessions = await api.canvasSessions(canvas);
    if (!mounted) return;
    // Only the deterministic drawer session belongs in this surface. Saved cards
    // have their own scoped sidecars and can be continued explicitly.
    final data = await api.studyConversation(owner.widget.apiWorkspace, session) as Map;
    if (!mounted) return;
    final saved = (data['turns'] as List? ?? []).whereType<Map>().map(Map<String, dynamic>.from).toList();
    setState(() {
      revision = data['revision'] as int? ?? 0;
      core.store.restore(data);
      core.store.index(saved);
      turns = saved;
      if (input.text.isEmpty && pendingDraft == null) {
        restoringDraft = true;
        input.text = data['draft'] as String? ?? '';
        restoringDraft = false;
      }
      loaded = true;
      problem = null;
    });
    final last = saved.lastOrNull;
    if (last != null && ['preparing', 'running'].contains(last['state'])) {
      final job = last['result']?['run_id'];
      if (job is String && sessions.contains(session)) {
        setState(() {
          busy = true;
          run = job;
        });
        unawaited(_resume(last, job));
      } else {
        last['state'] = 'interrupted';
        last['error'] = l10n.drawerPending;
        setState(() {});
      }
    }
  }

  Future<void> _resume(Map<String, dynamic> turn, String job) async {
    try {
      await _poll(turn, await api.canvasRun(job) as Map);
    } catch (error) {
      if (mounted) setState(() => problem = errorText(error));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          run = null;
        });
      }
    }
  }

  @override void attach(List<Map<String, dynamic>> incoming, StudySnapshot? image) {
    for (final chip in incoming) {
      final duplicate = chips.any(
        (c) =>
            c['kind'] == chip['kind'] &&
            c['object_id'] == chip['object_id'] &&
            c['path'] == chip['path'] &&
            (chip['kind'] == 'card' || jsonEncode(c['anchor']) == jsonEncode(chip['anchor'])),
      );
      if (duplicate) continue;
      if (chips.length >= 16 || (chip['kind'] == 'region' && image != null && snapshots.length >= 2)) {
        owner.toast(l10n.drawerChipLimit, kind: ToastKind.warning);
        break;
      }
      chips.add(chip);
      if (chip['kind'] == 'region' && image != null) {
        snapshots[chip['id'] as String] = image;
      }
    }
    setState(() {});
  }

  @override void allowImage(String key, bool allowed) => setState(() {
    if (allowed) {
      approvedImages.add(key);
    } else {
      approvedImages.remove(key);
    }
  });
  @override void removeChip(Map chip) => setState(() {
    chips.remove(chip);
    final focus = ambientFocus;
    if (focus != null && focus['object_id'] == chip['object_id']) {
      ignoredFocus = focus['id'] as String;
    }
    snapshots.remove(chip['id']);
    approvedImages.remove(chip['id']);
  });
  @override Future<void> continueFrom(StudyCard card, List history, String draft) async {
    open();
    try {
      await ensureLoaded();
      if (!mounted || busy) return;
      for (final t in history.whereType<Map>()) {
        final id = drawerHash('${card.conversationId}/${t['id']}');
        if ([...turns, ...copied].any((e) => e['id'] == id)) continue;
        // Turn-local images are never replayed. Preserve the original sidecar.
        copied.add({...Map<String, dynamic>.from(t), 'id': id});
      }
      if (input.text.isEmpty && draft.isNotEmpty) input.text = draft;
      for (final anchor in card.sources) {
        if (!mounted || anchor.objectId.isEmpty) continue;
        await owner.drawer.startConversation(
          sourceQuery: {
            'objects': [anchor.objectId],
          },
          passageAnchor: anchor,
        );
      }
      if (!mounted) return;
      setState(() {});
      _latest();
    } catch (error) {
      if (mounted) setState(() => problem = errorText(error, fallback: l10n.chatReadFailure));
    }
  }

  void _latest() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && scroll.hasClients) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
    }
  });
  @override void search(String value) {
    final ticket = ++searchTicket;
    debounce?.cancel();
    final term = RegExp(r'(?:^|\s)@([^@\n]*)$').firstMatch(value)?.group(1);
    if (term == null) {
      setState(() {
        if (problem == l10n.chatReferenceFailed) problem = null;
        matches = [];
        cardMatches = [];
        lessonMatches = [];
      });
      return;
    }
    final query = term.trim().toLowerCase();
    final doc = owner.document;
    setState(() {
      if (problem == l10n.chatReferenceFailed) problem = null;
      matches = [];
      lessonMatches = [];
      cardMatches =
          doc?.cards
              .where(
                (c) =>
                    c.onCanvas &&
                    doc.visible(c.layer) &&
                    owner.scene.cardHeader(c).toLowerCase().contains(query),
              )
              .take(8)
              .toList() ??
          [];
    });
    debounce = Timer(const Duration(milliseconds: 140), () async {
      try {
        final result = await api.listCanvasFolder(canvas, '', term.trim());
        if (!mounted || searchTicket != ticket) return;
        setState(
          () => matches = [
            for (final item in (result['items'] as List? ?? []).whereType<Map>())
              if (item['directory'] != true && item['path'] is String) item['path'] as String,
          ].take(8).toList(),
        );
        final scope = await api.canvasSummary(canvas);
        if ((scope['pack_ids'] as List? ?? []).isNotEmpty) {
          final rows = await api.get('${api.canvasPath(canvas)}/course-resources', {'q': query}) as List;
          if (!mounted || searchTicket != ticket) return;
          setState(() => lessonMatches = rows.whereType<Map>().toList());
        }
      } catch (_) {
        if (mounted && ticket == searchTicket && matches.isEmpty && cardMatches.isEmpty) {
          setState(() => problem = l10n.chatReferenceFailed);
        }
      }
    });
  }

  @override void chooseFile(String path) {
    attach([
      {
        'id': studyId(),
        'kind': 'file',
        'path': path,
        'label': file_path.posix.basename(path).characters.take(100).toString(),
      },
    ], null);
    input.text = input.text.replaceFirst(RegExp(r'@[^@\n]*$'), '');
    input.selection = TextSelection.collapsed(offset: input.text.length);
    search(input.text);
  }

  Future<void> _save(List<Map<String, dynamic>> next) {
    draftTimer?.cancel();
    pendingDraft = null;
    final draft = input.text;
    final history = jsonDecode(jsonEncode(core.store.snapshot(next))) as Map<String, dynamic>;
    return _enqueue(() async {
      final result = await api.saveStudyConversation(workspace, session, {
        'version': 2,
        'id': session,
        'revision': revision,
        'context_scope': 'selected',
        'draft': draft,
        ...history,
      });
      revision = result['revision'] as int;
    });
  }

  @override Future<void> send({String? preset, String? intent, Map<String, dynamic>? shortcut, Map<String, dynamic>? retryTurn}) async {
    if (core.pendingFiles > 0) {
      owner.toast(l10n.attUpload);
      return;
    }
    final digest = intent == 'digest' || retryTurn?['digest'] == true && retryTurn?['question'] == preset;
    if (digest) intent = 'digest';
    final files = digest ? const [] : List.of(retryTurn == null ? core.files : (retryTurn['files'] as List? ?? []));
    final question = (preset ?? input.text).trim();
    if (question.isEmpty || busy || binding > 0) return;
    try {
      await ensureLoaded();
    } catch (error) {
      if (mounted) setState(() => problem = errorText(error, fallback: l10n.chatReadFailure));
      return;
    }
    // Opening the saved session can resume a job while a new question is typed.
    if (!mounted || busy || binding > 0) return;
    if (retryTurn != null && !turns.contains(retryTurn)) return;
    if (retryTurn != null && question == retryTurn['question'] &&
        (retryTurn['state'] == 'error' || retryTurn['result']?['recovery_action'] != null)) {
      final retry = shortcutRetries[retryTurn['id']];
      intent ??= retry?.intent;
      shortcut ??= retry?.shortcut;
    }
    final draft = input.text;
    final focus = digest ? <Map<String, dynamic>>[] : retryTurn == null
        ? List.of(chips)
        : [
            for (final c in (retryTurn['chips'] as List? ?? []).whereType<Map>())
              Map<String, dynamic>.from(c),
          ];
    final ambient = digest ? null : retryTurn == null ? ambientFocus : retryTurn['ambient_focus'];
    final useVisuals = !digest && visuals;
    final mode = studyMode=='handout' && (intent=='widget'||shortcut?['outputMode']=='widget') ? 'handout' : intent == 'hint' ? 'socratic' : intent == 'quiz' ? 'quiz' : intent != null || retryTurn != null ? 'chat' : studyMode;
    final apply = autoApply && mode == 'propose';
    if ((studyMode=='chat'||studyMode=='socratic') && (intent=='widget'||shortcut?['outputMode']=='widget')) return;
    final inheriting = retryTurn == null && !digest ? List.of(copied) : <Map<String, dynamic>>[];
    final receiptTurn = retryTurn ?? turns.lastOrNull;
    final receipts = {
      for (final a in (receiptTurn?['attachments'] as List? ?? []).whereType<Map>())
        a['id']: Map<String, dynamic>.from(a),
    };
    final viewport = owner.viewport.visibleWorld;
    final images = {for (final key in approvedImages) key: snapshots[key]};
    final client = api;
    setState(() {
      busy = true;
      cancelling = false;
      problem = null;
    });
    Map<String, dynamic>? pending;
    bool admitted = false;
    try {
      final reuse =
          retryTurn != null &&
          identical(turns.lastOrNull, retryTurn) &&
          question == retryTurn['question'] &&
          (retryTurn['state'] == 'error' || retryTurn['result']?['recovery_action'] != null);
      if (!reuse && !core.store.canAppend(turns, inheriting.length + 1)) {
        throw UserFacingError(l10n.drawerFull);
      }
      final doc = owner.document;
      final collecting = shortcut?['outputMode'] == 'collect';
      final target = collecting ? doc?.cardById(shortcut!['target'] as String) : null;
      final flushed = await owner.mount.flush();
      if (!mounted || cancelling) return;
      if (!identical(doc, owner.document)) {
        throw UserFacingError(l10n.studySelectionChanged);
      }
      if (!flushed) {
        throw UserFacingError(
          owner.repository.persistence.remotePending ||
                  (owner.repository.saveError is ApiError &&
                      (owner.repository.saveError as ApiError).status == 409)
              ? l10n.studyConversationConflict
              : l10n.studySaveFailed,
        );
      }
      final attachments = <Map<String, dynamic>>[], archived = <Map<String, dynamic>>[];
      for (final c in focus) {
        if (!mounted || cancelling) break;
        final shot = images[c['id']];
        final a = !useVisuals
            ? null
            : shot == null
            ? receipts[c['attachment_id']]
            : await shot.upload(api, workspace);
        if (a != null) attachments.add(a);
        archived.add({...c, if (a != null) 'attachment_id': a['id']});
      }
      final interrupted = !mounted || cancelling;
      if (interrupted && (retryTurn != null || attachments.isEmpty)) return;
      final id = reuse ? retryTurn['id'] as String : studyId();
      final next = <String, dynamic>{
        'id': id,
        'topicId':retryTurn?['topicId']??(intent=='digest'?turns.last['topicId']:topicFor(turns,archived,ambient,question,id)),
        if(intent=='digest')'digest':true,
        'question': question,
        'answer': '',
        'state': interrupted ? 'cancelled' : 'preparing',
        'context_scope': 'selected',
        'chips': archived,
        if (files.isNotEmpty) 'files': files,
        'ambient_focus': ?ambient,
        'attachments': attachments,
      };
      if (interrupted) {
        // A consented upload may finish after the drawer closes. Keep those
        // bytes with the cancelled turn in the originating session.
        await _enqueue(() async {
          for (var attempt = 0; ; attempt++) {
            final current = await api.studyConversation(workspace, session) as Map;
            final updatedTurns = [
              for (final t in current['turns'] as List) Map<String, dynamic>.from(t as Map),
              next,
            ];
            try {
              final saved = await api.saveStudyConversation(workspace, session, {
                ...current,
                'version': 2,
                'context_scope': 'selected',
                ...(ConversationStore()..restore(current)).snapshot(updatedTurns),
              });
              if (mounted) {
                revision = saved['revision'] as int;
                turns = updatedTurns;
              }
              return;
            } on ApiError catch (error) {
              if (error.status != 409 || attempt >= 2) rethrow;
            }
          }
        });
        return;
      }
      final previous = List.of(turns);
      final before = core.store.snapshot(turns);
      if (reuse) {
        turns.removeLast();
      } else if (retryTurn != null) {
        core.store.fork(turns, turns.indexOf(retryTurn));
      }
      final updated = [...turns, ...inheriting, next];
      try {
        await _save(updated);
      } catch (_) {
        core.store.restore(before);
        turns = previous;
        rethrow;
      }
      if (!mounted) return;
      if (retryTurn == null && !digest) core.sentFiles(api, session);
      pending = next;
      turns = updated;
      rememberShortcut(id, intent, shortcut);
      copied.removeWhere(inheriting.contains);
      if (cancelling) {
        next['state'] = 'cancelled';
        await _save(turns);
        return;
      }
      final response = await client.startCanvasRun({
        ...owner.widget.agentWorkspace,
        'question': question,
        'context_scope': 'selected',
        if (inheriting.isNotEmpty)
          'continued_turn_ids': [
            for (final t in inheriting.skip(math.max(0, inheriting.length - 8))) t['id'],
          ],
        'conversation_id': session,
        'turn_id': id,
        'selection': {'revision': owner.document!.revision},
        'attachments': attachments,
        'drawer': {
          'canvas_id': canvas,
          'session_id': session,
          'turn_id': id,
          'viewport': [viewport.left, viewport.top, viewport.width, viewport.height],
          'chips': archived,
          'ambient_focus': ?ambient,
          'allow_visuals': useVisuals,
          'auto_apply': apply,
          'intent': ?intent,
          'shortcut': ?shortcut,
          if (mode == 'handout' || mode == 'socratic') 'skill': mode,
          if (mode == 'propose' || intent == 'widget' || shortcut?['outputMode'] == 'widget') 'proposal_grant': true,
          if (mode == 'quiz') 'quiz_grant': true,
        },
      }) as Map;
      if (!mounted || cancelling) {
        await client.cancelCanvasRun(response['id'] as String);
        if (mounted) {
          next['state'] = 'cancelled';
          await _save(turns);
        }
        return;
      }
      admitted = true;
      run = response['id'] as String;
      setState(() {
        final consumed = focus.map((chip) => chip['id']).toSet();
        chips.removeWhere((chip) => consumed.contains(chip['id']));
        for (final c in focus) {
          snapshots.remove(c['id']);
          approvedImages.remove(c['id']);
        }
        if (preset == null && input.text == draft) input.clear();
        matches = [];
        cardMatches = [];
        lessonMatches = [];
        searchTicket++;
        anchorTurnId = id;
        next['result'] = {'run_id': run};
        next['state'] = 'running';
      });
      _scrollToTurn(id);
      await _save(turns);
      if (!mounted) return;
      await _poll(next, response);
      if (!mounted || cancelling || doc != owner.document) return;
      if (collecting && next['state'] == 'done' && doc != null) {
        await collectAnswer(doc, target, next, archived, ambient, images);
      }
      if (mounted && intent == 'transcribe' && next['state'] == 'done' && doc != null &&
          images.length == 1 && images.values.single != null) {
        placeFairCopy(doc, images.values.single!, next['answer'] as String);
        await owner.mount.flush();
      }
    } catch (error) {
      if (!mounted) return;
      if (pending != null && !admitted) {
        pending['state'] = 'error';
        pending['error'] = errorText(error);
        try {
          await _save(turns);
        } catch (_) {
          loaded = false;
        }
      } else {
        loaded = false;
      }
      if (mounted) setState(() => problem = errorText(error));
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          run = null;
        });
      }
    }
  }

  Future<void> _poll(Map<String, dynamic> turn, Map status) async {
    while (mounted) {
      final state = status['state'] ?? 'preparing';
      final live = '${status['answer'] ?? ''}';
      final partial = '${status['partial_answer'] ?? ''}';
      turn['answer'] = live.isNotEmpty ? live : partial;
      if (status['activities'] is List) {
        turn['activities'] = status['activities'];
      }
      final liveThinking = '${status['thinking'] ?? ''}';
      if (liveThinking.isNotEmpty) {
        turn['thinking'] = liveThinking;
        if (status['thinking_ms'] is num) {
          turn['thinking_ms'] = (status['thinking_ms'] as num).toInt();
        }
      }
      if (!['preparing', 'running'].contains(state)) {
        activityExpanded.remove(turn['id']);
        turn.remove('activities');
        turn.addAll({
          'state': state,
          'result': status,
          'context_key': status['context_key'] ?? '',
          'error': status['error'] ?? '',
        });
        if (state == 'error' && chips.isEmpty && input.text.isEmpty) {
          final failedChips = (turn['chips'] as List? ?? []).whereType<Map>();
          if (failedChips.isNotEmpty) {
            chips.addAll([for (final c in failedChips) Map<String, dynamic>.from(c)]);
          }
        }
        setState(() {});
        _scheduleScrollCheck();
        await _save(turns);
        return;
      }
      liveReply.value++;
      _scheduleScrollCheck();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      if (!mounted) return;
      status = await api.canvasRun(run!) as Map;
      if (!mounted) return;
    }
  }

  @override void dispose() {
    debounce?.cancel();
    input.removeListener(_draftChanged);
    scroll.removeListener(_updateScrollDown);
    persistDraft();
    liveReply.dispose();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override Widget build(BuildContext context) => surface(context);
}
