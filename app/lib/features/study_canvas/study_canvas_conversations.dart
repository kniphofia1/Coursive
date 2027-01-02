import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart' hide DrawerController;

import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import '../../widgets/ui_fabric/fabric_parser.dart';
import '../chat/chat_canvas_actions.dart';
import '../chat/chat_session_adapter.dart';
import 'canvas_thread_session.dart';
import 'model/study_context.dart';
import 'model/study_document.dart';
import 'model/study_transform.dart';
import 'scope/canvas_config.dart';
import 'scope/canvas_ports.dart';
import 'selection/study_agent_ui.dart';
import 'selection/study_evidence.dart';
import 'selection/study_ui_fabric_bridge.dart';
import 'study_conversation_ui.dart';

class DrawerController extends DrawerBase with StudyAgentUI, StudyAssistant, StudyModules, CanvasDrawerActions {
  DrawerController(super.canvasScope);
  @override
  final pendingDrawerPastes = <String>{};
  String? _drawerCanvasId;
  var _currentDrawerKey = GlobalKey<CanvasDrawerBase>();
  @override
  GlobalKey<CanvasDrawerBase> get panelKey {
    if (_drawerCanvasId != canvasScope.edits.canvasId) {
      _drawerCanvasId = canvasScope.edits.canvasId;
      _currentDrawerKey = GlobalKey<CanvasDrawerBase>();
    }
    return _currentDrawerKey;
  }

  @override
  final conversationKeys = <String, GlobalKey>{};
  @override
  final threadSessions = <String, CanvasThreadSessionBase>{};
  @override
  void endConversations() {
    for (final session in threadSessions.values) {
      session.dispose();
    }
    threadSessions.clear();
    conversationKeys.clear();
  }

  @override
  final initialConversations = <String, Map>{};
  @override
  String? activeConversation;

  @override
  /// Conversations mounted this session; a hidden one keeps its run going.
  /// Last known turn count and question per conversation, for thread nodes.
  final threadSummary = <String, Map>{};
  @override
  final threadTick = ValueNotifier(0);
  @override
  final messageScroll = <String?, ScrollController>{};

  @override
  List<StudyCard> get threads => document?.cards.where((c) => c.type == 'conversation').toList() ?? [];

  @override
  /// Retain conversation identities and histories without moving saved objects.
  void adoptThreads(StudyDocument d) {
    if (!d.cards.any((c) => c.id == activeConversation)) {
      activeConversation = d.cards
          .where((c) => c.type == 'conversation' && (!c.canvasAside || c.sources.isEmpty))
          .lastOrNull
          ?.id;
    }
  }

