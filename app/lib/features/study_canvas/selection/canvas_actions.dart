import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/clipboard_files.dart';
import '../../../core/study_reference.dart';
import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../camera/canvas_snap.dart';
import '../model/study_document.dart';
import '../model/study_history.dart' show captureTransform;
import '../model/study_transform.dart';
import '../scope/canvas_config.dart';
import '../scope/canvas_ports.dart';
import '../scope/canvas_tool_widgets.dart';
import 'canvas_commands.dart';
import 'canvas_graph_actions.dart';
import 'canvas_plugin_actions.dart';

CanvasActionRegistry canvasActions(CanvasScope scope, {bool? clipboard}) {
  final r = CanvasActionRegistry(scope, clipboard: clipboard);
  final s = r.selection, d = r.document, e = scope.edits;
  final view = CanvasViewActions(scope);
  final card = s.single ? d.cardById(s.ids.single) : null;
  final ink = s.strokes.isNotEmpty, content = ink || s.ids.isNotEmpty;
  final selected = content || s.region != null;
  final busy = s.busy ? l10n.canvasBusy : null;
  final locked = busy ?? (s.locked ? l10n.studyLocked : null);
  final write = busy ?? (!s.writable ? l10n.studyLocked : null);
  final empty = selected ? null : l10n.studySelectionEmpty;
  void add(
    String id,
    String title,
    IconData icon,
    FutureOr<void> Function() run, {
    CanvasGroup group = CanvasGroup.edit,
    String? reason,
    int primary = 0,
    String shortcut = '',
    bool menu = true,
    bool global = false,
  }) {
    r.register(
      CanvasAction(
        'canvas/$id',
        title,
        icon,
        run,
        group: group,
        disabled: reason,
        primary: primary,
        shortcut: shortcut,
        menu: menu,
        global: global,
      ),
    );
  }

  const organize = CanvasGroup.organize, learn = CanvasGroup.learn, extra = CanvasGroup.extra;
  add(
    'fit',
    l10n.studyFit,
    Icons.fit_screen_outlined,
    scope.viewport.fit,
    shortcut: 'Shift + 1',
    menu: !selected,
    global: !scope.bars.showZoomControls,
  );
  add(
    'focus',
    l10n.studyCanvasFocus,
    Icons.center_focus_strong,
    () {
      view.fitSelection();
    },
    shortcut: 'F / Shift + 2',
    group: organize,
    reason: empty,
    menu: selected,
  );
  add('actual', l10n.studyCanvasActual, Icons.zoom_in_map, view.actual, shortcut: '0', menu: false);
  add(
    'previous',
    l10n.studyCanvasPrevious,
    Icons.arrow_back,
    () {
      view.visit(false);
    },
    shortcut: '[',
    reason: scope.viewport.motion.canVisit(d, false) ? null : l10n.canvasNoPrevious,
    menu: false,
  );
  add(
    'next',
    l10n.studyCanvasNext,
    Icons.arrow_forward,
    () {
      view.visit(true);
    },
    shortcut: ']',
    reason: scope.viewport.motion.canVisit(d, true) ? null : l10n.canvasNoNext,
    menu: false,
  );
  add('zoom-in', l10n.studyZoomIn, Icons.add, () => scope.viewport.zoomBy(1.2), shortcut: '+', menu: false);
  add('zoom-out', l10n.studyZoomOut, Icons.remove, () => scope.viewport.zoomBy(1 / 1.2), shortcut: '−', menu: false);
  add(
    'undo',
    l10n.commonUndo,
    Icons.undo,
    e.undo,
    shortcut: '⌘Z',
    menu: false,
    reason: d.canUndo ? null : l10n.canvasNoUndo,
  );
  add(
    'redo',
    l10n.studyRedo,
    Icons.redo,
    e.redo,
    shortcut: '⌘⇧Z',
    menu: false,
    reason: d.canRedo ? null : l10n.canvasNoRedo,
  );
  for (final (tool, label, icon, key) in [
    (StudyTool.select, l10n.studySelectTool, Icons.near_me_outlined, 'V'),
    (StudyTool.pan, l10n.studyHandTool, Icons.pan_tool_outlined, 'H'),
    (StudyTool.pen, l10n.studyPenTool, Icons.edit_outlined, 'D'),
    (StudyTool.eraser, l10n.studyEraser, Icons.auto_fix_normal, 'E'),
  ]) {
    add(tool.name, label, icon, () => scope.tools.chooseTool(tool), menu: false, shortcut: key);
  }
  add('pages', l10n.canvasPageList, Icons.view_sidebar_outlined, scope.bars.pageIndex, menu: false);
  add('folder', l10n.folderRoot, Icons.folder_open_outlined, scope.bars.openMaterialFolder, menu: false);
  add('paper', l10n.canvasPaper, Icons.wallpaper_outlined, scope.bars.paperSettings, menu: false);
  add('layers', l10n.studyLayers, Icons.layers_outlined, e.layers, menu: false);
  add('media', l10n.studyInsertMedia, Icons.add, scope.transfer.chooseImport, menu: false, reason: write);
  add(
    'shelf',
    l10n.studyShelf,
    Icons.inventory_2_outlined,
    scope.bars.toggleShelf,
    menu: false,
    reason: scope.drawer.usesCourses ? null : l10n.canvasNoCourse,
  );
  add('conversation', l10n.studyOpenAIConversation, Icons.forum_outlined, () async {
    final archive = scope.drawer.threads
        .where((c) => !c.canvasAside && c.id == scope.drawer.activeConversation)
        .firstOrNull;
    if (archive != null && s.empty) {
      scope.drawer.activateThread(archive.id);
    } else {
      await e.ask();
    }
  }, menu: false);
  add(
    'ask',
    l10n.studyAskHint,
    Icons.auto_awesome_outlined,
    e.ask,
    group: learn,
    primary: 100,
    reason: empty,
    menu: selected,
  );
  add('new-text', l10n.studyInsertTextNote, Icons.text_fields, () => e.text(), reason: write, menu: !selected);
  if (card != null) {
    final c = card;
    if (!c.isSection) {
      add(
        'center',
        l10n.studyCenterCard,
        Icons.center_focus_strong_rounded,
        () => scope.viewport.centerCard(c),
        menu: false,
      );
      add(
        'read',
        l10n.studyOpenMaterial,
        Icons.open_in_full_rounded,
        () => scope.reader.openMaterialReader(c),
        menu: false,
      );
    }
    final writable = d.editable(c.layer) ? busy : l10n.studyLocked;
    if (c.type == 'text' && !c.passageNote && !c.importControl && !c.isSection && c.portal.isEmpty) {
      if (c.markdownReader) {
        add('reflow', l10n.paperReflow, Icons.format_line_spacing, () async {
          final width = await showDialog<double>(
            context: scope.context,
            builder: (ctx) => SimpleDialog(
              title: Text(l10n.paperReflow),
              children: [
                for (final w in [480.0, 600.0, 760.0, 960.0, 1200.0])
                  SimpleDialogOption(onPressed: () => Navigator.pop(ctx, w), child: Text('${w.toInt()} dp')),
              ],
            ),
          );
          if (width == null ||
              width == c.paperWidth ||
              !scope.mounted ||
              scope.document != d ||
              !d.editable(c.layer) ||
              d.cardById(c.id) != c) {
            return;
          }
          final view = d.passageViews[c.id];
          final surface = d.surfaceFor(c)!;
          final origins = <String, (Locator, Offset)>{};
          if (view != null) {
            for (final s in d.inkOnCard(c.id)) {
              if (s.space != InkSpace.markdown || !d.editable(s.layer)) continue;
              final point = view.passageAt(surface.world(s.bounds.center));
              if (point == null) continue;
              final box = view.passageRect(point);
              if (box != null) origins[s.id] = (point, surface.local(box.topLeft));
            }
          }
          d.checkpoint();
          c.paperWidth = width;
          d.changed();
          final revision = d.edit;
          await WidgetsBinding.instance.endOfFrame;
          if (!scope.mounted || scope.document != d || d.edit != revision || origins.isEmpty) return;
          final next = d.surfaceFor(c)!;
          for (final entry in origins.entries) {
            final box = d.passageViews[c.id]?.passageRect(entry.value.$1);
            final s = d.strokeById(entry.key);
            if (box == null || s == null) continue;
            final delta = next.local(box.topLeft) - entry.value.$2;
            d.strokes[d.strokeSlot(s.id)] = s.withPoints(s.mappedPoints((p) => p + delta));
          }
          d.changed();
        }, reason: writable);
      }
      add(
        'edit',
        c.markdownReader ? l10n.studyEditMarkdown : l10n.studyEditText,
        Icons.edit_outlined,
        () => e.text(c),
        reason: writable,
      );
    }
    add(
      'rename',
      l10n.commonRename,
      Icons.drive_file_rename_outline,
      () => scope.scene.renameCard(c),
      reason: writable,
    );
    add(
      'lock',
      c.positionLocked ? l10n.studyUnlockPosition : l10n.studyLockPosition,
      c.positionLocked ? Icons.lock_open_outlined : Icons.lock_outline,
      () {
        d.checkpoint();
        c.positionLocked = !c.positionLocked;
        d.changed();
      },
      reason: writable,
      primary: 60,
      group: organize,
    );
    if (c.type == 'image' && c.path.isNotEmpty) {
      add(
        'crop',
        l10n.studyCropRectangle,
        Icons.crop_rounded,
        () => e.selectionJob(() => e.cropCardImage(c, free: false)),
        reason: locked ?? write,
        primary: 96,
      );
      add(
        'free-crop',
        l10n.studyCropFreehand,
        Icons.gesture_rounded,
        () => e.selectionJob(() => e.cropCardImage(c, free: true)),
        reason: locked ?? write,
        primary: 95,
      );
    }
    if (c.nativePdf && c.source.isNotEmpty && c.pageCount > 0) {
      add(
        'convert',
        l10n.studyConvertMarkdown,
        Icons.document_scanner_rounded,
        () => scope.reader.convertPDF(d, c),
        reason: write,
      );
    }
    if (c.type == 'video' || c.type == 'lecture') {
      final id = scope.media.lectureLinks.recordingId(c);
      final docs = id.isEmpty ? const <StudyCard>[] : scope.media.lectureLinks.relatedDocuments(id);
      if (docs.isNotEmpty) {
        add(
          'handouts',
          l10n.handoutRelated,
          Icons.menu_book_outlined,
          () => scope.media.locateDocument(docs),
          group: learn,
          primary: 93,
        );
      }
      add(
        'transcribe',
        l10n.studyTranscribeClip,
        Icons.record_voice_over_outlined,
        () => scope.media.transcribeClip(d, c),
        group: learn,
      );
    }
    if (c.origin case final origin?) {
      add('origin', l10n.studyCardOrigin, Icons.call_split_rounded, () => e.openOrigin(origin), group: learn);
    }
    add('memory', l10n.studyCardMemory, Icons.psychology_alt_outlined, () => e.editCardMemory(c), group: learn);
    if (!c.generated) {
      for (final (index, source) in c.sources.skip(c.derivedAsideCard ? 1 : 0).indexed) {
        add(
          'source-$index',
          l10n.studySelectionSource(source.page > 0 ? '${source.kind} · ${source.page}' : source.kind),
          Icons.link,
          () async {
            if (c.originAnchor == null) {
              await scope.evidence.focusSource(source);
            } else {
              await scope.reader.returnToPDF(c, source);
            }
          },
          group: learn,
        );
      }
    }
    if (c.derivedAsideCard && !c.fitsAsideHeight && !c.collapsed) {
      add('fit-content', l10n.studyCardFitContent, Icons.fit_screen_outlined, () {
        d.checkpoint();
        c.expandedH = 0;
        d.changed();
      }, reason: locked);
    }
    if (!c.derivedAsideCard && !(c.type == 'pdfdoc' && c.pdfColumn.isNotEmpty) && c.quarterTurns == 0 && !c.isSection) {
      add(
        'collapse',
        c.collapsed ? l10n.studyCardExpand : l10n.studyCardCollapse,
        c.collapsed ? Icons.unfold_more_rounded : Icons.unfold_less_rounded,
        () {
          d.checkpoint();
          scope.scene.setCardCollapsed(c, !c.collapsed);
          d.changed();
        },
        reason: writable,
      );
    }
    if (c.pdfColumn.isNotEmpty) {
      add(
        'fold-column',
        l10n.studyCardFoldColumn,
        Icons.vertical_align_center_rounded,
        () => e.collapsePDFColumn(c.pdfColumn),
        reason: locked,
      );
    }
    if (c.generated) {
      add(
        'knowledge',
        l10n.studyCardEditKnowledge,
        Icons.edit_outlined,
        () => scope.drawer.editKnowledge(c),
        reason: writable,
      );
    }
    if (c.passageNote) {
      add('annotation', l10n.studyEditAnnotation, Icons.edit_outlined, () {
        if (c.collapsed) {
          d.checkpoint();
          scope.scene.setCardCollapsed(c, false);
          d.changed();
        }
        scope.update(() {
          e.editingPassage = c.id;
          e.passageEditCheckpoint = null;
        });
      }, reason: writable);
    }
    if (c.derivedAsideCard) {
      add(
        'new-thread',
        l10n.studyThreadNew,
        Icons.add_comment_outlined,
        () => scope.drawer.chooseConversation(c, newConversation: true),
        group: learn,
      );
    }
    if (c.canvasAside) {
      final thread = scope.drawer.threadSessions[c.id];
      add(
        'course-scope',
        l10n.studyCourseScopeChip,
        thread?.usesCourseSources == true ? Icons.check_box_outlined : Icons.check_box_outline_blank,
        () {
          thread?.setCourseScope(!thread.usesCourseSources);
        },
        reason: thread == null || thread.data == null || thread.busy ? l10n.canvasBusy : null,
        group: learn,
      );
    }
  }
  if (card != null || s.ids.isEmpty && s.strokes.length == 1) {
    add('copy-link', l10n.canvasLinkCopy, Icons.link, () async {
      final ref = CanvasRef(
        s.canvasId,
        card?.id ?? s.strokes.single,
        ink: card == null,
        page: (card?.page ?? 0) > 0 ? card?.page : null,
        seconds: card?.type == 'lecture'
            ? scope.widget.playheadMs ~/ 1000
            : card?.type == 'video'
            ? (scope.media.localVideoTimes[card?.id] ?? 0) ~/ 1000
            : null,
      );
      await Clipboard.setData(ClipboardData(text: ref.link.toString()));
      ClipboardAvailability.copied();
      if (scope.mounted) scope.toast(l10n.canvasCopyDone);
    }, group: learn);
  }
  if (selected) {
    if (card == null) {
      add(
        'excerpt',
        ink ? l10n.studyExcerpt : l10n.studyExcerptHint,
        Icons.crop_rounded,
        e.captureRegionCard,
        reason: write,
        primary: ink ? 0 : 97,
      );
    }
    add(
      'snapshot',
      l10n.studySnapshotDrag,
      Icons.add_photo_alternate_outlined,
      scope.transfer.attachSnapshot,
      reason: busy,
      primary: 99,
      group: learn,
    );
    add(
      'relate',
      e.linkStart != null
          ? l10n.studyRelateHereHint
          : content
          ? l10n.studyRelate
          : l10n.studyRelateHint,
      Icons.add_link_rounded,
      () => e.selectionJob(e.linkSelection),
      reason: write,
      group: learn,
      primary: e.linkStart != null || !content ? 94 : 0,
    );
    if (e.linkStart != null) {
      add(
        'cancel-link',
        l10n.studyLinkCancel,
        Icons.link_off,
        () => scope.update(() {
          e.linkStart = null;
        }),
        group: learn,
      );
    }
    if (e.groupSelected && e.regionCanTransform) {
      add(
        'transform',
        e.groupTransform ? l10n.commonFinished : l10n.studyTransformSelection,
        e.groupTransform ? Icons.check : Icons.aspect_ratio,
        () => scope.update(() {
          e.groupTransform = !e.groupTransform;
          e.selectionBounds = e.groupTransform ? e.boundsOfSelection() : e.regionSelection;
          scope.input.cursor.value++;
        }),
        primary: 90,
        group: organize,
      );
    }
    if (content) {
      add(
        'duplicate',
        l10n.studyDuplicateCard,
        Icons.copy_all_outlined,
        () => e.duplicateSelection(),
        primary: 78,
        reason: e.canDuplicateSelection ? write : l10n.studyLocked,
      );
      add(
        'delete',
        l10n.commonDelete,
        Icons.delete_outline_rounded,
        e.deleteSelection,
        primary: 79,
        reason: card != null && !d.canRemoveCard(card) ? l10n.studyLocked : locked,
      );
      add(
        'rotate',
        l10n.studyRotateSelection,
        Icons.rotate_right,
        () => e.selectionJob(e.rotateSelected),
        reason: locked,
        group: organize,
      );
      if (card != null) {
        add(
          'upright',
          l10n.studyRestoreUpright,
          Icons.rotate_left,
          () {
            final session = StudyTransformSession(d, Set.of(s.ids), {}, pivot: card.rect.center);
            session.preview(angle: -StudyCardTransform(card).angle);
            session.commit();
            scope.scene.invalidateScene();
            scope.update(() {});
          },
          group: organize,
          reason: locked,
        );
      }
      add(
        'export-md',
        l10n.studyExportSelectedMarkdown,
        Icons.ios_share,
        () => e.selectionJob(scope.transfer.exportSelectionMarkdown),
        group: extra,
      );
    }
    add('clear', l10n.studySelectionClear, Icons.deselect, e.clearSelection, group: extra);
  }
  final reviewing = d.review.busy;
  final paper = card != null && (card.markdownReader || card.type == 'pdf' || card.type == 'pdfdoc');
  if (paper && !card.markdownReader && !card.officeSource && scope.reader.inlinePDF && card.source.isNotEmpty) {
    add(
      'ink-export-pdf',
      l10n.inkBeautyPdf,
      Icons.picture_as_pdf_outlined,
      () => scope.transfer.exportAnnotatedPdf(card),
      group: extra,
      reason: busy,
    );
  }
  if (ink || paper || s.region != null) {
    add(
      'ink-beautify',
      paper ? l10n.inkBeautyPage : l10n.inkBeauty,
      Icons.auto_awesome,
      () => e.beautifyInk(card: paper ? card : null),
      group: learn,
      reason: reviewing ? l10n.canvasBusy : locked,
      primary: ink ? 87 : 0,
    );
  }
  if (d.strokes.isNotEmpty) {
    add(
      'ink-beautify-visible',
      l10n.inkBeautyView,
      Icons.auto_awesome_outlined,
      () => e.beautifyInk(visible: true),
      group: learn,
      reason: reviewing ? l10n.canvasBusy : busy,
      global: true,
    );
  }
  if (reviewing) {
    add('ink-cancel', l10n.commonCancel, Icons.close, () => d.review.cancel?.call(), group: extra, global: true);
  }
  if (ink) {
    add(
      'color',
      l10n.studySelectionColor,
      Icons.palette_outlined,
      () async {
        final color = await showDialog<int>(
          context: scope.context,
          builder: (ctx) => Dialog(
            insetPadding: const EdgeInsets.all(Space.lg),
            child: SizedBox(
              width: 320,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Space.lg),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.studySelectionColor, style: Theme.of(ctx).textTheme.titleMedium),
                    const SizedBox(height: Space.md),
                    CanvasSwatches(
                      selected: s.strokes.map((id) => d.strokeById(id)?.color).toSet().singleOrNull,
                      onPick: (value) => Navigator.pop(ctx, value),
                    ),
                    const SizedBox(height: Space.sm),
                    TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
                  ],
                ),
              ),
            ),
          ),
        );
        if (color != null && s.matches(scope, d) && e.selectionBounds != null) {
          e.styleInk(e.selectionBounds!, color: color);
        }
      },
      reason: locked,
      primary: 92,
    );
    add('width', l10n.studySelectionWidth, Icons.line_weight, e.setSelectionWidth, reason: locked);
    add('shape', l10n.studyEditShape, Icons.shape_line, () => e.selectionJob(e.editSelectedShape), reason: locked);
    add('level', l10n.inkLevel, Icons.horizontal_rule, () => e.selectionJob(e.levelInk), reason: locked);
    add('fair-copy', l10n.inkFairCopy, Icons.draw, () => e.selectionJob(e.copyInk), reason: write);
    add(
      'recognize',
      l10n.studyRecognizeInk,
      Icons.text_fields,
      () => e.selectionJob(e.recognizeSelectedInk),
      primary: 86,
      reason: write,
      group: learn,
    );
  }
  final movable = arrangementCount(e) >= 2;
  for (final a in Arrangement.values) {
    final (label, icon) = arrangementLabel(a);
    add(
      'arrange-${a.name}',
      label,
      icon,
      () => applyArrangement(e, d, a),
      group: organize,
      reason: movable ? busy : l10n.canvasNeedGroup,
      menu: movable,
    );
  }
  for (final (mode, label, icon) in [
    ('grid', l10n.studyCanvasGrid, Icons.grid_view_rounded),
    ('flow', l10n.canvasFlow, Icons.arrow_forward),
    ('vertical', l10n.canvasVertical, Icons.arrow_downward),
    ('compare', l10n.canvasCompare, Icons.view_column),
    ('workbench', l10n.canvasWorkbench, Icons.dashboard_customize_outlined),
  ]) {
    final allowed = movable && s.multiple || card?.isSection == true;
    add(
      'arrange-$mode',
      label,
      icon,
      () => tidySelection(e, mode),
      reason: allowed ? busy : l10n.canvasNeedGroup,
      menu: allowed,
      primary: mode == 'grid' ? 98 : 0,
      group: organize,
    );
  }
  add('filters', l10n.studySelectionFilters, Icons.filter_alt_outlined, e.editSelectionFilters, group: extra);
  add(
    'plugins',
    l10n.studyPlugins,
    Icons.extension_outlined,
    () => openCanvasCommands(scope, canvasActions, extensionsOnly: true),
    global: true,
    group: extra,
    menu: false,
  );
  add(
    'find',
    l10n.studyCanvasFindCards,
    Icons.search,
    () => openCanvasCommands(scope, canvasActions, cardsOnly: true),
    global: true,
    group: extra,
    menu: !selected,
    shortcut: '⌘F',
  );
  add(
    'sessions',
    l10n.bridgeSessions,
    Icons.history,
    scope.desk.manageDeskSessions,
    global: true,
    group: extra,
    menu: false,
  );
  add(
    'desk',
    scope.desk.deskRun == null ? l10n.canvasOrganizeNow : l10n.canvasOrganizeStatus,
    Icons.auto_fix_high,
    scope.desk.openDesk,
    global: true,
    menu: false,
  );
  add(
    'save',
    scope.repository.saveError == null ? l10n.commonSave : l10n.studySaveFailed,
    Icons.save,
    () async {
      await scope.mount.flush();
    },
    global: scope.repository.saveError != null,
    menu: false,
  );
  add(
    'record',
    scope.media.recordingCard == null ? l10n.studyRecordStart : l10n.studyRecordStop,
    Icons.mic,
    scope.media.recordingCard == null ? scope.media.startRecording : scope.media.finishRecording,
    global: true,
    menu: false,
    reason: scope.media.recordingTransition ? l10n.canvasBusy : null,
  );
  add(
    'paste',
    l10n.commonPaste,
    Icons.paste,
    () => scope.transfer.import(fromClipboard: true),
    reason: s.clipboard ? write : l10n.canvasPasteEmpty,
    global: true,
    shortcut: '⌘V',
  );
  add('fork', l10n.studyForkCard, Icons.call_split, e.forkCard, global: true, menu: !selected, reason: write);
  add('brush', l10n.canvasBrushSettings, Icons.brush, scope.tools.advancedPenSettings, global: true, menu: false);
  add('links', l10n.canvasEditLinks, Icons.link, scope.drawer.connectionSettings, global: true, menu: false);
  add(
    'deleted',
    l10n.studyDeletedCards,
    Icons.restore_from_trash_outlined,
    scope.repository.showDeletedCards,
    global: true,
    menu: false,
    group: extra,
    reason: busy,
  );
  add(
    'export',
    l10n.cleanExport,
    Icons.ios_share,
    scope.transfer.chooseExport,
    global: true,
    menu: !selected,
    group: extra,
  );
  if (scope.widget.onNewCanvas case final create?) {
    add('new-canvas', l10n.studyCreateBlankCanvas, Icons.add, create, global: true, menu: false);
  }
  registerGraphActions(r, card);
  registerPluginActions(r, card);
  return r;
}

