import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';

import '../../../core/ink_erase.dart';
import '../../../l10n/l10n.dart';
import 'ink_beautify.dart';
import 'ink_surface.dart';
import 'study_card.dart';
import 'study_content.dart';
import 'study_document_index.dart';
import 'study_geometry.dart';
import 'study_history.dart';
import 'study_ink.dart';
import 'study_plugin_objects.dart';
import 'widget_sandbox.dart';

export 'ink_beautify.dart';
export 'ink_surface.dart';
export 'study_card.dart';
export 'study_content.dart';
export 'study_geometry.dart' show studyId;
export 'study_ink.dart';
export 'study_plugin_objects.dart';

typedef StudyDocument = DocumentModel;

class _ActionHistory {
  HistorySnapshot? first;
  bool active = true;
}

class DocumentModel extends ChangeNotifier with DocumentInkProjection, InkReviewHost implements StudyHistoryTarget {
  @override
  bool get reviewErasing => erasing;
  bool get erasing => _erase != null;

  static const currentFormatVersion = currentCanvasFormat;
  static const _maxObjects = 2000;

  /// The saved canvas shares one object budget across cards and plugin output.
  /// Pass the net change so replacements can still succeed on a full canvas.
  bool canAddObjects([int delta = 1]) => cards.length + pluginObjects.length + delta <= _maxObjects;
  int revision = 0, edit = 0, formatVersion = 3;
  (int, int)? localSave;

  /// The plugin-object revision a plugin batch is checked against. It moves on
  /// every change to [pluginObjects], undo and redo included, and is not saved.
  @override
  int pluginRevision = 0;
  String baseHash = "";

  /// What became of each assistant batch, by task. The daemon owns this record
  /// and keeps it when the canvas is saved.
  Map<String, String> decisions = const {};
  // Historical receipts survive saves but do not participate in canvas edits.
  Set<String> _legacyAppliedRuns = const {};
  Offset _savedCamera = const Offset(40, 70);
  // A soft keyboard briefly reveals the focused composer on this device.
  double keyboardLift = 0;
  Offset get camera => _savedCamera - Offset(0, keyboardLift);
  set camera(Offset value) {
    _savedCamera = value;
    keyboardLift = 0;
  }

  double zoom = .75;
  @override
  String activeLayer = 'main';
  @override
  List<StudyLayer> layers = [StudyLayer('main', l10n.studyDefaultLayer)];
  final _cards = CardIndex();
  @override
  List<StudyCard> get cards => _cards;
  @override
  set cards(List<StudyCard> values) => _cards.replaceRange(0, _cards.length, values);
  bool get hasSections => _cards.sections.isNotEmpty;
  Iterable<StudyCard> get derivedCards => _cards.ordered(_cards.derived);
  @override
  StudyCard? cardById(String id) => _cards.byId(id);
  Iterable<StudyCard> cardsIn(Rect area, {Iterable<String> include = const []}) =>
      _cards.within(area, include: include);
  Iterable<StudyCard> cardsInLasso(List<Offset> polygon, Rect bounds) {
    // The narrow test includes tangencies. A strict bounds overlap would
    // discard a card when the lasso touches exactly one of its corners.
    final loop = Path()..addPolygon(polygon, true);
    return cardsIn(bounds.inflate(StudyCard.lassoTolerance))
        .where((card) => card.onCanvas && visible(card.layer) && card.touchesLasso(polygon, loop, bounds));
  }

  Iterable<StudyCard> cardsById(Iterable<String> ids) => _cards.ordered(ids);
  StudyCard? cardAt(Offset p) =>
      cardsIn(Rect.fromCircle(center: p, radius: .001))
          .where((c) => c.onCanvas && visible(c.layer) && c.containsWorld(p))
          .lastOrNull;
  final inkChanges = InkChanges();
  bool get hasListenersForInk => hasListeners;
  int inkPage(String id) {
    final card = cardById(id);
    return card?.type == 'pdfdoc' ? card!.page : 0;
  }

  @override
  StudyStroke? strokeById(String id) => _ink.byId(id);
  @override
  int strokeSlot(String id) => _ink.indexOfId(id);
  List<StudyStroke> selectedInk(Set<String> cards, Set<String> ink) {
    final ids = {...ink, for (final id in cards) ...?_ink.anchors[id]};
    return _ink.ordered(ids).toList();
  }

  // A null removal retires the entire index (snapshot restore or disposal).
  final _retire = <void Function(StudyStroke?)>{};
  VoidCallback listenForRetiredInk(void Function(StudyStroke?) listener) {
    _retire.add(listener);
    return () => _retire.remove(listener);
  }

  void _releaseInk(StudyStroke? stroke) {
    if (_erase != null && stroke != null) inkChanges.noteErase(stroke);
    for (final release in _retire) {
      release(stroke);
    }
  }

  late IndexedStrokes _ink = IndexedStrokes(const [])..retired = _releaseInk;
  @override
  List<StudyStroke> get strokes => _ink;
  @override
  set strokes(List<StudyStroke> value) {
    _ink.pictures.dispose();
    _ink.retired = null;
    _releaseInk(null);
    _ink = IndexedStrokes(value)..retired = _releaseInk;
  }