  @override
  /// Attach this selection to the drawer without changing the paper or its camera.
  Future<void> startConversation({
    String? send,
    bool bind = true,
    bool allowImages = false,
    bool captureRegion = true,

    StudySnapshot? snapshot,
    Map<String, dynamic>? sourceQuery,
    StudyCard? beside,
    StudyAnchor? passageAnchor,
    String? passageQuote,
  }) async {
    final drawer = panelKey.currentState;
    if (drawer == null || document == null) return;
    drawer.open();
    drawer.beginFocus();
    try {
      final query = sourceQuery ?? (bind ? selectedQuery() : <String, dynamic>{});
      if (snapshot == null && captureRegion && allowImages) {
        snapshot = await canvasScope.transfer.prepareSelectionSnapshot();
      }
      if (!mounted || !drawer.mounted) return;
      final sources = snapshot?.selection['sources'] as List? ?? const [];
      final focus = <Map<String, dynamic>>[];
      if (snapshot != null) {
        var ink = sources.whereType<Map>().where((a) => a['kind'] == 'ink').firstOrNull;
        final bounds = snapshot.selection['bounds'];
        if (ink != null && bounds is List && bounds.length == 4) {
          final region = Rect.fromLTWH(
            (bounds[0] as num).toDouble(),
            (bounds[1] as num).toDouble(),
            (bounds[2] as num).toDouble(),
            (bounds[3] as num).toDouble(),
          );
          final full = document!.linkedInkBounds((ink['stroke_ids'] as List? ?? []).cast<String>());
          if (full != null && full.overlaps(region)) {
            ink = StudyAnchor.fromJson(ink, inkRegion: normalizeRegion(full.intersect(region), full)).json();
          }
        }
        focus.add({
          'id': studyId(),
          'kind': 'region',
          'label': l10n.drawerRegion,
          'anchor': ink ?? {'id': studyId(), 'kind': 'ink', 'region': bounds, 'objectId': ''},
        });
      }
      final effective = snapshot?.query ?? query;
      final ids = <String>{...(effective['objects'] as List? ?? []).whereType<String>(), if (beside != null) beside.id};
      for (final card in document!.cards.where((c) => ids.contains(c.id))) {
        final selection =
            (query['selections'] as Map?)?[card.id] ??
            ((query['selection'] as Map?)?['object_id'] == card.id ? query['selection'] : null);
        StudyAnchor? a = passageAnchor?.objectId == card.id ? passageAnchor : null;
        if (a == null && selection is Map && selection['start'] is int && selection['end'] is int) {
          final start = selection['start'] as int, end = selection['end'] as int;
          if (start >= 0 && end > start && end <= card.contentText.length) {
            final quote = card.contentText.substring(start, end).characters.take(1800).toString();
            a = StudyAnchor(
              id: 'object-${card.id}',
              objectId: card.id,
              kind: 'text',
              start: start,
              end: start + quote.length,
              quote: quote,
            );
          }
        }
        if (a == null && beside == null && card.markdownReader) {
          a = selectedFabricAnchor(canvasScope, card);
        }
        if (a == null && (card.type == 'video' || card.type == 'lecture')) {
          final ms = card.type == 'lecture' ? query['video_ms'] : (query['object_video_ms'] as Map?)?[card.id];
          if (ms is int) {
            a = StudyAnchor(
              id: 'object-${card.id}',
              objectId: card.id,
              kind: 'video',
              timeStartMs: ms,
              timeEndMs: ms + 1,
            );
          }
        }
        final selected = sources.whereType<Map>().where((a) => a['objectId'] == card.id).firstOrNull;
        final region = selection is Map ? selection['region'] : null;
        final page = a?.page ?? (card.type == 'pdfdoc' || region != null ? card.page : 0);
        final label = canvasScope.scene.cardHeader(card);
        focus.add({
          'id': studyId(),
          'kind': a == null ? 'card' : 'passage',
          'label': (page > 0 ? '$label · P$page' : label).characters.take(100).toString(),
          'object_id': card.id,
          if (a != null)
            'anchor': a.json()
          else if (page > 0)
            'anchor': {
              ...StudyAnchor(id: studyId(), objectId: card.id, kind: 'pdf', page: page).json(),
              'region': ?region,
            }
          else
            'anchor': ?selected,
          if (a != null && a.quote.isNotEmpty) 'quote': (passageQuote ?? a.quote).characters.take(1800).toString(),
        });
      }
      drawer.attach(focus, snapshot);
    } catch (error) {
      if (mounted) toast(errorText(error), kind: ToastKind.error);
      return;
    } finally {
      if (drawer.mounted) drawer.finishFocus();
    }
    if (drawer.mounted && send != null && send.trim().isNotEmpty) {
      await drawer.send(preset: send);
    }
  }

  @override
  /// A place for a new node at the right of what is in view, clear of cards.
  Rect freeSpot(Size size) {
    final view = canvasScope.viewport.visibleWorld;
    var rect = Rect.fromLTWH(
      view.right - size.width - 48 / document!.zoom,
      view.top + 96 / document!.zoom,
      size.width,
      size.height,
    );
    for (
      var i = 0;
      i < 60 && document!.cards.any((c) => c.onCanvas && c.visualBounds.inflate(16).overlaps(rect));
      i++
    ) {
      rect = rect.shift(Offset(0, size.height + 24));
    }
    return rect;
  }

