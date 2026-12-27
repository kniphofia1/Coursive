import '../../core/api.dart' show errorText;
import 'canvas_ports.dart';
import 'study_ui_fabric_bridge.dart';
import '../chat/chat_session_adapter.dart';
import 'study_agent_ui.dart';
import 'study_assistant.dart';
import 'study_conversation_ui.dart';
import 'study_drawer_actions.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import 'canvas_thread_session.dart';

import 'dart:async';

import 'package:flutter/material.dart' hide DrawerController;

import 'study_attachment.dart';
import 'study_citations.dart';
import 'study_document.dart';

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
      final ids = <String>{
        ...(effective['objects'] as List? ?? []).whereType<String>(),
        if (beside != null) beside.id,
      };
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
          final ms = card.type == 'lecture'
              ? query['video_ms']
              : (query['object_video_ms'] as Map?)?[card.id];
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
        final page = a?.page ?? (card.type == 'pdfdoc' ? card.page : 0);
        final label = canvasScope.scene.cardHeader(card);
        focus.add({
          'id': studyId(),
          'kind': a == null ? 'card' : 'passage',
          'label': (page > 0 ? '$label · P$page' : label).characters.take(100).toString(),
          'object_id': card.id,
          if (a != null)
            'anchor': a.json()
          else if (page > 0)
            'anchor': StudyAnchor(id: studyId(), objectId: card.id, kind: 'pdf', page: page).json()
          else
            'anchor': ?selected,
          if (a != null && a.quote.isNotEmpty)
            'quote': (passageQuote ?? a.quote).characters.take(1800).toString(),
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
      threadSessions.putIfAbsent(card.id, () => CanvasThreadSession(canvasScope, card, initial)..load())..threadCard = card;
}