  int get inkPointCount => _ink.pointCount;
  Iterable<StudyStroke> inkIn(Rect area, {Iterable<String> include = const [], bool markdown = true}) sync* {
    final indexed = _ink.within(area, include: include);
    // Anchored world strokes already have exact spatial bounds. Only local
    // page coordinates need a second pass through the visible card owners.
    if (!_ink.hasPaperInk) {
      yield* indexed;
      return;
    }
    yield* indexed.where((s) => s.space == InkSpace.world);
    final visited = <String>{};
    for (final c in cardsIn(area)) {
      if (!markdown && c.markdownReader) continue;
      final id = c.pdfColumn.isEmpty ? c.id : c.pdfColumn;
      for (final s in inkOnCard(id)) {
        if (s.space == InkSpace.world || !visited.add(s.id) || !strokeVisible(s)) continue;
        final projected = worldStroke(s);
        if (projected.bounds.overlaps(area) || include.contains(s.id)) yield projected;
      }
    }
  }

  Iterable<StudyStroke> inkOnCard(String id) => _ink.anchored(id);
  final linkGeometry = LinkGeometryCache();
  final _passages = Expando<ValueNotifier<int>>();
  ValueNotifier<int> passageRevision(StudyCard card) => _passages[card] ??= ValueNotifier(0);
  void passageMoved(StudyCard card) {
    final revision = _passages[card];
    if (revision != null) revision.value++;
  }

  final passageViews = <String, PassageView>{};
  Rect? endpointBounds(String id) {
    final s = strokeById(id);
    if (s != null) return strokeVisible(s) ? worldStroke(s).bounds : null;
    return cardById(id)?.visualBounds ?? _plugins.byId(id)?.rect;
  }

  // A paper stroke moves within its owner as the reader scrolls. Index its
  // whole paper once, then use the exact projected endpoint for path and hit.
  Rect? _indexedEndpoint(String id) {
    final stroke = strokeById(id);
    if (stroke?.space == InkSpace.markdown) return inkCard(stroke!)?.visualBounds;
    return endpointBounds(id);
  }

  late final _edges = ConnectionIndex(_indexedEndpoint);
  @override
  List<StudyConnection> get connections => _edges;
  @override
  set connections(List<StudyConnection> values) => _edges.replaceRange(0, _edges.length, values);
  @override
  int connectionSlot(String id) => _edges.indexOfId(id);
  @override
  StudyConnection? connectionById(String id) => _edges.byId(id);
  Iterable<StudyConnection> connectionsFor(Iterable<String> ids) =>
      _edges.ordered({for (final id in ids) ...?_edges.adjacent[id]});
  Iterable<StudyConnection> connectionsIn(Rect area) => _edges
      .within(area.inflate(math.max(120, 12 / zoom)))
      .where(
        (c) => !hasSections || cardById(c.from)?.hiddenBySection != true && cardById(c.to)?.hiddenBySection != true,
      );

  /// Persistent plugin output (`pluginfabric.CanvasObject`), saved as
  /// `plugin_objects` in format 5. The canvas draws them and never hit-tests
  /// them, so they cannot take a stroke or a selection.
  final _plugins = SpatialList<StudyPluginObject>((o) => o.id, (o) => o.rect);
  @override
  List<StudyPluginObject> get pluginObjects => _plugins;
  @override
  set pluginObjects(List<StudyPluginObject> values) => _plugins.replaceRange(0, _plugins.length, values);
  StudyPluginObject? pluginById(String id) => _plugins.byId(id);
  Iterable<StudyPluginObject> pluginsIn(Rect area) => _plugins.within(area);
  List<UndoStep> _undo = [];
  final _redo = <DocumentUndo>[];
  ({TransformUndo step, int edit, int plugin, Stopwatch clock})? _nudge;
  @visibleForTesting
  Stopwatch Function() nudgeStopwatch = Stopwatch.new;
  void endNudge() => _nudge = null;

  void inheritUndo(DocumentModel previous, {required bool keepSnapshots}) {
    endNudge();
    _undo = previous._undo;
    if (!keepSnapshots) discardSnapshotUndo();
  }

  void discardSnapshotUndo() {
    endNudge();
    _undo.removeWhere((step) => step is DocumentUndo);
    _redo.clear();
  }

  void addReceiptUndo(
    String key,
    int time,
    Future<void> Function() apply, {
    HistorySnapshot? before,
    bool arrived = false,
  }) {
    endNudge();
    if (_undo.whereType<ReceiptUndo>().any((s) => s.key == key)) return;
    final step = ReceiptUndo(key, apply, time, before: before, arrived: arrived);
    final next = _undo.indexWhere((s) => s.time > time);
    _undo.insert(next < 0 ? _undo.length : next, step);
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
  }

  void removeReceiptUndo(String key) {
    endNudge();
    _undo.removeWhere((s) => s is ReceiptUndo && s.key == key);
    _redo.clear();
  }