  @override
  /// Keep an editable answer linked to the original turn and sources.
  void pinAnswer(Map turn, String conversation, {String? text, String? title}) {
    final d = document;
    final answer = (text ?? studyCanvasAnswer('${turn['answer'] ?? ''}')).trim();
    if (d == null || answer.isEmpty || !d.editable(d.activeLayer)) return;
    final pinned = pinnedCard(turn, conversation, const []);
    if (pinned != null) {
      revealCard(pinned);
      return;
    }
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    final question = '${turn['question'] ?? 'AI 解答'}';
    final anchors = studyAnswerSources(turn, d.cards, widget.canvasId);
    final source = d.cards.where((c) => anchors.any((a) => a.objectId == c.id)).firstOrNull;
    final rect = placeNear(source?.visualBounds, const Size(400, 300));
    final card = StudyCard(
      id: studyId(),
      type: 'text',
      layer: d.activeLayer,
      rect: rect,
      title: (title ?? question).characters.take(60).toString(),
      text: answer,
      generation: studyPinGeneration(conversation, '${turn['id']}'),
      sources: anchors,
    );
    final thread = threadSessions.values.where((s) => s.threadCard.conversationId == conversation).firstOrNull;
    final historical = d.cards.where((c) => c.canvasAside && c.conversationId == conversation).firstOrNull;
    final owner = thread?.core ?? historical ?? panelKey.currentState?.core;
    if (owner != null) migrateFabricState(card, chatFabricState(owner), '$conversation/${turn['id']}');
    d.checkpoint();
    d.cards.add(card);
    d.changed();
    // Pinning is an explicit placement action; carry the view to the card.
    if (canvasScope.reader.focusedMaterial != null) canvasScope.reader.closeMaterialReader();
    _reveal(rect);
    FocusManager.instance.primaryFocus?.unfocus();
    toast('已留在画布，可移动、编辑或撤销');
  }

  @override
  Future<void> askAboutExercise(StudyCard card, int index, {required bool review}) {
    final question = card.blocks[index].text;
    final answer = card.responses['$index']?.trim() ?? '';
    final d = document!;
    final excerpts = card.sources
        .where((a) {
          if (a.quote.isEmpty || a.end <= a.start) return false;
          final view = canvasScope.evidence.evidenceView({'kind': 'exact_text', 'anchor': a.json()});
          return view.problem == null && view.page == 0;
        })
        .take(3)
        .map((a) => a.quote.characters.take(300).toString());
    final quoted = excerpts.isEmpty ? '' : '\n\n讲义来源摘录\n${excerpts.join('\n\n')}';
    return startConversation(
      sourceQuery: {
        'revision': d.revision,
        'objects': [card.id],
        'selection': <String, dynamic>{},
      },
      send: review ? '${l10n.studyHandoutReviewPrompt}\n\n题目\n$question\n\n我的作答\n$answer$quoted' : null,
    );
  }

  // Use painted bounds, even on hidden layers that can be revealed later.
  // Each downward step clears at least one more obstacle.
  @override
  Rect placeNear(Rect? source, Size size, {StudyCard? except, Rect? preferred}) {
    final d = document!;
    const gap = 24.0;
    final obstacles = <Rect>[
      for (final c in d.cards)
        if (c != except && c.onCanvas) c.visualBounds.inflate(16),
      for (final o in d.pluginObjects) o.rect.inflate(16),
      for (final stroke in d.strokes)
        if (d.visible(stroke.layer)) stroke.bounds,
    ];
    bool free(Rect r) => !obstacles.any(r.overlaps);
    if (preferred != null && free(preferred)) return preferred;
    final start = source == null ? freeSpot(size) : Offset(source.right + gap, source.top) & size;
    final candidates = [
      start,
      if (source != null) ...[
        Offset(source.left - size.width - gap, source.top) & size,
        Offset(source.left, source.bottom + gap) & size,
      ],
    ];
    for (final candidate in candidates) {
      if (free(candidate)) return candidate;
    }
    var y = start.top;
    for (final barrier in obstacles..sort((a, b) => a.top.compareTo(b.top))) {
      if (barrier.top >= y + size.height) break;
      if (barrier.bottom > y && barrier.right > start.left && barrier.left < start.right) {
        y = barrier.bottom + gap;
      }
    }
    return Offset(start.left, y) & size;
  }

  /// Brings [rect] into view at the current zoom when it is not already.
  void _reveal(Rect rect) {
    final d = document!;
    final view = canvasScope.viewport.visibleWorld.deflate(64 / d.zoom);
    if (view.contains(rect.topLeft) && view.contains(rect.bottomRight)) return;
    canvasScope.viewport.flyTo(canvasScope.viewport.size.center(Offset.zero) - rect.center * d.zoom, d.zoom);
  }