/// Resize the dominant local dimension to match a rotated visual extent.
/// The visual top-left stays put. Ink follows the same content origin as a grip.
Rect _frame(StudyCard card, Rect target, Arrangement action) {
  final bounds = card.visualBounds;
  final width = action == Arrangement.equalWidth;
  if (!width && action != Arrangement.equalHeight) {
    return card.rect.shift(target.topLeft - bounds.topLeft);
  }
  final cos = math.cos(card.rotation).abs(), sin = math.sin(card.rotation).abs();
  final delta = (width ? target.width - bounds.width : target.height - bounds.height) / math.max(cos, sin);
  final growWidth = width == (cos >= sin);
  final w = (card.rect.width + (growWidth ? delta : 0)).clamp(24.0, 100000.0);
  final h = (card.rect.height + (growWidth ? 0 : delta)).clamp(24.0, 100000.0);
  final center = bounds.topLeft + Offset((w * cos + h * sin) / 2, (w * sin + h * cos) / 2);
  return Rect.fromCenter(center: center, width: w, height: h);
}

// A physical stroke can span many 65-sample chunks, including fragments
// left by the eraser. Never distribute those fragments separately.
Map<String, List<StudyStroke>> _gestures(StudyDocument d, Set<String> ids) {
  final groups = <String, List<StudyStroke>>{};
  if (ids.isEmpty) return groups;
  for (final stroke in d.selectedInk(const {}, ids)) {
    if (stroke.anchor.isEmpty && stroke.points.isNotEmpty) {
      (groups[stroke.gesture] ??= []).add(stroke);
    }
  }
  return groups;
}