  /// The daemon undid the change behind [key] and the canvas shows it.
  /// [inverse] brings it back as an ordinary edit.
  void receiptUndone(String key, PatchUndo? inverse) {
    endNudge();
    final step = _undo.whereType<ReceiptUndo>().where((s) => s.key == key).firstOrNull;
    final latest = step != null && identical(step, _undo.lastOrNull);
    if (step != null) _undo.remove(step);
    final before = step?.before;
    if (step == null || before != null && !sameContent(HistorySnapshot(this), before, without: step.undoneInk)) {
      // A snapshot from after this batch could resurrect its cards. Pen
      // appends remain valid only while each still owns its entire tail.
      // Check gesture IDs too: another device may have inserted ink.
      final safe = <AppendUndo>{};
      var end = strokes.length;
      for (final entry in _undo.reversed) {
        if (entry is ReceiptUndo) continue;
        if (entry is! AppendUndo || entry.gesture == null || entry.start >= end) break;
        if (strokes.getRange(entry.start, end).any((s) => s.gesture != entry.gesture)) break;
        safe.add(entry);
        // Undo of a fitted shape first replaces it with the freehand tail.
        if (entry.tail.isEmpty) end = entry.start;
      }
      _undo.removeWhere((entry) => entry is DocumentUndo && !safe.contains(entry));
      _redo.clear();
    } else if (!latest) {
      _redo.clear();
    }
    if (step != null && inverse != null && !inverse.isEmpty && !inverse.changesInk) _redo.add(inverse);
  }

  /// Used by the interaction benchmark as well as undo regression tests.
  int get debugUndoDepth => kDebugMode ? _undo.length : 0;
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  @override
  bool visible(String id) => layers.any((a) => a.id == id && a.visible);
  bool strokeVisible(StudyStroke s) {
    if (!visible(s.layer)) return false;
    if (s.anchor.isEmpty) return true;
    final card = inkCard(strokeById(s.id) ?? s);
    if (s.space != InkSpace.world && (card == null || !visible(card.layer))) return false;
    final page = s.space == InkSpace.pdf && card != null ? pdfInkPage(card) : card?.page;
    return card == null || (!card.hiddenBySection && !card.collapsed && (s.page == 0 || page == s.page));
  }

  bool editable(String id) => layers.any((a) => a.id == id && a.visible && !a.locked);
  bool canTransformCard(StudyCard card) =>
      !card.positionLocked &&
      editable(card.layer) &&
      (!layers.any((l) => l.locked) || !inkOnCard(card.id).any((s) => layers.any((l) => l.id == s.layer && l.locked)));
  bool canRemoveCard(StudyCard card) {
    bool removable(StudyCard c) => canTransformCard(c) && inkOnCard(c.id).every((stroke) => editable(stroke.layer));
    return removable(card) &&
        (card.pdfColumn != card.id || cards.where((c) => c.pdfColumn == card.id).every(removable));
  }

  factory DocumentModel.fromJson(Map m) {
    final version = m['version'];
    if (version is! int || version < 1 || version > currentFormatVersion) {
      throw FormatException(l10n.studyUnknownVersion);
    }
    Never invalid() => throw FormatException(l10n.studyDamagedDocument);
    List<Object?> items(String key, {bool optional = false}) {
      final Object? value = m[key];
      if (value == null && optional) return const [];
      if (value is! List<Object?>) invalid();
      return value;
    }

    Map row(Object? value) => value is Map ? value : invalid();
    final Object? revision = m['revision'];
    final Object? hash = m['base_hash'];
    if (revision is! num || !revision.isFinite || revision != revision.truncate()) {
      invalid();
    }
    if (hash != null && hash is! String) invalid();
    final layers = items('layers');
    if (layers.isEmpty) invalid();
    final d = DocumentModel();
    d.formatVersion = math.max(3, version);
    d.revision = revision.toInt();
    d.baseHash = hash is String ? hash : '';
    d._legacyAppliedRuns = Set.unmodifiable([
      for (final id in items('applied_runs', optional: true)) id is String ? id : invalid(),
    ]);
    d.decisions = {
      for (final decision in m['desk_decisions'] as List? ?? const [])
        if (decision case {'id': final String id, 'state': final String state}) id: state,
    };
    if (m['camera'] case final Map c) {
      d.camera = Offset(studyNumber(c['x']), studyNumber(c['y']));
      d.zoom = studyNumber(c['z'], 1).clamp(.05, 8);
    }
    d.layers = [
      for (final a in layers.map(row))
        StudyLayer('${a['id']}', '${a['name']}', visible: a['visible'] == true, locked: a['locked'] == true),
    ];
    d.activeLayer = d.layers.first.id;
    d.cards = [for (final a in items('objects')) StudyCard.fromJson(row(a))];
    d.connections = [for (final a in items('connections', optional: true)) StudyConnection.fromJson(row(a))];
    d.pluginObjects = [for (final a in items('plugin_objects', optional: true)) StudyPluginObject.fromJson(a)];
    // Preserve the floor even after the last legacy link is removed.
    if (d.cards.any(hasAnchorData)) {
      d.formatVersion = math.max(d.formatVersion, anchorFormat);
    }
    d.strokes = d.loadInk(
      items('strokes').map(row),
      version: version,
      reserved: () => {
        for (final c in d.cards) c.id,
        for (final e in d.connections) e.id,
        for (final o in d.pluginObjects) o.id,
      },
      maxStrokes: _maxStrokes,
      maxPoints: maxInkPoints,
      split: chunks,
    );
    d.review.load(m['ink_beautify'] as List? ?? [], d.strokes);
    for (final edge in d.connections) {
      if (edge.anchorLink?.source.kind == 'ink' || edge.anchorLink?.target.kind == 'ink') d._edges.refresh(edge.id);
    }
    // A candidate wrote position locks before assigning them a format.
    if (d.cards.any((card) => card.positionLocked)) {
      d.formatVersion = math.max(d.formatVersion, positionLockFormat);
    }
    d._cards.syncSections();
    return d;
  }
  DocumentModel() {
    _edges.boundsChanged = linkGeometry.remove;
    _cards.boundsChanged = (id) => _edges.ownerMoved(id, _ink.anchors[id]);
    _plugins.boundsChanged = _edges.moved;
  }