  @override
  /// The card a turn was pinned as, found by its generation; edits keep the
  /// link. Cards pinned before generations match by text only when that
  /// answer occurs once in [turns].
  StudyCard? pinnedCard(Map turn, String conversation, List turns) {
    final d = document;
    if (d == null) return null;
    final generation = studyPinGeneration(conversation, '${turn['id']}');
    final linked = d.cards.where((c) => c.pinnedAnswer && c.generation == generation).lastOrNull;
    if (linked != null || turns.isEmpty) return linked;
    final answer = '${turn['answer'] ?? ''}'.trim();
    final same = turns.where((t) => '${(t as Map)['answer'] ?? ''}'.trim() == answer);
    if (answer.isEmpty || same.length != 1) return null;
    final plain = studyPlainAnswer(answer).trim();
    return d.cards
        .where((c) => c.type == 'text' && c.generation.isEmpty && (c.text == answer || c.text == plain))
        .lastOrNull;
  }

  @override
  /// Selects a pinned card and carries the view to it.
  void revealCard(StudyCard card) {
    if (canvasScope.reader.focusedMaterial != null && canvasScope.reader.focusedMaterial?.id != card.id) {
      canvasScope.reader.closeMaterialReader();
    }
    final d = document!;
    if (card.canvasAside && card.collapsed && d.editable(card.layer)) {
      d.checkpoint();
      canvasScope.scene.setCardCollapsed(card, false);
      d.changed();
    }
    update(() {
      canvasScope.edits.selection
        ..clear()
        ..add(card.id);
    });
    canvasScope.scene.invalidateScene();
    if (card.derivedAsideCard) {
      canvasScope.evidence.centerInReadingArea(card.visualBounds, fromStart: true);
    } else {
      _reveal(card.rect);
    }
  }

  @override
  void activateThread(String? id) {
    if (id == null) return;
    final card = document?.cards.where((c) => c.id == id).firstOrNull;
    if (card == null) return;
    activeConversation = id;
    if (card.canvasAside) {
      canvasScope.reader.showPassageCard(card);
    } else {
      canvasScope.reader.openMaterialReader(card);
    }
  }

  @override
  CanvasThreadSessionBase openThreadSession(StudyCard card, Map? initial) =>
      threadSessions.putIfAbsent(card.id, () => CanvasThreadSession(canvasScope, card, initial)..load())
        ..threadCard = card;
}