int arrangementCount(EditingBase owner) {
  final d = owner.document!;
  final cards = d.cardsById(owner.selection).where((c) => _movable(d, c)).length;
  final strokes = _gestures(d, owner.detail.strokeIds).values.where((group) => group.every((s) => d.editable(s.layer)));
  return cards + strokes.length;
}

bool _movable(StudyDocument d, StudyCard c) =>
    c.onCanvas && d.canTransformCard(c) && d.inkOnCard(c.id).every((s) => d.editable(s.layer));

bool arrangeSelection(StudyDocument d, Set<String> selection, Arrangement action, {Set<String> strokeIds = const {}}) {
  final cards = d.cardsById(selection).where((c) => _movable(d, c)).toList();
  final groups = _gestures(d, strokeIds).values.where((group) => group.every((s) => d.editable(s.layer))).toList();
  if (cards.length + groups.length < 2) return false;
  final source = [
    for (final c in cards) c.visualBounds,
    for (final group in groups) group.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)),
  ];
  final frames = arrangeBounds(source, action);
  return _place(d, cards, groups, source, frames, action);
}

bool _place(
  StudyDocument d,
  List<StudyCard> cards,
  List<List<StudyStroke>> groups,
  List<Rect> source,
  List<Rect> frames,
  Arrangement action,
) {
  final changes = <StudyCard, Rect>{};
  for (final (i, card) in cards.indexed) {
    final r = _frame(card, frames[i], action);
    if ((r.topLeft - card.rect.topLeft).distance > 1e-7 || (r.bottomRight - card.rect.bottomRight).distance > 1e-7) {
      changes[card] = r;
    }
  }
  final free = <StudyStroke, StudyStroke>{};
  for (final (i, group) in groups.indexed) {
    final from = source[cards.length + i], to = frames[cards.length + i];
    if (from == to || from.isEmpty) continue;
    // Equal size scales the entire handwriting gesture uniformly, including
    // its nib width. Use the same scale bounds as the transform grips.
    var scale = math.max(to.width / from.width, to.height / from.height).clamp(1.0, 20.0);
    for (final s in group) {
      scale = math.min(scale, s.maxScale);
    }
    if (scale == 1 && to.topLeft == from.topLeft) continue;
    for (final s in group) {
      free[s] = s.withPoints(
        s.mappedPoints((p) => to.topLeft + (p - from.topLeft) * scale),
        width: s.scaledWidth(scale),
      );
    }
  }
  // World annotations on ordinary shapes travel with the shape's origin.
  // Paper samples are immutable and never enter this world-space operation.
  for (final e in changes.entries) {
    final c = e.key;
    if (c.markdownReader || c.type == 'pdf' || c.type == 'pdfdoc') continue;
    final ink = [
      for (final s in d.inkOnCard(c.id))
        if (s.space == InkSpace.world) s,
    ];
    // Copying a card copies its whole reader, so only do it for a card with ink.
    if (ink.isEmpty) continue;
    final next = c.copy()..rect = e.value;
    final delta = StudyCardTransform(next).toWorld(Offset.zero) - StudyCardTransform(c).toWorld(Offset.zero);
    for (final s in ink) {
      free[s] = s.withPoints(s.mappedPoints((p) => p + delta));
    }
  }
  if (changes.isEmpty && free.isEmpty) return false;
  d.checkpointTransform([for (final c in changes.keys) captureTransform(c)], free.keys.toList());
  for (final entry in changes.entries) {
    final card = entry.key;
    final transform = StudyCardTransform(card);

    if (card.derivedAsideCard) card.settledPlacement = true;
    card.expandedH = transform.expandedHeightForFrame(entry.value);
    card.rect = entry.value;
  }
  for (final entry in free.entries) {
    d.strokes[d.strokeSlot(entry.key.id)] = entry.value;
  }
  d.changed();
  return true;
}