  // A save, recovery draft or exit between notifications must already see
  // the newest state. Coalesce view and persistence notifications only.
  Timer? _widgetChanges;
  void saveWidgetState(StudyCard card, String state) {
    if (cardById(card.id) != card ||
        card.type != 'widget' ||
        !editable(card.layer) ||
        card.responses['widget_state'] == state ||
        !validWidgetState(state)) {
      return;
    }
    card.responses = {...card.responses, 'widget_state': state};
    edit++;
    _widgetChanges ??= Timer(const Duration(milliseconds: 250), () {
      _widgetChanges = null;
      notifyListeners();
    });
  }

  @override
  void dispose() {
    review.cancel?.call();
    _widgetChanges?.cancel();
    endNudge();
    _ink.pictures.dispose();
    _ink.retired = null;
    _releaseInk(null);
    _retire.clear();
    inkChanges.dispose();
    passageViews.clear();
    linkGeometry.clear();
    _edges.boundsChanged = null;
    _cards.release();
    _plugins.boundsChanged = null;
    super.dispose();
  }

  /// Detach mutable records at one revision. Pack samples for transfer, then
  /// defer row projection and JSON allocation to the background encoder.
  Map<String, dynamic> saveSnapshot({bool includeView = false, HistorySnapshot? of}) =>
      _payload(includeView, of ?? HistorySnapshot(this));

  /// The content that the daemon has under [baseHash]. Null while a recovered
  /// draft has not been compared with it.
  HistorySnapshot? synced;

  /// Works a newer saved document into this one. Rows that are equal keep
  /// their instance. Throws [MergeOverlap] and changes nothing when an
  /// unsaved edit and the newer document disagree.
  DocumentMerge mergeSaved(DocumentModel newer, {required bool unsaved, Iterable<String> retractedCards = const []}) {
    if (unsaved && synced == null) throw const MergeOverlap();
    endNudge();
    // The daemon retains cards with saved handwriting. A pen contact
    // during the request can add an anchor it hasn't seen yet.
    final retained = {
      if (unsaved)
        for (final id in retractedCards)
          if (newer.cardById(id) == null && inkOnCard(id).any((s) => newer.strokeById(s.id) == null)) id,
    };
    final merge = DocumentMerge(this, newer, unsaved ? synced : null, retained: retained);
    if (merge.objects > _maxObjects) throw const MergeOverlap();
    synced = HistorySnapshot(newer);
    revision = newer.revision;
    baseHash = newer.baseHash;
    formatVersion = math.max(formatVersion, newer.formatVersion);
    decisions = newer.decisions;
    _legacyAppliedRuns = newer._legacyAppliedRuns;
    return merge;
  }

  Map<String, dynamic> json({bool includeView = true}) => _payload(includeView, null);

  int get _wireVersion => writtenFormat(
    floor: formatVersion,
    cards: cards,
    plugins: pluginObjects.isNotEmpty,
    surfaceInk: review.saved.isNotEmpty || strokes.any((s) => s.space != InkSpace.world),
    linkAnchors: connections.any((e) => e.anchorLink != null),
  );

  Map<String, dynamic> _payload(bool includeView, HistorySnapshot? snapshot) {
    List<Map<String, dynamic>> rows<T>(List<T> items, Map<String, dynamic> Function(T) encode) {
      final values = items.map(encode);
      return snapshot == null ? values.toList() : UnmodifiableListView(values);
    }

    return {
      'version': _wireVersion,
      'revision': revision,
      if (baseHash.isNotEmpty) 'base_hash': baseHash,
      if (_legacyAppliedRuns.isNotEmpty) 'applied_runs': _legacyAppliedRuns.toList(),
      if (includeView) 'camera': {'x': _savedCamera.dx, 'y': _savedCamera.dy, 'z': zoom},
      'layers': rows(snapshot?.layers ?? layers, (a) => a.json()),
      'objects': rows(snapshot?.cards ?? cards, cardRow),
      if (review.saved.isNotEmpty) 'ink_beautify': rows(snapshot?.groups ?? review.saved, (g) => g.json()),
      'strokes': rows(
        snapshot == null ? committedInk : [for (final s in snapshot.strokes) s.withPoints(PackedInkPoints(s.points))],
        (a) => a.json(),
      ),
      'connections': rows(snapshot?.connections ?? connections, (a) => a.json()),
      if (pluginObjects.isNotEmpty) 'plugin_objects': rows(snapshot?.pluginObjects ?? pluginObjects, (a) => a.json()),
    };
  }

  static const _maxStrokes = 30000, maxInkPoints = 500000;

  static List<StudyStroke> chunks(StudyStroke s) {
    // A translucent gesture must composite once, including after reopening.
    if (s.space != InkSpace.world || s.tool == 'highlighter' || s.points.length <= 65) return [s];
    return [
      for (var i = 0; i < s.points.length - 1; i += 64)
        s.withPoints(
          s.points.sublist(i, math.min(i + 65, s.points.length)),
          id: '${s.id}-$i',
          brush: s.brush?.section(i == 0, i + 65 >= s.points.length),
        ),
    ];
  }

