import '../../core/api.dart' show errorText;
import '../../widgets/markdown_editing.dart';
import 'reference_picker.dart';
import 'study_ink_cluster.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_interaction.dart';
import 'study_transforms.dart';
import 'study_selection_tools.dart';
import 'study_selection_overlay.dart';
import 'study_card_actions.dart';
import 'study_card_fork.dart';
import 'study_card_memory.dart';
import 'study_connection_tools.dart';
import 'study_agent_ui.dart' show sourceBounds, normalizeRegion;
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import 'canvas_pointer_contacts.dart';
import 'canvas_selection_transform.dart';
import 'canvas_snap.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as file_path;

import 'study_canvas_papers.dart';
import 'study_document.dart';
import 'study_pdf_column.dart';
import 'study_transform.dart';

class EditingController extends EditingBase with StudyInteraction, StudyTransforms, StudySelectionTools, StudySelectionOverlay, StudyCardActions, StudyCardFork, StudyCardMemory, StudyConnectionTools {
  EditingController(super.canvasScope);
  @override
  final selectionTransform = CanvasSelectionTransform();
  @override
  StudyTransformSession? get transformSession => selectionTransform.transformSession;
  @override
  DocumentModel? get document => _document;
  DocumentModel? _document;
  @override
  void attach(DocumentModel model) {
    _document = model;
  }

  @override
  StudyCard? textCard;
  @override
  final textInput = TextEditingController();
  @override
  final textFocus = FocusNode();
  @override
  String textBase = '';
  int _textOpenRequest = 0;
  int? _draftToast;
  @override
  bool newText = false, textSaving = false;
  @override
  String? editingPassage, passageEditCheckpoint;
  @override
  final selectionMenuKey = GlobalKey();
  @override
  final cardActionsKey = GlobalKey();
  @override
  final overviewActionsKey = GlobalKey();
  @override
  Rect? selectionBounds;
  @override
  bool draggingSnapshot = false;
  @override
  bool selectionReady = false;
  @override
  bool get selectionDragging =>
      selectionTransform.selectionHandle != null ||
      (selectionReady && canvasScope.input.contacts.role == CanvasGesture.objectDragging);
  @override
  bool selectionToolbarDocked = false, selectionMeasurePending = false;
  @override
  List<Rect> selectionObstacles = [];
  @override
  bool groupTransform = false, cropOnly = false;
  @override
  bool get groupSelected =>
      selectionReady &&
      !cropOnly &&
      selectionBounds != null &&
      (selection.length > 1 || detail.strokeIds.isNotEmpty);
  @override
  bool insideGroup(Offset point) =>
      groupSelected &&
      selectionBounds!.contains(point) &&
      (groupTransform ||
          selectionPolygon.isEmpty ||
          (Path()..addPolygon(selectionPolygon, true)).contains(point));
  @override
  bool lassoRectangle = false, captureLasso = false;
  @override
  final selectionKinds = StudySelectionKind.values.toSet();
  @override
  bool selectionBusy = false;
  @override
  List<StudyAnchor>? linkStart;
  @override
  final links = ConnectionGesture();
  @override
  String? editingConnectionId;
  @override
  CanvasEdgePanel? edgePanel;
  @override
  List<Offset> selectionPolygon = [];
  @override
  final selection = <String>{};
  @override
  final detail = StudySelection();
  @override
  Timer? highlightTimer;
  @override
  Rect? regionSelection, sourceHighlight;
  @override
  bool get editingCanvas =>
      textCard != null ||
      transformSession != null ||
      canvasScope.repository.importing ||
      selectionBusy ||
      (document != null && document!.edit != canvasScope.repository.persistence.savedEdit) ||
      canvasScope.repository.persistence.saving != null ||
      canvasScope.input.drawingPointer != null ||
      canvasScope.input.erasing ||
      selectionTransform.rotatePivot != null ||
      canvasScope.input.pdfPinching;
  @override
  bool get wholeCardSelected => selection.isNotEmpty && detail.objectId == null;

  @override
  StudyPaperLease acquirePaper(StudyCard root) {
    final base = file_path.normalize(widget.pdfLibraryRoot!);
    final source = file_path.normalize(file_path.join(base, root.source));
    final scope = widget.standalone ? 'notebooks/${widget.notebookId}' : widget.ctl.lecture!.dir;
    final folder = file_path.normalize(file_path.join(base, scope, 'courseware'));
    if (!file_path.isWithin(base, source) || !file_path.isWithin(base, folder)) {
      throw StateError(l10n.pdfDockChanged);
    }
    final title = file_path.basenameWithoutExtension(root.title);
    final output = file_path.join(folder, '$title${l10n.pdfDockSuffix}.pdf');
    return canvasScope.reader.papers.acquire(source, output, () async {
      await Directory(folder).create(recursive: true);
      return widget.openCanvasPDF(source, output);
    });
  }