/// Geometry includes pending edits. Ignore responses after a reload, local
/// mutation or selection change. The daemon never saves this preview.
Future<void> tidySelection(EditingBase owner, String mode) async {
  final d = owner.document!;
  final selected = {...owner.selection};
  final revision = d.revision, edit = d.edit, canvas = owner.canvasId;
  final sections = {
    for (final c in d.cardsById(selected))
      if (c.isSection) c.id,
  };
  final cards = [
    for (final c in d.cards)
      if (!c.isSection && (selected.contains(c.id) || sections.contains(c.sectionId)) && _movable(d, c)) c,
  ];
  if (cards.isEmpty) return;
  final moving = {for (final c in cards) c.id};
  final parents = {for (final c in cards) c.sectionId};
  final frames = [for (final c in cards) c.visualBounds];
  final origin = frames.reduce((a, b) => a.expandToInclude(b)).topLeft;
  Map<String, double> box(Rect r) => {'x': r.left, 'y': r.top, 'w': r.width, 'h': r.height};
  final result = await owner.widget.api.layoutCanvas(canvas, {
    'mode': mode,
    'origin': {'x': origin.dx, 'y': origin.dy},
    'items': [
      for (final c in cards) {'id': c.id, ...box(c.visualBounds)},
    ],
    'obstacles': [
      for (final c in d.cards)
        if (c.onCanvas && d.visible(c.layer) && !moving.contains(c.id) && !parents.contains(c.id)) box(c.visualBounds),
      for (final o in d.pluginObjects) box(o.rect),
      for (final s in d.strokes)
        if (s.anchor.isEmpty && d.strokeVisible(s) && !s.bounds.isEmpty) box(s.bounds),
    ],
  });
  if (!owner.mounted ||
      d != owner.document ||
      owner.canvasId != canvas ||
      d.edit != edit ||
      d.revision != revision ||
      owner.selection.length != selected.length ||
      !owner.selection.containsAll(selected)) {
    return;
  }
  Rect resolve(StudyCard c) {
    final item = result[c.id] as Map;
    final p = Offset((item['x'] as num).toDouble(), (item['y'] as num).toDouble());
    if (!p.isFinite) throw FormatException(l10n.studySelectionChanged);
    return p & c.visualBounds.size;
  }

  if (_place(d, cards, const [], frames, cards.map(resolve).toList(), Arrangement.left)) {
    _refresh(owner);
  }
}