  void checkpoint() => _record(HistorySnapshot(this));

  void checkpointTransform(List<StudyCard> cards, List<StudyStroke> ink, {bool nudge = false}) {
    final previous = _nudge;
    // A nudge moves the same write set repeatedly. Keep its first geometry
    // while the current document remains exactly one committed edit ahead.
    if (nudge &&
        previous != null &&
        previous.edit == edit &&
        previous.plugin == pluginRevision &&
        previous.clock.elapsedMilliseconds <= 800 &&
        _undo.lastOrNull == previous.step &&
        previous.step.sameTargets(cards, ink)) {
      previous.clock.reset();
      _nudge = (step: previous.step, edit: edit + 1, plugin: pluginRevision, clock: previous.clock);
      return;
    }
    final step = TransformUndo(cards, ink);
    _record(step);
    if (nudge) {
      _nudge = (step: step, edit: edit + 1, plugin: pluginRevision, clock: nudgeStopwatch()..start());
    }
  }

  void checkpointConnection(String id) => _record(ConnectionUndo.capture(this, id));

  void checkpointAppend() {
    // A pending slot can still expand to multiple pages before this append
    // is undone. In that case a positional tail would cut through the pages.
    if (cards.any((c) => c.generation == 'import-pending' || c.generation == 'audio-recording')) {
      checkpoint();
      return;
    }
    _record(AppendUndo(strokes.length, const [], cardStart: cards.length));
  }

  /// An upload fills an existing slot, even if undo replaced its instance.
  /// Resolve that same slot in snapshots of intervening edits. Snapshots from
  /// before the paste, or after an explicit deletion, have no matching slot.
  bool completeImport(
    StudyCard slot,
    int count,
    List<StudyCard> Function(StudyCard) place, {
    required Rect Function(StudyCard) transformRect,
  }) {
    if (cardById(slot.id) != slot || count < 1) return false;
    final history = [..._undo, ..._redo];
    bool matches(StudyCard c) => c.id == slot.id && c.generation == slot.generation;
    final targets = <(List<StudyCard>, int)>[];
    for (final (list, plugins) in [
      (cards, pluginObjects.length),
      for (final step in history.whereType<HistorySnapshot>()) (step.cards, step.pluginObjects.length),
    ]) {
      final index = list.indexWhere(matches);
      if (index < 0) continue;
      if (list.length + plugins - 1 + count > _maxObjects) return false;
      targets.add((list, index));
    }
    // Preflight above avoids decoding an upload that cannot fit. Validate
    // every actual replacement before mutating either side of the history.
    final replacements = <List<StudyCard>>[];
    for (final (list, index) in targets) {
      final replacement = place(list[index]);
      if (replacement.length != count) return false;
      replacements.add(replacement);
    }
    for (final (i, (list, index)) in targets.indexed) {
      list.replaceRange(index, index + 1, replacements[i]);
    }
    for (final step in history.whereType<TransformUndo>()) {
      for (final old in step.cards.where(matches)) {
        old.rect = transformRect(old);
      }
    }
    changed();
    return true;
  }

  // Only checkpoints made by this action share its undo. An unrelated input
  // event while awaiting a picker remains in its own zone and history entry.
  final _actionKey = Object();
  Future<bool> runAction(FutureOr<void> Function() run) async {
    final transaction = _ActionHistory();
    try {
      await runZoned(() async {
        await run();
      }, zoneValues: {_actionKey: transaction});
      return transaction.first != null;
    } catch (_) {
      if (transaction.first != null && _undo.lastOrNull == transaction.first) {
        _undo.removeLast();
        transaction.first!.restore(this);
      }
      rethrow;
    } finally {
      transaction.active = false;
    }
  }

  void _record(DocumentUndo step) {
    final action = Zone.current[_actionKey] as _ActionHistory?;
    if (action != null && action.active) {
      if (action.first != null) {
        if (action.first != _undo.lastOrNull) throw StateError(l10n.studySelectionChanged);
        return;
      }
      step = action.first = step is HistorySnapshot ? step : HistorySnapshot(this);
    }
    endNudge();
    _undo.add(step);
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
  }

  /// Makes a change that another path already saved the newest undo step.
  void addPatchUndo(PatchUndo before) => _record(before);

  @override
  void changed() {
    review.reconcile(strokeById);
    _cards.syncSections();
    edit++;
    notifyListeners();
  }

  Future<void> undo() async {
    endNudge();
    if (_erase != null || !canUndo) return;
    final last = _undo.last;
    if (last is ReceiptUndo) {
      if (!_undoStrokeBefore(last)) await last.apply();
      return;
    }
    final step = _undo.removeLast() as DocumentUndo;
    _redo.add(step.inverse(this));
    step.restore(this);
  }

  /// A learner who presses undo right after writing means the stroke, not the
  /// change that arrived meanwhile. Takes back the stroke finished within the
  /// last 3 seconds before [batch], once, with its fitted shape.
  bool _undoStrokeBefore(ReceiptUndo batch) {
    if (!batch.arrived || batch.undoneInk.isNotEmpty || _undo.length < 2) return false;
    final wrote = _undo[_undo.length - 2];
    if (wrote is! AppendUndo || batch.time - wrote.time > 3 * Duration.microsecondsPerSecond) return false;
    final gesture = wrote.gesture;
    if (gesture == null) return false;
    final ids = {
      for (final s in _ink.gestures({gesture})) s.id,
    };
    if (ids.isEmpty) return false;
    _undo.removeWhere((step) => step is AppendUndo && step.gesture == gesture);
    batch.undoneInk.addAll(ids);
    _redo.add(PatchUndo.capture(this, ink: ids));
    strokes.removeWhere((s) => ids.contains(s.id));
    changed();
    return true;
  }

