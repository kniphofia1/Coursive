import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

import '../../../core/api.dart';
import '../../../core/contracts.g.dart';
import '../../../core/format.dart';
import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../../../widgets/adaptive_sheet.dart';
import '../../../widgets/states.dart';
import '../../export/unsaved_draft.dart';
import '../model/study_document.dart';
import '../model/study_history.dart';
import '../model/study_recovery_draft.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';

class DocumentRepository extends DocumentRepositoryBase {
  DocumentRepository(super.canvasScope);
  @override
  late final persistence = CanvasPersistence(widget.draftKey, widget.api);
  @override
  bool get remotePending => persistence.remotePending;
  @override
  Object? get saveError => persistence.saveError;
  @override
  var seedingMaterials = false;
  @override
  int? initialMaterialsEdit;
  @override
  String status = l10n.studyOpening;
  @override
  bool importing = false, disposed = false;

  @override
  /// Whether everything shown is saved on the daemon, with nothing kept only
  /// in a local recovery draft.
  bool get settled =>
      document != null && persistence.loadError == null && !hasUnsavedEdits && !persistence.remotePending;
  @override
  bool get hasUnsavedEdits =>
      document != null && document!.edit != persistence.savedEdit && document!.edit != initialMaterialsEdit;
  @override
  late final String externalView = List.generate(
    16,
    (_) => _viewRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final _viewRandom = math.Random.secure();
  @override
  bool externalAttached = false;
  bool _externalRefreshing = false;
  bool _visitRecorded = false;
  bool _initialFilesImported = false;

  /// A deleted card that the daemon is putting back.
  String? _restoring;

  @override
  Map<String, Object>? get externalViewport {
    if (document == null) return null;
    final rect = canvasScope.viewport.visibleWorld;
    if (rect.isEmpty || !rect.isFinite) return null;
    return {
      'viewport': [rect.left, rect.top, rect.width, rect.height],
    };
  }

  @override
  Future<void> touchExternalDesk() async {
    if (!(Platform.isMacOS || Platform.isWindows || Platform.isLinux) ||
        !mounted ||
        _externalRefreshing ||
        document == null) {
      return;
    }
    final visible = ModalRoute.of(context)?.isCurrent != false;
    if (!visible && !externalAttached) return;
    final path = '${canvasScope.desk.deskPath}/focus/$externalView', api = widget.api;
    _externalRefreshing = true;
    try {
      final action = visible ? (externalAttached ? 'renew' : 'open') : 'close';
      await api.post('$path/$action', externalViewport);
      externalAttached = visible;
      if (!mounted && visible) await api.post('$path/close');
    } catch (_) {
      externalAttached = false;
    } finally {
      _externalRefreshing = false;
    }
  }

  Future<void> _recordVisit() async {
    if (_visitRecorded) return;
    _visitRecorded = true;
    final kind = widget.standalone ? 'notebook' : 'lecture';
    final id = widget.notebookId ?? widget.ctl.lectureId;
    try {
      await widget.api.post('/api/recent/canvases/$kind/${Uri.encodeComponent(id)}');
    } catch (_) {
      _visitRecorded = false;
    }
  }

  @override
  Future<void> loadDocument({
    Map? synced,
    bool targeted = false,
    int? replacingSeed,
    bool adoptingRemote = false,
    bool preserveHistory = false,
  }) async {
    try {
      final rawDraft = !adoptingRemote && synced == null && document == null
          ? await persistence.recoveryDraft.read()
          : null;
      final view = synced == null && document == null && widget.initialCardId == null
          ? await canvasScope.viewport.savedViewport()
          : null;
      if (!mounted) return;
      final data = rawDraft == null ? (synced ?? await widget.load()) as Map : jsonDecode(rawDraft) as Map;
      if (!mounted) return;
      if (synced == null) unawaited(_recordVisit());
      if (replacingSeed != null) {
        if (document?.edit != replacingSeed ||
            canvasScope.input.contacts.active ||
            canvasScope.edits.textCard != null) {
          return;
        }
      } else if (synced != null && canvasScope.edits.editingCanvas) {
        return;
      }
      final d = StudyDocument.fromJson(data);
      if (adoptingRemote) {
        try {
          await persistence.recoveryDraft.clear();
        } catch (_) {
          d.dispose();
          rethrow;
        }
        if (!mounted) {
          d.dispose();
          return;
        }
        persistence.remoteDocument = null;
        persistence.remotePending = false;
      }
      if (document case final previous?) {
        d.camera = previous.camera;
        d.zoom = previous.zoom;
      } else if (view case (final camera, final zoom)) {
        d.camera = camera;
        d.zoom = zoom;
      }
      final previous = document;
      if (previous != null) {
        d.inheritUndo(
          previous,
          keepSnapshots: preserveHistory || canvasScope.desk.changingDraft != null && !adoptingRemote,
        );
        previous.dispose();
      }
      canvasScope.viewport.motion.interrupt();
      canvasScope.viewport.visibility.reset();
      if (!targeted) {
        canvasScope.evidence.closeAnchor();
        canvasScope.evidence.resetMastery();
        canvasScope.evidence.bookmarks.clear();
        canvasScope.reader.readerEvidence.value = null;
        canvasScope.evidence.evidenceFocus.value = canvasScope.evidence.locatedEvidence = null;
        final oldControllers = canvasScope.reader.markdownScroll.values.toList();
        canvasScope.reader.markdownScroll.clear();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          for (final controller in oldControllers) {
            controller.dispose();
          }
        });
      }
      canvasScope.edits.attach(d);
      canvasScope.viewport.motion.syncZoom(d);
      if (previous == null) unawaited(canvasScope.desk.restoreFolderUndo());
      final restoring = rawDraft != null;
      persistence.recoveryBaseRead = restoring ? RecoveryBaseRead.reopenedDraft : null;
      if (restoring) d.edit = 1;
      _rebindReader(d);
      canvasScope.drawer.adoptThreads(d);
      d.addListener(changed);
      d.inkChanges.onCommit = _inkCommitted;
      persistence.savedEdit = restoring ? 0 : d.edit;
      d.synced = restoring ? null : HistorySnapshot(d);
      initialMaterialsEdit = null;
      if (!restoring) unawaited(canvasScope.drawer.refreshLinkedNotes(d));
      if (!restoring && widget.seedLessonMaterials && synced == null && d.revision == 0 && d.baseHash.isEmpty) {
        unawaited(canvasScope.transfer.seedLessonMaterials(d));
      }
      if (!restoring && !_initialFilesImported && widget.initialFiles.isNotEmpty) {
        _initialFilesImported = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && document == d) {
            unawaited(canvasScope.transfer.import(dropped: widget.initialFiles));
          }
        });
      }
      final initial = widget.initialCardId;
      if (initial != null && synced == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || document != d) return;
          canvasScope.transfer.showExportTarget(initial);
          widget.onInitialCardShown?.call();
        });
      }
      update(() {
        persistence.loadError = null;
        status = restoring ? l10n.studyPendingSave : l10n.studySaved;
      });
      if (restoring) unawaited(canvasScope.mount.flush(commitEditor: false));
    } catch (e) {
      if (adoptingRemote) {
        showSaveError(e);
      } else if (mounted) {
        update(() => persistence.loadError = e);
      }
    }
  }

  @override
  Future<void> refreshFromSync({bool refreshNotes = false, bool targeted = false}) =>
      _refresh(refreshNotes: refreshNotes, targeted: targeted, whenIdle: false);

  /// [whenIdle] waits for every local edit, because the saved document is
  /// known to need a full reload.
  Future<void> _refresh({required bool refreshNotes, required bool targeted, required bool whenIdle}) async {
    if (!mounted || persistence.remotePending) return;
    void retry({bool? idle}) {
      if (!mounted || persistence.syncRetry?.isActive == true) return;
      persistence.syncRetry = Timer(const Duration(milliseconds: 80), () {
        if (mounted) {
          unawaited(_refresh(refreshNotes: refreshNotes, targeted: targeted, whenIdle: idle ?? whenIdle));
        }
      });
    }

    if (persistence.refreshing || _mergeBlocked || whenIdle && canvasScope.edits.editingCanvas) {
      retry();
      return;
    }
    persistence.refreshing = true;
    try {
      final d = document;
      if (d == null) return;
      final path = '${widget.canvasPath}/document';
      final remote =
          (d.inkPointCount >= 50000 && d.baseHash.isNotEmpty
                  ? await widget.api.get(path, {'known': d.baseHash})
                  : await widget.load())
              as Map;
      if (!mounted || document != d || _mergeBlocked) {
        retry();
        return;
      }
      if ((remote['base_hash'] as String? ?? '') == d.baseHash) {
        if (!canvasScope.edits.editingCanvas && refreshNotes) {
          await canvasScope.drawer.refreshLinkedNotes(d);
        }
        return;
      }
      if (_mergeBatches(d, remote)) return;
      if (hasUnsavedEdits || canvasScope.edits.editingCanvas) {
        retry(idle: true);
        return;
      }
      await loadDocument(synced: remote, targeted: targeted);
    } catch (_) {
      // Leave the local document intact. The next sync retries the remote comparison.
    } finally {
      persistence.refreshing = false;
    }
  }

  /// A gesture, an import or a save in flight still reads the document it
  /// started from. Text being typed is kept apart from its card.
  bool get _mergeBlocked =>
      _restoring != null ||
      document?.erasing == true ||
      persistence.saving != null ||
      persistence.recoveryBaseRead != null ||
      document?.edit == initialMaterialsEdit && document?.edit != persistence.savedEdit ||
      canvasScope.input.contacts.active ||
      canvasScope.input.pdfPinching ||
      canvasScope.edits.transformSession != null ||
      canvasScope.edits.selectionTransform.rotatePivot != null ||
      canvasScope.edits.selectionBusy ||
      importing;

  /// Shows assistant batches that were applied or undone, and a card that was
  /// restored, by replacing only what differs in the open document. The view, the selection and an open
  /// editor stay. Returns false and changes nothing for any other saved
  /// change, or when an unsaved edit and a batch disagree.
  bool _mergeBatches(StudyDocument d, Map remote) {
    final unsaved = d.edit != persistence.savedEdit;
    final newer = StudyDocument.fromJson(remote);
    try {
      final batches = {
        for (final MapEntry(:key, :value) in newer.decisions.entries)
          if ((value == 'accepted' || value == 'undone') && d.decisions[key] != value) key: value,
      };
      final back = newer.cardById(_restoring ?? '') != null && d.cardById(_restoring!) == null ? _restoring : null;
      if (batches.isEmpty && back == null) return false;
      final editing = canvasScope.edits.textCard?.id ?? '';
      if (d.cardById(editing) != null && newer.cardById(editing) == null) throw const MergeOverlap();
      final merge = d.mergeSaved(newer, unsaved: unsaved, retractedCards: canvasScope.desk.retractedCards(batches));
      final before = HistorySnapshot(d), inverse = merge.inverse();
      final restored = back == null ? null : _beforeRestore(d, newer, back, merge);
      merge.apply();
      if (restored != null) d.addPatchUndo(restored);
      if (!unsaved) persistence.savedEdit = d.edit + 1;
      d.changed();
      final edits = canvasScope.edits;
      edits.selection.removeWhere((id) => d.cardById(id) == null);
      edits.detail.strokeIds.removeWhere((id) => d.strokeById(id) == null);
      if (d.cardById(edits.detail.objectId ?? '') == null) edits.detail.objectId = null;
      if (batches.isNotEmpty) canvasScope.desk.batchesShown(batches, before: before, inverse: inverse);
      canvasScope.drawer.adoptThreads(d);
      unawaited(canvasScope.drawer.refreshLinkedNotes(d));
      update(() => status = unsaved ? l10n.studyPendingSave : l10n.studySaved);
      return true;
    } on MergeOverlap {
      return false;
    } finally {
      newer.dispose();
    }
  }

  /// The undo step of a restored card, which takes away only what came back.
  PatchUndo _beforeRestore(StudyDocument d, StudyDocument newer, String card, DocumentMerge merge) {
    final ink = {
      for (final s in newer.strokes)
        if (s.anchor == card && d.strokeById(s.id) == null) s.id,
    };
    final ends = {card, ...ink};
    if (!setEquals(merge.cards, {card}) || !setEquals(merge.ink, ink)) d.discardSnapshotUndo();
    return PatchUndo.capture(
      d,
      cards: [card],
      ink: ink,
      links: [
        for (final e in newer.connections)
          if ((ends.contains(e.from) || ends.contains(e.to)) && d.connectionById(e.id) == null) e.id,
      ],
    );
  }

  @override
  Future<void> showDeletedCards() async {
    final d = document;
    // A card deleted just now is in the list only once that is saved.
    if (d == null || !await canvasScope.mount.flush() || !_isOpenDocument(d) || !context.mounted) {
      if (mounted) toast(l10n.deskSaveFirst, kind: ToastKind.warning);
      return;
    }
    final id = await showDeletedCardsSheet(
      context,
      load: (offset) => widget.api.deletedCards(widget.canvasId, offset: offset),
      restore: (card) => _restoreCard(d, card),
    );
    final card = document?.cardById(id ?? '');
    if (!mounted || card == null) return;
    if (document!.visible(card.layer)) {
      canvasScope.drawer.revealCard(card);
    } else {
      toast(l10n.studyRestoredHidden(document!.layers.firstWhere((l) => l.id == card.layer).name));
    }
  }

  Future<void> _restoreCard(StudyDocument d, DeletedCard card) async {
    if (!await canvasScope.mount.flush() || !_isOpenDocument(d)) throw StateError(l10n.deskSaveFirst);
    _restoring = card.id;
    try {
      // The revision is new after every deletion, so a repeated request after
      // a lost answer is recognised.
      await widget.api.restoreDeletedCard(
        widget.canvasId,
        card.id,
        RestoreCard(revision: card.revision, requestId: card.revision, layer: d.activeLayer),
      );
      final remote = await widget.load() as Map;
      if (_isOpenDocument(d) && d.cardById(card.id) == null) _mergeBatches(d, remote);
    } finally {
      _restoring = null;
    }
    if (_isOpenDocument(d) && d.cardById(card.id) == null) await refreshFromSync();
  }

  @override
  Future<void> resolveRemote(bool keepLocal) async {
    final remote = persistence.remoteDocument;
    final local = document;
    if (remote == null ||
        local == null ||
        !persistence.remotePending ||
        persistence.adoptingRemote ||
        persistence.keepingLocal) {
      return;
    }
    if (keepLocal) {
      persistence.keepingLocal = true;
      unawaited(checkpointRecoveryDraft(local));
      local.revision = (remote['revision'] as num).toInt();
      local.baseHash = remote['base_hash'] as String? ?? '';
      // The learner chose this version over the one the daemon has.
      local.synced = null;
      persistence.remotePending = false;
      var saved = false;
      try {
        saved = await canvasScope.mount.flush();
      } catch (error) {
        showSaveError(error);
      } finally {
        persistence.keepingLocal = false;
      }
      if (!saved) {
        persistence.remotePending = true;
        if (!disposed && identical(document, local)) {
          await checkpointRecoveryDraft(local);
        }
        return;
      }
      persistence.remoteDocument = null;
      if (mounted) update(() {});
    } else {
      persistence.adoptingRemote = true;
      try {
        await loadDocument(adoptingRemote: true);
      } finally {
        persistence.adoptingRemote = false;
        if (mounted && persistence.remotePending && identical(document, local)) {
          unawaited(checkpointRecoveryDraft(local));
        }
      }
    }
  }

  @override
  Future<bool> checkpointRecoveryDraft(StudyDocument d) async {
    if (persistence.adoptingRemote) return false;
    try {
      await persistence.recoveryDraft.checkpoint(d);
      return true;
    } catch (error) {
      if (_isOpenDocument(d)) showSaveError(error);
      return false;
    }
  }

  @override
  void showSaveError(Object error) {
    if (mounted && !disposed) {
      update(() {
        persistence.saveError = error;
        status = l10n.studySaveFailed;
      });
    }
  }

  void _inkCommitted() {
    if (disposed) return;
    persistence.scheduleSave(saveWhenIdle);
    status = l10n.studyPendingSave;
    // Canvas pen input updates its selection and toolbar after the append.
    // A separate reader can commit directly without a canvas pointer.
    if (canvasScope.input.drawingPointer == null) {
      canvasScope.edits.selectionTransform.controls.value++;
    }
  }

  void _rebindReader(StudyDocument d) {
    final reader = canvasScope.reader;
    StudyCard? live(StudyCard? old) {
      final card = old == null ? null : d.cardById(old.id);
      return card != null && d.visible(card.layer) ? card : null;
    }

    reader.returnToMaterial = live(reader.returnToMaterial);
    final focused = live(reader.focusedMaterial);
    if (focused == null && reader.focusedMaterial != null) return reader.closeMaterialReader();
    reader.focusedMaterial = focused;
  }

  @override
  void changed() {
    if (disposed) return;
    if (document?.refreshingReview == true) {
      canvasScope.scene.invalidateScene();
      update(() {});
      return;
    }
    // Undo and canvas operations may replace card instances while preserving IDs.
    final editing = canvasScope.edits.textCard;
    if (editing != null && !canvasScope.edits.newText) {
      canvasScope.edits.textCard = canvasScope.edits.liveTextCard(document!, editing) ?? editing;
    }
    _rebindReader(document!);
    if (canvasScope.edits.selectionReady) {
      canvasScope.edits.detail.strokeIds.removeWhere((id) => document!.strokeById(id) == null);
      canvasScope.edits.selection.removeWhere((id) => document!.cardById(id) == null);
      canvasScope.edits.selectionBounds = canvasScope.edits.regionSelection ?? canvasScope.edits.boundsOfSelection();
      if (canvasScope.edits.selectionBounds == null && canvasScope.edits.detail.objectId == null) {
        canvasScope.edits.selectionReady = false;
      }
    }
    persistence.scheduleSave(saveWhenIdle);
    canvasScope.scene.invalidateScene();
    status = l10n.studyPendingSave;
    // A transform publishes geometry and controls once, after its commit.
    if (canvasScope.input.drawingPointer == null &&
        !canvasScope.input.erasing &&
        canvasScope.edits.transformSession == null) {
      update(() {});
    }
  }

  @override
  void saveWhenIdle() {
    if (canvasScope.input.contacts.active || canvasScope.edits.transformSession != null) {
      persistence.scheduleSave(saveWhenIdle);
    } else {
      unawaited(canvasScope.mount.flush(commitEditor: false));
    }
  }

  @override
  Future<bool> flushCanvas({bool commitEditor = true, bool allowLocalRecovery = false}) async {
    if (persistence.adoptingRemote || disposed) return false;
    if (commitEditor && !await canvasScope.edits.saveText()) return false;
    if (canvasScope.edits.selectionTransform.transformSession != null) return false;
    persistence.cancelSave();
    for (final key in canvasScope.reader.pdfBodies.values.toList()) {
      if (!(await key.currentState?.flush() ?? true)) return false;
    }
    if (!await canvasScope.reader.papers.flushIdle()) return false;
    while (persistence.saving != null) {
      final current = persistence.saving!;
      final saved = await current;
      if (identical(persistence.saving, current)) persistence.saving = null;
      if (!saved && !persistence.remotePending) {
        return allowLocalRecovery && await _checkpointBeforeLeaving();
      }
    }
    final d = document;
    if (persistence.adoptingRemote || disposed) return false;
    if (persistence.remotePending) {
      if (d != null) await checkpointRecoveryDraft(d);
      return false;
    }
    if (d == null || d.edit == persistence.savedEdit) return true;
    final future = _saveLoop(d);
    persistence.saving = future;
    try {
      return await future || (allowLocalRecovery && await _checkpointBeforeLeaving());
    } finally {
      if (identical(persistence.saving, future)) persistence.saving = null;
    }
  }

  Future<bool> _checkpointBeforeLeaving() async {
    final d = document;
    if (d == null) return false;
    bool canLeave() =>
        _isOpenDocument(d) &&
        !persistence.adoptingRemote &&
        !persistence.remotePending &&
        persistence.recoveryBaseRead != RecoveryBaseRead.rejectedSave;
    while (canLeave()) {
      if (d.edit == persistence.savedEdit) return true;
      if (!hasUnsavedEdits) return false;
      final edit = d.edit;
      if (!await checkpointRecoveryDraft(d)) return false;
      if (canLeave() && d.edit == edit) return true;
    }
    return false;
  }

  bool _isOpenDocument(StudyDocument d) => mounted && !disposed && identical(document, d);

  Future<StudyRecoveryBase> _compareRecoveryBase(StudyDocument d, Map remote) async {
    final current = StudyDocument.fromJson(remote);
    try {
      final edit = d.edit;
      final match = await persistence.recoveryDraft.compare(d, current);
      if (!_isOpenDocument(d)) return StudyRecoveryBase.changed;
      persistence.recoveryBaseRead = null;
      persistence.remotePending = match == StudyRecoveryBase.changed;
      persistence.remoteDocument = persistence.remotePending ? remote : null;
      if (match != StudyRecoveryBase.changed) d.synced = HistorySnapshot(current);
      if (match == StudyRecoveryBase.alreadySaved) {
        d.revision = current.revision;
        d.baseHash = current.baseHash;
        d.formatVersion = math.max(d.formatVersion, current.formatVersion);
        persistence.savedEdit = edit;
      }
      return match;
    } finally {
      current.dispose();
    }
  }

  Future<void> _saveRevision(StudyDocument d, int edit) async {
    // No results may cross a document replacement or acknowledge later edits.
    final sent = HistorySnapshot(d);
    final payload = d.saveSnapshot(of: sent);
    final out = await widget.save(payload) as Map;
    if (!_isOpenDocument(d)) return;
    d.formatVersion = math.max(d.formatVersion, payload['version'] as int);
    d.revision = (out['revision'] as num).toInt();
    d.localSave = (d.revision, edit);
    d.baseHash = out['base_hash'] as String? ?? '';
    d.synced = sent;
    persistence.savedEdit = edit;
  }

  Future<bool> _saveLoop(StudyDocument d) async {
    try {
      if (persistence.recoveryBaseRead != null) {
        final remote = await widget.load() as Map;
        if (!_isOpenDocument(d)) return false;
        final match = await _compareRecoveryBase(d, remote);
        if (!_isOpenDocument(d)) return false;
        if (match == StudyRecoveryBase.changed) {
          update(() => status = l10n.studyPendingSave);
          await checkpointRecoveryDraft(d);
          return false;
        }
      }
      do {
        while (d.edit != persistence.savedEdit) {
          if (!_isOpenDocument(d)) return false;
          final edit = d.edit;
          // The menu reads status when opened. Only an error changes its icon.
          status = l10n.studySaving;
          try {
            await _saveRevision(d, edit);
          } on ApiError catch (e) {
            if (e.status != 409 || !_isOpenDocument(d)) rethrow;
            persistence.recoveryBaseRead = RecoveryBaseRead.rejectedSave;
            // A stroke started since the save was sent is finished first.
            while (canvasScope.input.contacts.active && _isOpenDocument(d)) {
              await Future<void>.delayed(const Duration(milliseconds: 80));
            }
            if (!_isOpenDocument(d)) return false;
            final remote = await widget.load() as Map;
            if (!_isOpenDocument(d)) return false;
            if (edit == initialMaterialsEdit) {
              // A first-open layout may race a newer canvas from another device.
              await loadDocument(synced: remote, replacingSeed: edit);
              if (!identical(document, d)) return true;
              if (!_isOpenDocument(d)) return false;
            }
            if (_mergeBatches(d, remote)) {
              persistence.recoveryBaseRead = null;
              continue;
            }
            final match = await _compareRecoveryBase(d, remote);
            if (!_isOpenDocument(d)) return false;
            if (match == StudyRecoveryBase.alreadySaved) {
              continue;
            }
            rethrow;
          }
        }
        if (!_isOpenDocument(d)) return false;
        await persistence.recoveryDraft.clear();
        if (!_isOpenDocument(d)) return false;
      } while (d.edit != persistence.savedEdit);
      status = l10n.studySaved;
      if (persistence.saveError != null) update(() => persistence.saveError = null);
      return true;
    } catch (e) {
      if (!_isOpenDocument(d)) return false;
      showSaveError(e);
      if (hasUnsavedEdits) {
        await checkpointRecoveryDraft(d);
      }
      return false;
    }
  }

  @override
  Future<void> exportRecovery() async {
    final current = document;
    if (current == null) return;
    try {
      final saved = await canvasScope.transfer.saveCanvasText(
        UnsavedDraft.capture(current).json,
        name: '学习画布-${widget.notebookId ?? widget.ctl.lectureId}.json',
        mime: 'application/json',
      );
      if (saved && mounted) toast(l10n.studyRecoverySaved, kind: ToastKind.success);
    } catch (e) {
      if (mounted) toast(l10n.studyExportError(errorText(e)), kind: ToastKind.error);
    }
  }
}

