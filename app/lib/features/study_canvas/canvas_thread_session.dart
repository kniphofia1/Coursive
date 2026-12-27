import '../../core/api.dart' show errorText;
import 'canvas_ports.dart';
import 'study_conversation_ui.dart';
import '../../core/chat_core.dart';
import '../../l10n/l10n.dart';
import '../assistant/assistant_controller.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'study_attachment.dart';
import 'study_citations.dart';
import 'study_document.dart';
import 'study_query.dart';
import 'study_visual.dart';
import 'text_fingerprint.dart';

/// One run per card, retained by the open canvas even when the corresponding
/// reader or aside is offscreen. Only ending the canvas session cancels a run.
class CanvasThreadSession extends CanvasThreadSessionBase with CanvasThreadPresentation {
  CanvasThreadSession(this.owner, this.threadCard, this.initialData);
  @override
  final CanvasScope owner;
  @override
  StudyCard threadCard;
  @override
  final Map? initialData;
  bool _closed = false;
  @override
  bool get mounted => !_closed && owner.mounted && !owner.repository.disposed;
  @override
  BuildContext get context => owner.context;
  @override
  void change(VoidCallback mutation) {
    if (!mounted) return;
    mutation();
    notifyListeners();
  }

  @override
  final input = TextEditingController();
  @override
  Map<String, dynamic>? data;
  @override
  Map? preview, live;
  @override
  final pendingSnapshots = <StudySnapshot>[];
  @override
  List get attachments => data!['draft_attachments'] as List;
  @override
  final visuals = <String, Map<String, dynamic>>{};
  @override
  final visualFingerprints = <String, String>{};
  @override
  String? error, runId, referenceNotice;
  @override
  bool busy = false, loading = false;
  bool _stopRequested = false;
  @override
  Timer? saveTimer, pollTimer;
  @override
  int asideAnswerVersion = 0;
  Future<bool> _saving = Future.value(true);
  @override
  Map<String, dynamic> get query => jsonDecode(jsonEncode(data!['query'])) as Map<String, dynamic>;
  @override
  final core = ChatCoreController();
  @override
  List get turns => data!['turns'] as List;
  StudyAnchor? get _asideAnchor => threadCard.passageAside ? threadCard.sources.firstOrNull : null;
  @override
  bool get usesCourseSources => data?['context_scope'] == 'course';

  @override
  void setCourseScope(bool enabled) {
    if (owner.widget.standalone || data == null || busy || usesCourseSources == enabled) {
      return;
    }
    change(() => data!['context_scope'] = enabled ? 'course' : 'selected');
    unawaited(save());
  }

  @override
  Future<void> load() async {
    try {
      final value = await owner.widget.api.studyConversation(
        owner.widget.apiWorkspace,
        threadCard.conversationId,
      );
      if (!mounted) return;
      data = Map<String, dynamic>.from(value as Map);
      core.store.restore(data!);
      core.store.index(turns);
      data!['draft_attachments'] ??= <dynamic>[];
      data!['context_scope'] ??=
          _asideAnchor != null && !owner.widget.standalone && (data!['revision'] ?? 0) == 0
          ? 'course'
          : 'selected';
      final draft = '${data!['draft'] ?? ''}', passage = _asideAnchor;
      // Earlier builds placed their suggested question in the editable draft.
      final generatedDraft = passage != null && draft == '「${passage.quote}」\n${l10n.studyPassageQuestion}';
      input.text = generatedDraft ? '' : draft;
      for (final t in turns) {
        studyUpgradeCitations(t as Map);
        if (t['state'] == 'running' || t['state'] == 'preparing') {
          t['state'] = 'interrupted';
          t['error'] = l10n.studyTurnReopened;
        }
      }
      change(() {});
      summarize();
      if (generatedDraft) {
        await save();
        if (!mounted) return;
      }
      final initial = initialData;
      if (initial != null && (data!['revision'] as num) == 0) {
        input.text = '${initial['draft'] ?? ''}';
        await bind(
          Map<String, dynamic>.from(initial['query'] as Map),
          (initial['visuals'] as List).cast<Map<String, dynamic>>(),
        );
        if (initial['snapshot'] is StudySnapshot) {
          await attachSnapshot(initial['snapshot'] as StudySnapshot);
        }
        // Apply the initial question or open the requested source chooser.
        owner.drawer.initialConversations.remove(threadCard.id);
        if (!mounted) return;
        if (initial['send'] is String) {
          data!['allow_images'] = initial['allow_images'] == true;
          input.text = initial['send'] as String;
          await start();
        } else if (initial['pick'] == true) {
          await pickSources();
        }
      } else {
        await refreshContext();
      }
    } catch (e) {
      if (mounted) change(() => error = errorText(e));
    }
  }