  void redo() {
    endNudge();
    if (_erase != null || !canRedo) return;
    final step = _redo.removeLast();
    _undo.add(step.inverse(this));
    step.restore(this);
  }

  void addStroke(StudyStroke s, {StudyStroke? fitted}) {
    if (s.points.isEmpty) return;
    appendInkGesture(chunks(storeStroke(fitted ?? s)), freehand: fitted == null ? null : chunks(storeStroke(s)));
  }

  /// One physical gesture on one surface, including PDF page crossings.
  /// Publish only the final geometry, retaining the raw stroke for first undo.
  void appendInkGesture(List<StudyStroke> pieces, {List<StudyStroke>? freehand}) {
    if (pieces.isEmpty) return;
    final gesture = pieces.first.gesture;
    _record(AppendUndo(strokes.length, const [], gesture: gesture));
    if (freehand != null) _record(AppendUndo(strokes.length, freehand, gesture: gesture));
    strokes.addAll(pieces);
    edit++;
    inkChanges.append(pieces);
  }

  /// A just-fitted stroke can already be sealed in its reader's history.
  /// Refresh that paper and linked endpoints without replaying world ink.
  void shapeAdjusted(StudyStroke stroke) {
    if (stroke.space != InkSpace.markdown) {
      changed();
      return;
    }
    edit++;
    inkChanges.onCommit?.call();
    inkChanges.invalidatePaper(stroke.anchor);
    if (inkCard(stroke) case final card?) passageMoved(card);
  }

  /// Checks a plugin's batch against the current objects and
  /// [pluginRevision] without changing anything; see [commitPluginBatch].
  StudyPluginBatch checkPluginBatch(String pluginId, Object? raw) {
    final batch = StudyPluginBatch.check(
      pluginId,
      raw,
      {for (final o in pluginObjects) o.id: o},
      pluginRevision,
      taken: (id) => cardById(id) != null || strokeById(id) != null || connectionById(id) != null,
      card: (id) => cardById(id) != null,
      links: connections,
      edit: edit,
    );
    if (!canAddObjects(batch.created.length - batch.deleted.length)) {
      throw const FormatException('画布对象数量超过限制');
    }
    return batch;
  }

  /// Commits a checked batch as one undo entry. A batch checked before
  /// another change to the plugin objects is refused whole.
  void commitPluginBatch(StudyPluginBatch batch) {
    if (batch.revision != pluginRevision || batch.edit != edit) {
      throw const FormatException('画布已改变，请重新读取后再试');
    }
    final updated = {for (final o in batch.updated) o.id: o};
    final deleted = {for (final o in batch.deleted) o.id};
    checkpoint();
    pluginObjects = [
      for (final o in pluginObjects)
        if (!deleted.contains(o.id)) updated[o.id] ?? o,
      ...batch.created,
    ];
    final removed = batch.removedEdges.map((e) => e.id).toSet();
    connections.removeWhere((c) => deleted.contains(c.from) || deleted.contains(c.to) || removed.contains(c.id));
    connections.addAll(batch.edges);
    pluginRevision++;
    changed();
  }

  void movePluginObject(StudyPluginObject object, Offset delta) {
    if (!object.movable || delta == Offset.zero || pluginById(object.id) != object) {
      return;
    }
    final value = object.json();
    value['geometry']['x'] = object.rect.left + delta.dx;
    value['geometry']['y'] = object.rect.top + delta.dy;
    value['revision'] = object.revision + 1;
    commitPluginBatch(
      checkPluginBatch(object.pluginId, {
        'objects': [value],
        'revision': pluginRevision,
      }),
    );
  }

  void renamePluginObject(StudyPluginObject object, String title) {
    final index = pluginObjects.indexOf(object);
    if (index < 0 || object.title == title) return;
    final raw = object.json();
    raw['content']['title'] = title;
    raw['revision'] = object.revision + 1;
    final renamed = StudyPluginObject.fromJson(raw);
    checkpoint();
    pluginObjects = [...pluginObjects]..[index] = renamed;
    pluginRevision++;
    changed();
  }

  /// Removes one plugin object at the user's request, as one undo entry.
  void removePluginObject(String id) {
    if (!pluginObjects.any((o) => o.id == id)) return;
    checkpoint();
    pluginObjects = [
      for (final o in pluginObjects)
        if (o.id != id) o,
    ];
    connections.removeWhere((c) => c.from == id || c.to == id);
    pluginRevision++;
    changed();
  }

  void transformCards(Set<String> ids, Rect from, Rect to) {
    final movable = cardsById(ids).where(canTransformCard).toList();
    final sx = to.width / from.width, sy = to.height / from.height;
    Offset move(Offset p) => Offset(to.left + (p.dx - from.left) * sx, to.top + (p.dy - from.top) * sy);
    for (final c in movable) {
      c.rect = Rect.fromPoints(move(c.rect.topLeft), move(c.rect.bottomRight));
    }
    final ink = selectedInk({for (final c in movable) c.id}, const {}).where((s) => s.space == InkSpace.world);
    for (final s in ink) {
      strokes[strokeSlot(s.id)] = s.withPoints(s.mappedPoints(move), width: s.scaledWidth(math.sqrt(sx * sy)));
    }
    changed();
  }