/// Lists the cards deleted from a canvas lately and restores one. Returns the
/// ID of the restored card.
Future<String?> showDeletedCardsSheet(
  BuildContext context, {
  required Future<DeletedCards> Function(int offset) load,
  required Future<void> Function(DeletedCard card) restore,
}) => showAdaptiveSheet<String>(context, builder: (_) => _DeletedCardsSheet(load, restore));

class _DeletedCardsSheet extends StatefulWidget {
  const _DeletedCardsSheet(this.load, this.restore);
  final Future<DeletedCards> Function(int offset) load;
  final Future<void> Function(DeletedCard card) restore;
  @override
  State<_DeletedCardsSheet> createState() => _DeletedCardsSheetState();
}

class _DeletedCardsSheetState extends State<_DeletedCardsSheet> {
  final _cards = <DeletedCard>[];
  int _offset = 0;
  bool _loading = false, _more = false;
  Object? _failed;
  String? _restoring, _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = null;
    });
    try {
      final page = await widget.load(_offset);
      if (!mounted) return;
      setState(() {
        final known = {for (final c in _cards) c.id};
        _cards.addAll(page.cards.where((c) => !known.contains(c.id)));
        _offset += 50;
        _more = page.more;
      });
    } catch (e) {
      if (mounted) setState(() => _failed = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _restore(DeletedCard card) async {
    setState(() {
      _restoring = card.id;
      _error = null;
    });
    try {
      await widget.restore(card);
      if (mounted) Navigator.pop(context, card.id);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _restoring = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: sheetPadding(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.studyDeletedCards, style: theme.textTheme.titleLarge),
          const SizedBox(height: Space.xs),
          Text(
            l10n.studyDeletedHint,
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: Space.lg),
          if (_error case final error?) ...[InlineError(text: error), const SizedBox(height: Space.md)],
          Flexible(child: _body()),
          const SizedBox(height: Space.md),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose)),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_cards.isEmpty) {
      if (_failed case final error?) return ErrorState(error: error, onRetry: _load);
      if (_loading) return const Padding(padding: EdgeInsets.all(Space.xl), child: CenteredLoader());
      return EmptyState(icon: Icons.restore_from_trash_outlined, title: l10n.studyDeletedNone);
    }
    return ListView.builder(
      shrinkWrap: true,
      itemCount: _cards.length + (_more ? 1 : 0),
      itemBuilder: (_, i) => i < _cards.length ? _row(_cards[i]) : _next(),
    );
  }

  Widget _next() => Center(
    child: TextButton(
      onPressed: _loading ? null : _load,
      child: Text(_failed == null ? l10n.commonMore : l10n.commonRetry),
    ),
  );

  Widget _row(DeletedCard card) {
    final title = card.title.isEmpty ? l10n.commonUntitled : card.title;
    final when = fmtRelative(DateTime.fromMillisecondsSinceEpoch(card.deletedAt));
    return ListTile(
      key: ValueKey('deleted-card/${card.id}'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(_icon(card.type)),
      title: Text(card.excerpt.isEmpty ? title : card.excerpt, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(card.excerpt.isEmpty ? when : '$title · $when', maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: TextButton(
        onPressed: _restoring == null ? () => _restore(card) : null,
        child: Text(l10n.commonRestore),
      ),
    );
  }

  IconData _icon(String type) => switch (type) {
    'pdf' || 'pdfdoc' => Icons.picture_as_pdf_outlined,
    'video' || 'lecture' => Icons.play_circle_outline,
    'image' => Icons.image_outlined,
    'conversation' => Icons.forum_outlined,
    'widget' => Icons.widgets_outlined,
    _ => Icons.article_outlined,
  };
}