mixin CanvasDrawerActions on DrawerBase {
  @override
  Future<bool> drawerSignal(
    String kind,
    String source, {
    String? session,
    String? card,
    String summary = '',
    String? scope,
    bool quiet = false,
  }) async {
    try {
      final result = await widget.api.canvasSignal(canvasScope.edits.canvasId, {
        'event_id': drawerHash('$kind/$source'),
        'kind': kind,
        'source_id': source,
        'summary': summary,
        'session_id': ?session,
        'card_id': ?card,
        'scope': ?scope,
      });
      if (mounted && kind == 'explicit_correction' && result['state'] == 'queued') {
        toast(l10n.drawerAccepted, kind: ToastKind.success);
      }
      return true;
    } catch (_) {
      if (mounted && !quiet) toast(l10n.drawerSignalFailed, kind: ToastKind.error);
      return false;
    }
  }

  @override
  Future<void> drawerCitation(Map evidence) async {
    final anchor = evidence['anchor'] as Map?;
    if (anchor != null &&
        anchor['kind'] == 'pdf' &&
        (anchor['objectId'] ?? '') == '' &&
        anchor['original_path'] is String) {
      try {
        final preview = await widget.api.get('${widget.api.canvasPath(canvasScope.edits.canvasId)}/folder/page', {
          if (anchor['source_lecture_id'] is String) 'lecture_id': anchor['source_lecture_id'] as String,
          'path': anchor['original_path'] as String,
          'page': '${anchor['page']}',
          'fingerprint': anchor['fingerprint'] as String,
        }) as Map;
        if (!context.mounted) return;
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text("${anchor['original_path']} · P${anchor['page']}"),
            content: InteractiveViewer(child: Image.memory(base64Decode(preview['data'] as String))),
          ),
        );
      } on ApiError catch (error) {
        if (mounted) toast(error.status == 412 ? l10n.studyEvidenceStale : l10n.studyEvidenceMissing);
      }
      return;
    }
    if (anchor == null ||
        !('${evidence['source_id']}'.startsWith('file-')) ||
        (anchor['objectId'] ?? '') != '' ||
        (anchor['original_path'] ?? '') == '') {
      await canvasScope.evidence.followEvidence(evidence);
      return;
    }
    try {
      final path = anchor['original_path'] as String, start = anchor['start'] as int, end = anchor['end'] as int;
      final part = await widget.api.verifyMaterialPassage(
        canvasScope.edits.canvasId,
        path,
        offset: start,
        end: end,
        fingerprint: anchor['fingerprint'] as String,
      );
      if (!context.mounted) return;
      if (part['fingerprint'] != anchor['fingerprint'] || part['offset'] != start || part['end'] != end) {
        toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text(path),
          content: SingleChildScrollView(child: SelectableText('${part['text']}')),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose))],
        ),
      );
    } on ApiError catch (error) {
      if (mounted) {
        toast(switch (error.status) {
          404 => l10n.studyEvidenceMissing,
          412 => l10n.studyEvidenceStale,
          _ => l10n.chatReferenceFailed,
        }, kind: ToastKind.warning);
      }
    } catch (_) {
      if (mounted) toast(l10n.studyEvidenceMissing, kind: ToastKind.warning);
    }
  }

  @override
  Future<void> keepDrawerTurn(Map turn, String session) => _paste(turn, session);

  @override
  Future<void> keepDrawerBlock(Map turn, String session, FabricBlock block, Map<String, String> localState) async {
    if (block.fallback || block.kind == 'actions' || !block.closed || turn['state'] != 'done') return;
    if (!fabricBlocks(turn['answer'] as String).any((b) => b.source == block.source)) return;
    await _paste(turn, session, block: block, localState: localState);
  }

  Future<void> _paste(Map turn, String session, {FabricBlock? block, Map<String, String>? localState}) async {
    final d = document;
    if (d == null || !d.editable(d.activeLayer)) return;
    final id = turn['id'] as String, answer = turn['answer'] as String;
    final pinId = block == null ? id : '$id#${block.hash}';
    final name = block?.title.replaceAll(fabricMarkers, '').trim() ?? '';
    final title = String.fromCharCodes(
      (name.isEmpty ? '${turn['question'] ?? ''}' : name).replaceAll(RegExp(r'[\r\n]+'), ' ').runes.take(60),
    );
    final text = studyCanvasAnswer(block == null ? answer : '# $title\n\n${block.source}');
    if (text.trim().isEmpty) return;
    final anchors = studyAnswerSources(turn, d.cards, widget.canvasId);
    final first = anchors.firstOrNull;
    final source = first == null
        ? null
        : first.kind == 'ink'
        ? d.linkedInkBounds(first.strokeIds, region: first.inkRegion) ?? first.region
        : d.cards.where((c) => c.id == first.objectId).firstOrNull?.visualBounds;
    final rect = placeNear(source, block == null ? const Size(400, 240) : const Size(460, 360));
    try {
      if (block == null && studyAnswerNeedsDraft(turn)) {
        final task = drawerHash('$session/$id');
        if (!await canvasScope.mount.flush() || !mounted || document != d) return;
        await canvasScope.desk.loadDeskDrafts();
        if (!mounted || document != d) return;
        if (!canvasScope.desk.deskDrafts.any((draft) => draft['id'] == task)) {
          final parts = text.split(RegExp(r'\n(?=#{1,2} )')).where((s) => s.trim().isNotEmpty).toList();
          if (parts.length > 80) {
            parts.replaceRange(79, parts.length, [parts.skip(79).join('\n')]);
          }
          var top = rect.top;
          final operations = <Map<String, Object>>[];
          for (final (index, body) in parts.indexed) {
            final long = body.runes.length > 300 || '\n'.allMatches(body).length >= 5;
            final height = long ? 850.0 : 260.0;
            operations.add({
              'op': 'add',
              'id': drawerHash('$task/$index'),
              'layer': d.activeLayer,
              'x': rect.left,
              'y': top,
              'height': height,
              'title': parts.length == 1
                  ? title
                  : body.split('\n').first.replaceFirst(RegExp(r'^#+\s*'), '').characters.take(80).toString(),
              'text': body,
            });
            top += height + 32;
          }
          await widget.api.post('${canvasScope.desk.deskPath}/drafts/$task', {
            'base': d.baseHash,
            'title': title,
            'operations': operations,
          });
          if (!mounted || document != d) return;
          await canvasScope.desk.loadDeskDrafts();
        }
        if (mounted && document == d) {
          update(() => canvasScope.desk.deskPreview = task);
          panelKey.currentState?.dismiss();
        }
        return;
      }
      var card = pinnedCard({...turn, 'id': pinId}, session, const []);
      if (card == null) {
        if (!d.canAddObjects()) {
          toast(l10n.studyCardLimit, kind: ToastKind.warning);
          return;
        }
        card = StudyCard(
          id: studyId(),
          type: 'text',
          layer: d.activeLayer,
          rect: rect,
          title: title,
          text: text,
          format: 'markdown',
          documentId: id,
          generation: studyPinGeneration(session, pinId),
          sources: anchors,
        );
        final core = panelKey.currentState?.core;
        migrateFabricState(card, core == null ? null : chatFabricState(core), '$session/$id', local: localState);
        d.checkpoint();
        d.cards.add(card);
        pendingDrawerPastes.add(card.id);
        d.changed();
      }
      canvasScope.evidence.centerInReadingArea(card.rect);
      if (!pendingDrawerPastes.remove(card.id)) {
        toast(l10n.drawerLocatedPaste);
        return;
      }
      toast(l10n.drawerPasted, kind: ToastKind.success);
      try {
        final saved = await canvasScope.mount.flush();
        if (!mounted || document != d) return;
        if (!saved || !await drawerSignal('answer_pasted', pinId, session: session, card: card.id)) {
          if (mounted && document == d) pendingDrawerPastes.add(card.id);
        }
      } catch (_) {
        if (!mounted || document != d) return;
        pendingDrawerPastes.add(card.id);
        rethrow;
      }
    } catch (error) {
      if (mounted) toast(errorText(error, fallback: l10n.studySaveFailed), kind: ToastKind.error);
    }
  }
}