  /// Cards and attached ink share the selection pivot. A locked member blocks the group.
  bool canRotateSelection(Set<String> cardsIds, Set<String> inkIds) {
    final selected = cardsById(cardsIds).toList();
    return (selected.isNotEmpty || inkIds.isNotEmpty) &&
        selected.every(
          (card) =>
              canTransformCard(card) &&
              (!layers.any((layer) => !layer.visible) || inkOnCard(card.id).every((stroke) => editable(stroke.layer))),
        ) &&
        (inkIds.isEmpty ||
            !layers.any((layer) => layer.locked || !layer.visible) ||
            _ink.ordered(inkIds).every((stroke) => editable(stroke.layer)));
  }

  void rotateSelection(
    Set<String> cardIds,
    Set<String> inkIds,
    Offset pivot, {
    double? radians,
    bool recordUndo = true,
  }) {
    if (!canRotateSelection(cardIds, inkIds)) return;
    final quarter = radians == null;
    final angle = radians ?? math.pi / 2;
    if (!angle.isFinite || angle == 0) return;
    final cs = math.cos(angle), sn = math.sin(angle);
    Offset turn(Offset p) {
      final v = p - pivot;
      return pivot + (quarter ? Offset(-v.dy, v.dx) : Offset(cs * v.dx - sn * v.dy, sn * v.dx + cs * v.dy));
    }

    final selected = cardsById(cardIds).toList();
    final ink = selectedInk(cardIds, inkIds).where((s) => s.space == InkSpace.world).toList();
    if (recordUndo) {
      checkpointTransform([for (final c in selected) captureTransform(c)], ink);
    }
    for (final c in selected) {
      c.rect = Rect.fromCenter(
        center: turn(c.rect.center),
        width: quarter ? c.rect.height : c.rect.width,
        height: quarter ? c.rect.width : c.rect.height,
      );
      if (quarter) {
        c.quarterTurns = (c.quarterTurns + 1) % 4;
      } else {
        c.rotation = math.atan2(math.sin(c.rotation + angle), math.cos(c.rotation + angle));
      }
      formatVersion = math.max(formatVersion, quarter && c.type == 'image' ? 4 : 6);
    }
    for (final s in ink) {
      strokes[strokeSlot(s.id)] = s.withPoints(s.mappedPoints(turn));
    }
    changed();
  }

  EraseUndo? _erase;
  bool _cutLimited = false;
  bool get cutLimited => _cutLimited;
  // An in-flight save or recovery checkpoint must never see provisional cuts.
  @override
  List<StudyStroke> get committedInk {
    final journal = _erase;
    if (journal == null) return strokes;
    final original = strokes.toList();
    journal.apply(original);
    return original;
  }

  void beginErase({StudyStroke? prefix}) {
    if (_erase != null) throw StateError('Erase already in progress');
    _cutLimited = false;
    _erase = EraseUndo([], true, review.saved);
    if (prefix != null) {
      final stored = storeStroke(prefix);
      _replaceInk(strokes.length, 0, chunks(stored));
      inkChanges.noteErase(stored);
    }
  }

  void _replaceInk(int at, int count, List<StudyStroke> pieces) {
    _erase?.changes.add((at, strokes.sublist(at, at + count), pieces));
    if (count == pieces.length) {
      for (var i = 0; i < count; i++) {
        _ink[at + i] = pieces[i];
      }
    } else {
      _ink.replaceRange(at, at + count, pieces);
    }
  }

  void finishErase({required bool cancel}) {
    final step = _erase;
    _erase = null;
    if (step == null || step.changes.isEmpty) return;
    if (cancel) {
      step.apply(strokes);
      step.changes.expand((cut) => cut.$2).forEach(inkChanges.noteErase);
    } else {
      _record(step);
      changed();
    }
    inkChanges.flushErase();
  }

  // A focused reader can scroll far beyond its card's canvas bounds.
  void eraseOnCard(StudyCard card, InkSpace space, List<Offset> trail, Size paper, double radius, String mode) {
    if (!editable(card.layer) || trail.isEmpty) return;
    final pdf = space == InkSpace.pdf;
    final anchor = pdf && card.pdfColumn.isNotEmpty ? card.pdfColumn : card.id;
    bool accepts(StudyStroke s) =>
        s.anchor == anchor && s.space == space && (!pdf || s.page == pdfInkPage(card)) && editable(s.layer);
    final rows = inkOnCard(anchor).where(accepts);
    final eraser = InkEraser(trail, pdf ? paper : const Size(1, 1), radius, mode);
    if (mode == 'partial') {
      _cut(rows, eraser);
    } else {
      final hits = mode == 'lasso'
          ? InkLasso(eraser.line).gestures((_) => pdf ? rows.map((s) => pdfPixels(s, paper)) : rows, (_) => true)
          : rows.where((s) => _fragments(eraser, s).isEmpty).map((s) => s.gesture).toSet();
      _removeGestures(hits, accepts: accepts);
    }
    inkChanges.flushErase();
  }