  @override
  Future<void> setPDFView(StudyCard c, String view) async {
    if (canvasScope.repository.importing ||
        !await canvasScope.mount.flush() ||
        !mounted ||
        !document!.cards.contains(c)) {
      return;
    }
    if (view == 'column') {
      await expandPDFColumn(c);
      return;
    }
    try {
      if (c.pdfColumn.isNotEmpty) {
        document!.collapsePDFColumn(c.id);
      } else {
        document!.checkpoint();
      }
      c.pdfPaged = view == 'paged';
      if (c.collapsed) {
        c.collapsed = false;
        c.rect = Rect.fromLTWH(c.rect.left, c.rect.top, c.rect.width, math.max(240, c.expandedH));
      }
      document!.changed();
      await canvasScope.mount.flush();
    } catch (e) {
      if (mounted) toast(errorText(e), kind: ToastKind.error);
    }
  }

  @override
  Future<dynamic> loadPDFPage(StudyCard card, int page) => widget.standalone
      ? widget.api.get('${widget.canvasPath}/pdf-page', {'source': card.source, 'page': '$page'})
      : widget.api.studyPDFPage(widget.canvasId, card.source, page);

  Future<Map> _expandedPage(StudyCard root, int page) async {
    try {
      return await loadPDFPage(root, page) as Map;
    } catch (_) {
      if (!canvasScope.reader.inlinePDF) rethrow;
    }
    final lease = acquirePaper(root);
    try {
      final pdf = await lease.document;
      final rel = file_path.join(file_path.dirname(root.source), 'canvas-page-$page.png');
      final target = File(file_path.join(widget.pdfLibraryRoot!, rel));
      await target.parent.create(recursive: true);
      if (!await target.exists()) {
        final tmp = File('${target.path}.${studyId()}.tmp');
        try {
          await tmp.writeAsBytes(await pdf.render(page), flush: true);
          await tmp.rename(target.path);
        } finally {
          if (await tmp.exists()) await tmp.delete();
        }
      }
      final size = pdf.sizes[page - 1];
      return {
        'file': rel,
        'width': size.width,
        'height': size.height,
        'text': page == root.page ? root.text : '',
      };
    } finally {
      await lease.release();
    }
  }

  @override
  Future<void> expandPDFColumn(StudyCard root) async {
    if (canvasScope.repository.importing) return;
    final d = document!;
    update(() => canvasScope.repository.importing = true);
    try {
      d.beginPDFColumn(root);
      if (!await canvasScope.mount.flush()) return;
      for (var page = 1; page <= root.pageCount; page++) {
        if (!mounted || !d.cards.contains(root) || root.pdfColumn != root.id) {
          return;
        }
        if (d.pdfPages(root.id).any((c) => c.page == page)) continue;
        update(() => canvasScope.repository.status = '正在展开课件 $page / ${root.pageCount} 页');
        final data = await _expandedPage(root, page);
        if (!mounted || !d.cards.contains(root) || root.pdfColumn != root.id) {
          return;
        }
        d.appendPDFPage(root, page, data);
        if (!await canvasScope.mount.flush()) return;
      }
    } catch (e) {
      if (mounted) toast('展开未完成：$e。已展开的页面和笔迹已保留，可点击“继续展开整列”重试');
    } finally {
      if (mounted) {
        update(() {
          canvasScope.repository.importing = false;
        });
      }
    }
  }

  @override
  Future<void> collapsePDFColumn(String id) async {
    try {
      document!.collapsePDFColumn(id);
      await canvasScope.mount.flush();
    } catch (e) {
      if (mounted) toast(errorText(e), kind: ToastKind.error);
    }
  }

  @override
  StudyCard? liveTextCard(StudyDocument doc, StudyCard card) => doc.cards
      .where(
        (c) =>
            c.id == card.id &&
            c.type == card.type &&
            c.documentId == card.documentId &&
            c.generation == card.generation,
      )
      .firstOrNull;