  @override
  /// Tells this conversation's node how far it went.
  void summarize() {
    if (data == null || owner.repository.disposed) return;
    final summary = <String, Object>{
      'turns': turns.length,
      'last': turns.isEmpty ? '' : '${(turns.last as Map)['question'] ?? ''}',
    };
    if (threadCard.canvasAside && turns.isNotEmpty) {
      var question = '${(turns.first as Map)['question'] ?? ''}';
      // Older drafts embedded the source quotation before the question.
      final quote = _asideAnchor?.quote ?? '';
      final prefix = '「$quote」\n';
      if (quote.isNotEmpty && question.startsWith(prefix)) {
        question = question.substring(prefix.length);
      }
      summary['first'] = question.trim().replaceAll(RegExp(r'\s+'), ' ');
    }
    if (mapEquals(owner.drawer.threadSummary[threadCard.id], summary)) return;
    owner.drawer.threadSummary[threadCard.id] = summary;
    owner.drawer.threadTick.value++;
    if (threadCard.collapsed && threadCard.canvasAside) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !threadCard.collapsed) return;
        owner.update(() {
          owner.scene.fitFoldedAside(threadCard);
          if (owner.edits.selection.contains(threadCard.id)) {
            owner.edits.selectionBounds = owner.edits.boundsOfSelection();
          }
        });
        owner.scene.invalidateScene();
      });
    }
  }

  @override
  Future<bool> flush() async {
    // A completed autosave may have failed. Retry the latest snapshot in
    // the switch lease, and veto release if the draft is still not durable.
    while (true) {
      if (saveTimer?.isActive == true) return save();
      final pending = _saving;
      final saved = await pending;
      if (pending != _saving || saveTimer?.isActive == true) continue;
      return saved || await save();
    }
  }

  @override
  Future<bool> save() async {
    saveTimer?.cancel();
    if (data == null) return false;
    summarize();
    data!.remove('activeLeafId');
    data!.addAll(core.store.snapshot(turns));
    final snapshot = jsonDecode(jsonEncode(data!)) as Map;
    snapshot['draft'] = input.text;
    snapshot['version'] = 2;
    return _saving = _saving.then((_) async {
      snapshot['revision'] = data!['revision'];
      try {
        final out = await owner.widget.api.saveStudyConversation(
          owner.widget.apiWorkspace,
          threadCard.conversationId,
          snapshot,
        );
        data!['revision'] = out['revision'];
        data!['version'] = 2;
        return true;
      } catch (e) {
        if (mounted) {
          change(() => error = l10n.studyConversationSaveFailed(errorText(e)));
        }
        return false;
      }
    });
  }

  @override
  Future<void> attachSnapshot(StudySnapshot snapshot) async {
    if (data == null) return;
    if (!pendingSnapshots.contains(snapshot)) {
      // The limit is said where the shots are, not thrown at the canvas.
      if (attachments.length + pendingSnapshots.length >= 2) {
        change(() => error = l10n.studySelectionImageLimit);
        return;
      }
      pendingSnapshots.add(snapshot);
    }
    change(() {});
    try {
      final attachment = await snapshot.upload(owner.widget.api, owner.widget.apiWorkspace);
      if (!mounted) return;
      pendingSnapshots.remove(snapshot);
      if (!attachments.any((a) => a['id'] == attachment['id'])) {
        attachments.add(attachment);
      }
      await save();
    } catch (e) {
      if (mounted) change(() => error = errorText(e));
    } finally {
      if (mounted) change(() {});
    }
  }

  @override
  Future<void> bind(Map<String, dynamic> added, List<Map<String, dynamic>> images) async {
    if (data == null || busy || loading) return;
    final previous = query;
    final q = query;
    q['objects'] = <String>{
      ...((q['objects'] as List?) ?? []).cast<String>(),
      ...((added['objects'] as List?) ?? []).cast<String>(),
    }.toList();
    final replaced = (added['objects'] as List? ?? []).toSet();
    if (replaced.contains((q['selection'] as Map?)?['object_id'])) {
      q['selection'] = {};
    }
    for (final key in ['selections', 'object_pages', 'object_video_ms', 'video_ranges']) {
      (q[key] as Map?)?.removeWhere((id, _) => replaced.contains(id));
    }
    if ((added['selection'] as Map?)?.isNotEmpty == true) {
      q['selection'] = added['selection'];
    }
    if (added['include_video'] == true) {
      q['include_video'] = true;
      q['video_ms'] = added['video_ms'];
      q.remove('from_ms');
      q.remove('to_ms');
    }
    q['selections'] = {...?q['selections'] as Map?, ...?added['selections'] as Map?};
    q['object_pages'] = {...?q['object_pages'] as Map?, ...?added['object_pages'] as Map?};
    q['object_video_ms'] = {...?q['object_video_ms'] as Map?, ...?added['object_video_ms'] as Map?};
    visuals.removeWhere((id, _) => studyVisualBindingChanged(id, previous, q));
    visualFingerprints.removeWhere((id, _) => !visuals.containsKey(id));
    data!['query'] = q;
    for (final image in images) {
      visuals['${image['source_id']}'] = image;
      visualFingerprints.remove('${image['source_id']}');
    }
    await save();
    await refreshContext();
  }

  @override
  Future<bool> refreshContext() async {
    if (data == null || !mounted) return false;
    bool repaired = false;
    change(() => loading = true);
    try {
      if (!await owner.mount.flush()) {
        if (mounted) {
          change(() {
            error = owner.repository.remotePending
                ? l10n.studyConversationConflict
                : l10n.studyConversationUnsaved;
            preview = null;
          });
        }
        return false;
      }
      if (!mounted || owner.document == null) return false;
      final previous = query;
      final d = owner.document!;
      final q = reconcileStudyQuery(previous, d);
      repaired = jsonEncode(previous) != jsonEncode(q);
      final passage = _asideAnchor;
      if (passage != null) _bindAsidePassage(d, q, passage);
      final bindingChanged = jsonEncode(previous) != jsonEncode(q);
      q['revision'] = d.revision;
      data!['query'] = q;
      if (bindingChanged) {
        if (repaired) referenceNotice = l10n.studyReferencesRemoved;
        // Removing unrelated video timing fields must not discard a fresh PDF
        // crop. Revoke only attachments whose actual source binding changed.
        visuals.removeWhere((id, _) => studyVisualBindingChanged(id, previous, q));
        visualFingerprints.removeWhere((id, _) => !visuals.containsKey(id));
        if (!await save() || !mounted) return true;
      }
      final out = await owner.widget.api.studyContext(owner.widget.apiWorkspace, q);
      if (mounted) {
        change(() {
          preview = out as Map;
          final ids = (preview!['sources'] as List).map((s) => '${s['id']}').toSet();
          visuals.removeWhere((id, _) => !ids.contains(id));
          visualFingerprints.removeWhere((id, _) => !visuals.containsKey(id));
          for (final source in preview!['sources'] as List) {
            final id = '${source['id']}';
            if (visuals.containsKey(id)) {
              visualFingerprints.putIfAbsent(id, () => _fingerprint(source as Map));
            }
          }
          error = null;
        });
      }
    } catch (e) {
      if (mounted) {
        change(() {
          error = errorText(e);
          preview = null;
        });
      }
    } finally {
      if (mounted) change(() => loading = false);
    }
    return repaired;
  }

  void _bindAsidePassage(StudyDocument d, Map<String, dynamic> query, StudyAnchor passage) {
    final id = passage.objectId;
    final source = d.cards.where((c) => c.id == id && d.visible(c.layer)).firstOrNull;
    if (source == null) return;
    final objects = query['objects'] as List? ?? const [];
    if (!objects.contains(id)) query['objects'] = [id, ...objects];

    final text = source.contentText;
    final hash = source.markdownReader ? textFingerprint(source.text) : null;
    final exact =
        passage.start >= 0 &&
        passage.end > passage.start &&
        passage.end <= text.length &&
        text.substring(passage.start, passage.end) == passage.quote &&
        (hash == null || passage.fingerprint == hash || passage.fingerprint == 'source-$hash');
    final active = query['selection'] as Map?;
    final selections = query['selections'] as Map?;
    selections?.remove(id);
    if (active == null || active.isEmpty || active['object_id'] == id) {
      query['selection'] = exact ? owner.reader.passageQuery(passage)['selection'] : <String, dynamic>{};
    } else if (exact) {
      final supplemental = selections ?? <String, dynamic>{};
      supplemental[id] = owner.reader.passageQuery(passage)['selection'];
      query['selections'] = supplemental;
    }
  }

  int _turnsOf(Map source) {
    final objectId = (source['anchor'] as Map?)?['objectId'];
    return owner.document?.cards.where((c) => c.id == objectId).firstOrNull?.quarterTurns ?? 0;
  }

  String _fingerprint(Map source) => studyVisualFingerprint(source, quarterTurns: _turnsOf(source));

  bool _rotatedOnly(String id, Map source) => List.generate(
    4,
    (t) => studyVisualFingerprint(source, quarterTurns: t),
  ).contains(visualFingerprints[id]);

  @override
  /// 「看图」 was off when this selection was bound, so nothing was captured.
  /// Opting in takes the screenshot now, while the canvas still shows exactly
  /// that selection; otherwise crops are rebuilt or reported at send.
  Future<void> captureBound() async {
    final bound = query['selection'];
    if (owner.edits.regionSelection == null ||
        bound is! Map ||
        bound.isEmpty ||
        jsonEncode(bound) != jsonEncode(owner.edits.detail.json())) {
      return;
    }
    try {
      final snapshot = await owner.transfer.prepareSelectionSnapshot();
      if (mounted) await attachSnapshot(snapshot);
    } catch (e) {
      if (mounted) change(() => error = errorText(e));
    }
  }

  @override
  Future<void> removeSource(Map source) async {
    final q = query;
    final id = source['anchor']['objectId'];
    if (source['id'] == 'lecture-video') q['include_video'] = false;
    q['objects'] = (q['objects'] as List? ?? []).where((v) => v != id).toList();
    if (source['id'] == 'selected-ink' || (q['selection'] as Map?)?['object_id'] == id) {
      q['selection'] = {};
    }
    (q['selections'] as Map?)?.remove(id);
    (q['object_pages'] as Map?)?.remove(id);
    visuals.remove(source['id']);
    visualFingerprints.remove(source['id']);
    data!['query'] = q;
    await save();
    await refreshContext();
  }

  @override
  /// Asks the composer's question, [question], or again a failed [retry]
  Future<void> start({Map? retry, String? question}) async {
    question = (question ?? retry?['question'] as String? ?? input.text).trim();
    if (question.isEmpty || busy || loading || data == null) return;
    if (core.pendingFiles > 0) {
      owner.toast(l10n.attUpload);
      return;
    }
    if (pendingSnapshots.isNotEmpty) return;
    final sentAttachments = jsonDecode(jsonEncode(retry?['attachments'] ?? attachments)) as List;
    final sentScope = retry?['context_scope'] ?? data!['context_scope'];
    _stopRequested = false;
    runId = null;
    change(() => busy = true);
    bool repaired;
    final assistant = context.read<AssistantController?>();
    try {
      await assistant?.waitForPreferences();
      repaired = await refreshContext();
    } catch (e) {
      if (mounted) {
        change(() {
          busy = false;
          error = errorText(e);
        });
      }
      return;
    }
    if (repaired || preview == null || !mounted || _stopRequested) {
      if (mounted) change(() => busy = false);
      return;
    }
    // The first ink question stores its approved crop on the turn. After a
    // restart the in-memory preview is gone, but that same attachment is still
    // available to the host, which verifies the current selection fingerprint.
    final reuseInkSnapshot =
        sentAttachments.isEmpty &&
        visuals.isEmpty &&
        data!['allow_images'] == true &&
        (preview!['sources'] as List).any((s) => s['kind'] == 'ink') &&
        turns
            .takeWhile((t) => retry == null || t['id'] != retry['id'])
            .any((t) => t['state'] == 'done' && (t['attachments'] as List? ?? const []).isNotEmpty);
    if (!reuseInkSnapshot && sentAttachments.isEmpty && data!['allow_images'] == true) {
      try {
        if (visuals.length > 2) {
          throw FormatException(l10n.studySelectionImageLimit);
        }
        for (final source in preview!['sources'] as List) {
          final id = '${source['id']}';
          if (visuals.containsKey(id) && visualFingerprints[id] != _fingerprint(source as Map)) {
            // Only the card turned: the approved region is unchanged, so the
            // crop is rebuilt below with the new rotation.
            final region = (source['anchor'] as Map?)?['region'] as List?;
            if (_rotatedOnly(id, source) && region != null && region.isNotEmpty) {
              visuals.remove(id);
              visualFingerprints.remove(id);
            } else {
              change(() {
                busy = false;
                error = l10n.studyVisualChanged;
              });
              return;
            }
          }
          if (source['kind'] == 'ink' && !visuals.containsKey(id)) {
            throw FormatException(l10n.studyVisualExpired);
          }
          final region = (source['anchor'] as Map?)?['region'] as List?;
          if (!visuals.containsKey(id) && region != null && region.isNotEmpty) {
            if (visuals.length >= 2) {
              throw FormatException(l10n.studySelectionImageLimit);
            }
            final objectId = source['anchor']['objectId'];
            final card = owner.document!.cards.where((c) => c.id == objectId).firstOrNull;
            final restored = await restoreStudyVisual(
              source as Map,
              owner.widget.api.studyImageBytes,
              quarterTurns: card?.quarterTurns ?? 0,
              cardSize: card != null && const {'image', 'pdf'}.contains(card.type) ? card.rect.size : null,
            );
            if (!mounted || _stopRequested) {
              if (mounted) change(() => busy = false);
              return;
            }
            visuals[id] = restored;
            visualFingerprints[id] = _fingerprint(source);
          }
        }
      } catch (e) {
        if (mounted) {
          change(() {
            busy = false;
            error = errorText(e);
          });
        }
        return;
      }
    }
    if (!core.store.canAppend(turns)) {
      change(() {
        busy = false;
        error = l10n.studyConversationFull;
      });
      return;
    }
    if (retry != null) {
      if (!turns.contains(retry)) return;
      core.store.fork(turns, turns.indexOf(retry));
    }
    final turn = <String, dynamic>{
      'id': studyId(),
      'question': question,
      'answer': '',
      'context_key': '',
      'state': 'preparing',
    };
    turn.remove('error');
    turn['state'] = 'preparing';
    turn['attachments'] = sentAttachments;
    final files = List.of(retry == null ? core.files : (retry['files'] as List? ?? []));
    if (files.isNotEmpty) turn['files'] = files;
    turn['context_scope'] = sentScope;
    turns.add(turn);
    if (retry == null) {
      attachments.removeWhere((a) => sentAttachments.any((v) => v['id'] == a['id']));
    }
    // Recovery can take time; keep a newer draft, including when retrying history.
    if (retry == null && input.text.trim() == question) input.clear();
    change(() {
      busy = true;
      error = null;
      referenceNotice = null;
      live = null;
    });
    final saved = await save();
    if (saved && retry == null) {
      core.sentFiles(owner.widget.api, threadCard.conversationId);
    }
    if (!mounted) return;
    if (!saved) {
      if (retry == null && input.text.isEmpty) {
        turns.remove(turn);
        input.text = question;
        for (final a in sentAttachments) {
          if (!attachments.any((v) => v['id'] == a['id'])) attachments.add(a);
        }
      } else {
        turn['state'] = 'error';
        turn['error'] = error;
      }
      change(() => busy = false);
      await save();
      return;
    }
    if (_stopRequested) {
      turn['state'] = 'cancelled';
      change(() => busy = false);
      await save();
      return;
    }
    try {
      final selection = query;
      final passage = _asideAnchor;
      final needsExcerpt =
          passage != null &&
          passage.quote.isNotEmpty &&
          (selection['objects'] as List?)?.contains(passage.objectId) == true &&
          (selection['selection'] as Map?)?['object_id'] != passage.objectId &&
          !(selection['selections'] as Map? ?? const {}).containsKey(passage.objectId);
      final out = await owner.widget.api.startCanvasRun({
        ...owner.widget.agentWorkspace,
        'conversation_id': threadCard.conversationId,
        'turn_id': turn['id'],
        'question': question,
        if (needsExcerpt) 'selected_excerpt': {'object_id': passage.objectId, 'text': passage.quote},
        if (assistant?.explicitModelChoice case final choice?)
          'model_choice': {'provider': choice['provider'], 'model': choice['model']},
        'selection': selection,
        'attachments': sentAttachments,
        'context_scope': sentScope,
        if (reuseInkSnapshot) 'history_images': 'same_selection',
        if (data!['allow_images'] != true) 'history_images': 'off',
        'allow_images': !reuseInkSnapshot && sentAttachments.isEmpty && data!['allow_images'] == true,
        if (data!['allow_images'] == true && (sentAttachments.isNotEmpty || reuseInkSnapshot))
          'allow_source_images': true,
        'visuals': sentAttachments.isEmpty && data!['allow_images'] == true ? visuals.values.toList() : [],
      });
      runId = '${out['id']}';
      // The message ID is stable; the asynchronous job has its own runId.
      // Replacing it here races the runner's saved-history cutoff read.
      turn['state'] = 'running';
      if (!mounted || _stopRequested) {
        turn['state'] = mounted ? 'cancelled' : 'interrupted';
        await owner.widget.api.cancelCanvasRun(runId!);
        await save();
        if (mounted) change(() => busy = false);
        return;
      }
      await save();
      await poll(turn);
    } catch (e) {
      turn['state'] = 'error';
      turn['error'] = errorText(e);
      if (mounted) {
        change(() {
          busy = false;
          error = errorText(e);
        });
      }
      await save();
    }
  }

  @override
  Future<void> stop() async {
    _stopRequested = true;
    final id = runId;
    if (id == null) return;
    try {
      await owner.widget.api.cancelCanvasRun(id);
    } catch (e) {
      if (mounted) change(() => error = errorText(e));
    }
  }

  @override
  Future<void> poll(Map turn) async {
    try {
      final out = await owner.widget.api.canvasRun(runId!);
      if (!mounted) return;
      change(() => live = out as Map);
      if (out['state'] == 'done') {
        turn['answer'] = out['answer'];
        turn['context_key'] = out['context_key'];
        turn['state'] = 'done';
        // Keep only answer provenance. Older hosts' operations must never run here.
        turn['result'] = {
          'sources': out['sources'] ?? [],
          if (out['schema_version'] == 2) ...{
            'schema_version': 2,
            'evidence': out['evidence'] ?? [],
            'suggestions': out['suggestions'] ?? [],
          },
        };
        runId = null;
        change(() {
          busy = false;
          if (threadCard.canvasAside && identical(turn, turns.lastOrNull)) {
            asideAnswerVersion++;
          }
        });
        await save();
      } else if (out['state'] == 'error' || out['state'] == 'cancelled') {
        turn['state'] = out['state'];
        turn['error'] = out['error'];
        runId = null;
        change(() => busy = false);
        await save();
      } else {
        pollTimer = Timer(const Duration(milliseconds: 700), () => poll(turn));
      }
    } catch (e) {
      turn['state'] = 'error';
      turn['error'] = errorText(e);
      if (mounted) change(() => busy = false);
      await save();
    }
  }

  @override
  void dispose() {
    saveTimer?.cancel();
    pollTimer?.cancel();
    _stopRequested = true;
    if (data != null) {
      for (final turn in turns) {
        if (turn['state'] == 'preparing' || turn['state'] == 'running') {
          turn['state'] = 'interrupted';
        }
      }
    }
    if (busy && runId != null) {
      unawaited(owner.widget.api.cancelCanvasRun(runId!).catchError((_) => null));
    }
    if (data != null && !owner.widget.api.leases.frozen) unawaited(save());
    input.dispose();
    _closed = true;
    super.dispose();
  }
}