  bool erase(Offset a, Offset b, double radius) {
    final eraser = InkEraser([a, b], const Size(1, 1), radius, 'partial');
    return _cut(inkIn(eraser.region).where((s) => editable(s.layer) && strokeVisible(s)), eraser);
  }

  List<List<InkPoint>> _fragments(InkEraser eraser, StudyStroke s) => eraser
      .forStroke(s.width)
      .clipSamples(s.points, position: (p) => p.p, interpolate: InkPoint.lerp, bounds: s.bounds);

  bool _cut(Iterable<StudyStroke> candidates, InkEraser eraser) {
    final replacements = <(int, List<StudyStroke>)>[];
    var count = strokes.length, samples = inkPointCount;
    for (final s in candidates) {
      final i = strokeSlot(s.id);
      if (i < 0) continue;
      final fragments = _fragments(eraser, s);
      if (fragments.length == 1 && identical(fragments.first, s.points)) {
        continue;
      }
      count += fragments.length - 1;
      samples -= s.points.length;
      for (final fragment in fragments) {
        samples += fragment.length;
      }
      replacements.add((
        i,
        [
          for (final fragment in fragments)
            strokes[i].space == s.space
                ? s.withPoints(fragment, id: studyId())
                : surfaceFor(inkCard(strokes[i])!)!.encode(s.withPoints(fragment, id: studyId())),
        ],
      ));
    }
    if (replacements.isEmpty) return false;
    // Partial erasure can add fragments and interpolated endpoints. Reject
    // the entire sample before it touches the index or undo journal.
    if (count > _maxStrokes || samples > maxInkPoints) {
      _cutLimited = true;
      return false;
    }
    // inkIn visits world strokes first, then each paper. A splice must
    // consume higher slots before lower slots can shift them.
    if (_ink.hasPaperInk) replacements.sort((a, b) => a.$1.compareTo(b.$1));
    _applyCuts(replacements);
    if (_erase == null) changed();
    return true;
  }

  void _removeGestures(Set<String> ids, {bool Function(StudyStroke)? accepts}) {
    _applyCuts([
      for (final s in _ink.gestures(ids))
        if (accepts?.call(s) ?? editable(s.layer)) (strokeSlot(s.id), const <StudyStroke>[]),
    ]);
  }

  // Cuts are in document order. Splice each contiguous run once so a
  // cut through stacked strokes shifts the tail only once, including on undo.
  void _applyCuts(List<(int, List<StudyStroke>)> cuts) {
    var end = cuts.length;
    while (end > 0) {
      var start = end - 1;
      while (start > 0 && cuts[start - 1].$1 + 1 == cuts[start].$1) {
        start--;
      }
      final count = end - start;
      final pieces = count == 1 ? cuts[start].$2 : [for (var i = start; i < end; i++) ...cuts[i].$2];
      _replaceInk(cuts[start].$1, count, pieces);
      end = start;
    }
  }

  bool eraseWhole(Offset a, Offset b, double radius) {
    final hit = Rect.fromPoints(a, b).inflate(radius), gestures = <String>{};
    for (final s in inkIn(hit)) {
      if (!editable(s.layer) || !strokeVisible(s)) continue;
      if (s.points.length == 1 && distanceToInkSegment(s.points.first.p, a, b) <= radius + s.width / 2) {
        gestures.add(s.gesture);
      }
      for (var i = 1; i < s.points.length; i++) {
        if (segmentsNear(s.points[i - 1].p, s.points[i].p, a, b, radius + s.width / 2)) {
          gestures.add(s.gesture);
          break;
        }
      }
    }
    if (gestures.isEmpty) return false;
    _removeGestures(gestures);
    if (_erase == null) changed();
    return true;
  }

  bool eraseLasso(List<Offset> polygon) {
    final hit = InkLasso(polygon).gestures(inkIn, (s) => editable(s.layer) && strokeVisible(s));
    if (hit.isEmpty) return false;
    _removeGestures(hit);
    if (_erase == null) changed();
    return true;
  }

  /// The desktop marquee skips projecting paper-local annotations.
  Set<String> strokesInPolygon(List<Offset> polygon, {bool freeOnly = false, bool preview = false}) {
    final hit = InkLasso(polygon).gestures(
      freeOnly ? _ink.within : inkIn,
      (s) => (!freeOnly || s.anchor.isEmpty) && strokeVisible(s),
      preview: preview,
    );
    return _ink.gestures(hit).where(strokeVisible).map((s) => s.id).toSet();
  }

  /// Caller owns the gesture checkpoint; source IDs survive edits and undo.
  void transformInk(Set<String> ids, Rect from, Rect to, {int? color, double? width}) {
    final sx = to.width / math.max(.001, from.width);
    final sy = to.height / math.max(.001, from.height);
    final selection = _ink.ordered(ids).where((s) => editable(s.layer)).toList();
    if (selection.isEmpty) return;
    for (final s in selection) {
      strokes[strokeSlot(s.id)] = transformWorldSelection(s, from, to, sx, sy, width, color);
    }
    changed();
  }

  String contextText(Set<String> ids) {
    final out = StringBuffer('画布材料（文字内容，不含手写识别）：\n');
    for (final c in cards.where((a) => visible(a.layer) && (ids.isEmpty || ids.contains(a.id)))) {
      out.writeln('${c.title}\n${c.text}');
      if (out.length > 12000) break;
    }
    final value = out.toString();
    return value.length <= 12000 ? value : value.substring(0, 12000);
  }
}