  Future<Map> _readEditableNote(StudyCard card) async {
    final current = await widget.api.get('/api/notes/${Uri.encodeComponent(card.documentId)}') as Map;
    final scope = card.lessonNote ? widget.player?.lectureId : widget.player?.course?.id;
    if (scope == null || current[card.lessonNote ? 'lecture_id' : 'course_id'] != scope) {
      throw StateError(l10n.studyEvidenceMissing);
    }
    return current;
  }

  @override
  Future<void> text([StudyCard? card, TextRange? passage]) async {
    if (textSaving) return;
    final request = ++_textOpenRequest;
    if (_draftToast != null) {
      final controller = Toast.of(context);
      if (controller.serial == _draftToast) controller.dismiss();
      _draftToast = null;
    }
    if (card != null && textCard?.id == card.id) {
      textFocus.requestFocus();
      return;
    }
    if (textCard != null && !await saveText()) return;
    if (!mounted || request != _textOpenRequest) return;
    final d = document!;
    if (card == null && !d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    if (card != null) {
      final shown = card.text;
      if (card.linkedNote || card.lessonNote) {
        try {
          final note = await _readEditableNote(card);
          if (!mounted || document != d || request != _textOpenRequest) return;
          card = liveTextCard(d, card);
          if (card == null) return;
          final body = note['body'] as String? ?? '';
          if (body != shown) passage = null;
          if (card.text != body) {
            canvasScope.reader.rebaseMarkdownNotes(card, body);
            card.text = body;
            d.changed();
          }
        } catch (e) {
          if (mounted && request == _textOpenRequest) toast(errorText(e), kind: ToastKind.error);
          return;
        }
      } else {
        card = liveTextCard(d, card);
        if (card == null) return;
      }
    }
    if (!d.editable(card?.layer ?? d.activeLayer)) {
      toast(l10n.studyLocked, kind: ToastKind.warning);
      return;
    }
    final center = canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero));
    final target =
        card ??
        StudyCard(
          id: studyId(),
          type: 'text',
          layer: d.activeLayer,
          rect: Rect.fromCenter(center: center, width: 480, height: 360),
          title: l10n.studyTextCard,
          text: '',
        );
    if (target != textCard) {
      textBase = target.text;
      textInput.value = TextEditingValue(
        text: target.text,
        selection: TextSelection.collapsed(offset: target.markdownReader ? 0 : target.text.length),
      );
    }
    if (passage != null && passage.isValid && passage.end <= textInput.text.length) {
      textInput.selection = TextSelection(baseOffset: passage.start, extentOffset: passage.end);
    }
    _startText(target, fresh: card == null);
  }

  void _startText(StudyCard target, {required bool fresh}) {
    clearSelection();
    update(() {
      textCard = target;
      newText = fresh;
      canvasScope.tools.activeTool = StudyTool.select;
      if (target.collapsed) canvasScope.scene.setCardCollapsed(target, false);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && textCard == target) textFocus.requestFocus();
    });
  }

  void _cancelText() {
    final card = textCard;
    if (card == null || textSaving) return;
    final d = document!;
    final fresh = newText;
    final base = textBase;
    final draft = textInput.value.copyWith(composing: TextRange.empty);
    _endText();
    textInput.clear();
    if (draft.text == base) return;

    // A cancelled draft belongs to this editor session, never to document history.
    final request = ++_textOpenRequest;
    final controller = Toast.of(context);
    void offer(String message) {
      controller.show(ToastMessage(
        message,
        topClearance: canvasScope.bars.topBarsBottom,
        action: l10n.studyCanvasRecoverDraft,
        onAction: () {
          if (!mounted) return;
          if (document != d || _textOpenRequest != request) {
            toast(l10n.studyCanvasDraftExpired, kind: ToastKind.warning);
            return;
          }
          if (textCard != null || canvasScope.input.contacts.active || ModalRoute.isCurrentOf(context) == false) {
            offer(l10n.studyCanvasDraftBusy);
            return;
          }
          final target = fresh ? card : liveTextCard(d, card);
          if (target == null || !d.editable(target.layer)) {
            toast(target == null ? l10n.studyEvidenceMissing : l10n.studyLocked, kind: ToastKind.warning);
            return;
          }
          _draftToast = null;
          // Keep the original base so a later save still detects external changes.
          textBase = base;
          textInput.value = draft;
          _startText(target, fresh: fresh);
        },
      ));
      _draftToast = controller.serial;
    }

    offer(l10n.studyCanvasEditCancelled);
  }

  void _endText() {
    textFocus.unfocus();
    update(() {
      textCard = null;
      newText = false;
    });
  }

  @override
  Future<bool> saveText() async {
    final editing = textCard;
    if (editing == null) return true;
    if (textSaving) return false;
    final d = document!;
    var text = textInput.text;
    if (text == textBase) {
      _endText();
      return true;
    }
    if (newText && !d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return false;
    }
    var card = newText ? editing : liveTextCard(d, editing);
    if (card == null) {
      toast(l10n.studyEvidenceMissing, kind: ToastKind.warning);
      return false;
    }
    if (!card.linkedNote && !card.lessonNote && card.text != textBase) {
      toast('这张卡片的正文已更新，当前输入已保留');
      return false;
    }
    if (!d.editable(card.layer)) {
      toast(l10n.studyLocked, kind: ToastKind.warning);
      return false;
    }
    if (utf8.encode(text).length > 800000) {
      toast(l10n.studyTextSizeLimit, kind: ToastKind.warning);
      return false;
    }
    if (card.lessonNote || card.linkedNote) {
      update(() => textSaving = true);
      try {
        final current = await _readEditableNote(card);
        if (!mounted || document != d || liveTextCard(d, card) == null) {
          return false;
        }
        if ((current['body'] ?? '') != textBase) {
          toast('讲义原文已更新，当前输入已保留。可复制草稿后重新编辑。');
          return false;
        }
        final saved = await widget.api.put('/api/notes', {
          ...current.cast<String, dynamic>(),
          'body': text,
          'base_body': textBase,
          'base_title': ?(current['title'] as String?),
        }) as Map;
        text = saved['body'] as String? ?? '';
      } catch (e) {
        if (mounted) toast(errorText(e), kind: ToastKind.error);
        return false;
      } finally {
        if (mounted) update(() => textSaving = false);
      }
      if (!mounted || document != d) return false;
      card = liveTextCard(d, card);
      if (card == null) return false;
    } else {
      d.checkpoint();
    }
    canvasScope.reader.rebaseMarkdownNotes(card, text);
    card.text = text;
    if (newText) d.cards.add(card);
    _endText();
    d.changed();
    return true;
  }

  @override
  Widget textEditor(StudyCard card) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () => unawaited(saveText()),
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () => unawaited(saveText()),
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (textInput.value.composing.isCollapsed) _cancelText();
      },
    },
    child: Column(
      children: [
        Expanded(
          child: MarkdownEditing(controller:textInput,readOnly:textSaving,
            pick:()=>pickReference(context,widget.api,doc:document,canvas:widget.canvasId,playheadMs:widget.playheadMs,
              player:widget.player,videoTimes:canvasScope.media.localVideoTimes),
            builder:(menu,changed)=>TextField(
            contextMenuBuilder:menu,onChanged:changed,
            key: const ValueKey('study-inline-text'),
            controller: textInput,
            focusNode: textFocus,
            autofocus: true,
            readOnly: textSaving,
            maxLines: null,
            minLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            maxLength: card.markdownReader ? 800000 : 200000,
            decoration: InputDecoration(
              border: InputBorder.none,
              counterText: '',
              contentPadding: const EdgeInsets.all(12),
              hintText: l10n.studyTextHint,
            ),
          )),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (card.markdownReader)
              ValueListenableBuilder<bool>(
                valueListenable: canvasScope.media.hasLecturePosition,
                builder: (_, available, _) => !available
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: l10n.handoutInsertTime,
                        icon: const Icon(Icons.more_time_rounded, size: 18),
                        onPressed: textSaving ? null : () => canvasScope.media.insertLectureTime(card),
                      ),
              ),
            IconButton(
              tooltip: l10n.commonCancel,
              icon: const Icon(Icons.close, size: 18),
              onPressed: textSaving ? null : _cancelText,
            ),
            IconButton(
              tooltip: l10n.commonSave,
              icon: const Icon(Icons.check, size: 18),
              onPressed: textSaving ? null : saveText,
            ),
          ],
        ),
      ],
    ),
  );

  @override
  Future<void> ask() => canvasScope.drawer.openConversation();

  @override
  void openPlayerPanel() => showDialog<void>(
    context: context,
    builder: (_) => Dialog(
      child: SizedBox(
        width: 480,
        height: math.min(600, canvasScope.viewport.size.height - 48),
        child: widget.panel,
      ),
    ),
  );

  @override
  void layers() {
    showModalBottomSheet(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: SizedBox(
            height: 330,
            child: Column(
              children: [
                ListTile(
                  title: Text(l10n.studyLayers),
                  trailing: IconButton(
                    tooltip: l10n.studyAddLayer,
                    icon: const Icon(Icons.add),
                    onPressed: () {
                      final d = document!;
                      if (d.layers.length >= 32) return;
                      d.checkpoint();
                      final l = StudyLayer(studyId(), l10n.studyLayerName(d.layers.length + 1));
                      d.layers.add(l);
                      d.activeLayer = l.id;
                      d.changed();
                      update(() {});
                    },
                  ),
                ),
                Expanded(
                  child: ListView(
                    children: [
                      for (final l in document!.layers)
                        ListTile(
                          selected: document!.activeLayer == l.id,
                          title: Text(l.name),
                          onTap: () {
                            update(() => document!.activeLayer = l.id);
                            update(() {});
                          },
                          leading: IconButton(
                            tooltip: l10n.studyToggleVisible,
                            icon: Icon(l.visible ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                            onPressed: () {
                              document!.checkpoint();
                              l.visible = !l.visible;
                              document!.changed();
                              update(() {});
                            },
                          ),
                          trailing: IconButton(
                            tooltip: l10n.studyToggleLocked,
                            icon: Icon(l.locked ? Icons.lock_outline : Icons.lock_open_outlined),
                            onPressed: () {
                              document!.checkpoint();
                              l.locked = !l.locked;
                              document!.changed();
                              update(() {});
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void moveDock(String id, StudyDockPlacement next) {
    update(() {
      switch (id) {
        case 'ai':
          canvasScope.tools.aiPlacement = next;
        default:
          canvasScope.tools.penPlacement = next;
          canvasScope.bars.dockSmall = false;
      }
    });
    unawaited(canvasScope.drawer.saveLayout());
  }

  @override
  Future<void> undo() async {
    // Match the keyboard guard when a second hand taps the toolbar.
    if (canvasScope.input.contacts.active) return;
    await document?.undo();
  }

  @override
  void redo() {
    if (canvasScope.input.contacts.active) return;
    document?.redo();
  }

  @override
  void finishErase({required bool cancel}) {
    canvasScope.viewport.visibility.pictures.endErase();
    document?.finishErase(cancel: cancel);
  }

  @override
  /// One pointer sequence, including a stroke split across storage chunks,
  /// enters history exactly once. Shape recognition remains a separate edit.
  void commitStroke(StudyStroke stroke, List<InkPoint>? shape) {
    final d = document;
    if (d == null || stroke.points.isEmpty) return;
    final firstNew = d.strokes.length;
    final controlsChanged =
        !d.canUndo ||
        d.canRedo ||
        wholeCardSelected ||
        selectionReady ||
        (selection.firstOrNull ?? '') != stroke.anchor;
    d.addStroke(stroke);
    if (shape != null) _commitShape(firstNew, shape);
    if (controlsChanged) selectionTransform.controls.value++;
    final added = d.strokes.getRange(firstNew, d.strokes.length);
    InkJournal.of(d).commit(added);
    detail.clear();
    detail.strokeIds.addAll(added.map((s) => s.id));
    var region = added.map((s) => d.worldStroke(s).bounds).reduce((a, b) => a.expandToInclude(b)).inflate(16);
    selectionPolygon = [];
    regionSelection = region;
    selection.clear();
    final anchored = d.cardById(stroke.anchor);
    if (anchored != null) {
      selection.add(anchored.id);
      detail.objectId = anchored.id;
      region = region.intersect(sourceBounds(anchored));
      detail.region = normalizeRegion(region, sourceBounds(anchored));
    } else {
      detail.region = region;
    }
  }

  void _commitShape(int firstNew, List<InkPoint> shape) {
    final d = document!, original = document!.strokes.last;
    // The first checkpoint restores the actual freehand input; a second undo
    // removes that physical stroke. No shape-only fields enter the sync format.
    d.checkpointInkTail(firstNew);
    d.strokes.removeRange(firstNew, d.strokes.length);
    d.strokes.addAll(
      StudyDocument.chunks(
        StudyStroke(
          id: original.gesture,
          gesture: original.gesture,
          layer: original.layer,
          points: shape,
          color: original.color,
          width: original.width,
          brush: original.brush,
          tool: original.tool,
          anchor: original.anchor,
          page: original.page,
        ),
      ),
    );
    d.changed();
  }
}