mixin StudyAssistant on DrawerBase {
  @override
  Future<void> refreshLinkedNotes(StudyDocument d, {String? noteId}) async {
    for (final card in d.cards.where((c) => c.linkedNote && (noteId == null || c.documentId == noteId)).toList()) {
      final priorText = card.text;
      try {
        final n = await widget.api.get('/api/notes/${Uri.encodeComponent(card.documentId)}') as Map;
        if (!mounted || document != d || !d.cards.contains(card)) return;
        if (!courses.contains(n['course_id']) || card.text != priorText || canvasScope.edits.textCard?.id == card.id) {
          continue;
        }
        final text = n['body'] as String? ?? '';
        final title = n['title'] as String? ?? card.title;
        if (card.text == text && card.title == title) continue;
        final rebase = card.text.isNotEmpty && card.text != text;
        update(() {
          if (rebase) canvasScope.reader.rebaseMarkdownNotes(card, text);
          card.text = text;
          card.title = title;
        });
        if (rebase) d.changed();
      } catch (_) {
        // The card may be visible before its note has arrived from sync.
      }
    }
  }

  @override
  void showAssistantCard(StudyCard card) {
    if (canvasScope.viewport.size.isEmpty) return;
    final r = card.visualBounds;
    final zoom = math
        .min((canvasScope.viewport.size.width - 72) / r.width, (canvasScope.viewport.size.height - 130) / r.height)
        .clamp(.05, 1.5)
        .toDouble();
    canvasScope.viewport.flyTo(canvasScope.viewport.size.center(Offset.zero) - r.center * zoom, zoom);
  }

  @override
  Future<bool> runAssistantCommand(Map<String, dynamic> op) async {
    final d = document;
    if (!mounted ||
        widget.standalone ||
        d == null ||
        canvasScope.edits.editingCanvas ||
        canvasScope.repository.remotePending ||
        op['lecture_id'] != widget.ctl.lectureId ||
        op['base_hash'] != d.baseHash) {
      return false;
    }
    final c = d.cards.where((c) => c.id == op['card_id']).firstOrNull;
    if (c == null || !d.visible(c.layer)) return false;
    double? coordinate(String key) {
      final v = (op[key] as num?)?.toDouble();
      return v != null && v.isFinite && v.abs() <= 1e8 ? v : null;
    }

    switch (op['action']) {
      case 'move':
      case 'resize':
        if (!d.canTransformCard(c) || c.collapsed) return false;
        final session = StudyTransformSession(d, {c.id}, {}, pivot: c.rect.center);
        if (op['action'] == 'move') {
          final x = coordinate('x'), y = coordinate('y');
          if (x == null || y == null) return false;
          session.preview(translation: Offset(x, y) - c.rect.topLeft);
        } else {
          final w = coordinate('width'), h = coordinate('height');
          if (w == null || h == null || w < 24 || h < 24 || w > 100000 || h > 100000) {
            return false;
          }
          final size = c.contentRect.size;
          final angle = StudyCardTransform(c).angle;
          final dw = w - size.width, dh = h - size.height;
          session.previewCorner(
            2,
            Offset(dw * math.cos(angle) - dh * math.sin(angle), dw * math.sin(angle) + dh * math.cos(angle)),
          );
        }
        session.commit();
        return canvasScope.mount.flush();
      case 'pdf_page':
        final page = op['page'];
        if (c.type != 'pdfdoc' || page is! int || page < 1 || page > c.pageCount || c.collapsed) {
          return false;
        }
        if (c.pdfColumn.isNotEmpty) {
          final target = d.pdfPages(c.id).where((p) => p.page == page).firstOrNull;
          if (target == null) return false;
          showAssistantCard(target);
          return true;
        }
        final reader = canvasScope.reader.pdfBodies[c.id]?.currentState?.reader.currentState;
        if (reader?.writing == true) return false;
        if (reader != null) {
          reader.jumpToPage(page);
        } else if ((c.officeSource || canvasScope.reader.inlinePDF) && d.editable(c.layer)) {
          final data = c.officeSource ? await canvasScope.edits.loadPDFPage(c, page) as Map : null;
          if (!mounted || document != d || !d.cards.contains(c)) return false;
          d.checkpoint();
          c.page = page;
          if (data != null) c.showPage(data);
          d.changed();
        } else {
          return false;
        }
        showAssistantCard(c);
        return canvasScope.mount.flush();
      case 'pdf_view':
        final view = op['view'];
        if (c.type != 'pdfdoc' ||
            !d.editable(c.layer) ||
            view is! String ||
            !const {'scroll', 'paged', 'column'}.contains(view)) {
          return false;
        }
        await canvasScope.edits.setPDFView(c, view);
        return mounted &&
            (view == 'column' ? c.pdfColumn.isNotEmpty : c.pdfColumn.isEmpty && c.pdfPaged == (view == 'paged'));
    }
    return false;
  }
}