void applyArrangement(EditingBase owner, StudyDocument d, Arrangement action) {
  if (!owner.mounted ||
      d != owner.document ||
      owner.selectionBusy ||
      !arrangeSelection(d, owner.selection, action, strokeIds: owner.detail.strokeIds)) {
    return;
  }
  _refresh(owner);
}

void _refresh(EditingBase owner) {
  owner.selectionBounds = owner.boundsOfSelection();
  if (owner.selectionReady && owner.selectionBounds != null) {
    owner.setSelectionCrop(owner.selectionBounds!, owner.rectCorners(owner.selectionBounds!));
  }
  owner.refreshSelection();
}

(String, IconData) arrangementLabel(Arrangement item) => switch (item) {
  Arrangement.left => (l10n.studyCanvasLeft, Icons.align_horizontal_left),
  Arrangement.centerX => (l10n.studyCanvasCenterX, Icons.align_horizontal_center),
  Arrangement.right => (l10n.studyCanvasRight, Icons.align_horizontal_right),
  Arrangement.top => (l10n.studyCanvasTop, Icons.align_vertical_top),
  Arrangement.centerY => (l10n.studyCanvasCenterY, Icons.align_vertical_center),
  Arrangement.bottom => (l10n.studyCanvasBottom, Icons.align_vertical_bottom),
  Arrangement.distributeX => (l10n.studyCanvasDistributeX, Icons.horizontal_distribute),
  Arrangement.distributeY => (l10n.studyCanvasDistributeY, Icons.vertical_distribute),
  Arrangement.equalWidth => (l10n.studyCanvasWidth, Icons.swap_horiz),
  Arrangement.equalHeight => (l10n.studyCanvasHeight, Icons.swap_vert),
};