class CanvasChatActions implements ChatCanvasActions {
  const CanvasChatActions(this.owner);
  final CanvasScope owner;

  @override
  void placeChatCards(List objects) => owner.bars.placeChatCards(objects);

  @override
  bool hasChatCard(String path) => owner.bars.hasChatCard(path);

  @override
  String attachmentUrl(String id) => owner.widget.api.studyAttachmentUrl(owner.widget.apiWorkspace, id);

  @override
  String? deskDraftState(String taskId) =>
      owner.desk.deskDrafts.where((d) => d['id'] == taskId).firstOrNull?['decision']?['state'] as String?;

  @override
  bool hasCard(Object? cardId) => owner.document?.cards.any((c) => c.id == cardId) ?? false;

  @override
  void decideDesk(String taskId, String decision) => owner.desk.decideDesk(taskId, decision);

  @override
  void revealCardById(Object? cardId) {
    final card = owner.document?.cards.where((c) => c.id == cardId).firstOrNull;
    if (card != null) owner.drawer.revealCard(card);
  }

  @override
  StudyCard? pinnedCard(Map turn, String conversation, List history) =>
      owner.drawer.pinnedCard(turn, conversation, history);

  @override
  void pinAnswer(Map turn, String conversation) => owner.drawer.pinAnswer(turn, conversation);

  @override
  void revealCard(StudyCard card) => owner.drawer.revealCard(card);

  @override
  Widget? resolveFabricRef(String kind, String id) => canvasFabricRef(owner, kind, id);

  @override
  void seekRecording(int seconds) {
    final lecture = owner.widget.player?.lectureId;
    if (lecture != null) owner.evidence.showCanvasRecording(lecture, seconds * 1000, play: true);
  }

  @override
  void followEvidence(Map ref) => owner.evidence.followEvidence(ref);

  @override
  void focusSource(StudyAnchor anchor) => owner.evidence.focusSource(anchor);

  @override
  Widget citationMark(Map evidence, int number) => CanvasCitationMark(owner: owner, evidence: evidence, number: number);

  @override
  Widget provenance({
    required List<Map> evidence,
    required List suggestions,
    Widget? trailing,
    required ValueChanged<String> onFollowup,
  }) => CanvasProvenance(
    owner: owner,
    evidence: evidence,
    suggestions: suggestions,
    trailing: trailing,
    onFollowup: onFollowup,
  );
}
