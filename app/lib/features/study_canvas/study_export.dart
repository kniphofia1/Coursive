import '../../widgets/ui_fabric/fabric_fallback.dart';
import 'canvas_ports.dart';
import '../../core/study_reference.dart';
import '../../core/android_bridge.dart';
import '../../core/api.dart';
import '../../core/mobile_platform.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import '../export/bundle_exporter.dart';
import '../export/canvas_scene_renderer.dart';
import '../export/export_destination.dart';
import '../export/export_menu.dart';
import '../export/export_snapshot.dart';
import '../export/markdown_exporter.dart';
import '../export/markdown_paper.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as file_path;


mixin StudySelectionExport on ImportExportBase {
  @override
  bool showExportTarget(String id) {
    final d = document;
    if (d == null || canvasScope.viewport.size.isEmpty) return false;
    if (CoursiveRef.parse(id) case final CanvasRef ref when ref.canvasId==widget.canvasId) {
      return canvasScope.evidence.followCanvasReference(ref, widget.player?.lectureId??'');
    }
    if (id.startsWith('ink/')) {
      final stroke = d.strokes.where((s) => s.id == id.substring(4) && d.visible(s.layer)).firstOrNull;
      if (stroke == null || stroke.points.isEmpty) return false;
      final bounds = d.worldStroke(stroke).bounds.inflate(32);
      final zoom = math
          .min(
            canvasScope.viewport.size.width / bounds.width,
            canvasScope.viewport.size.height / bounds.height,
          )
          .clamp(.05, 1.5)
          .toDouble();
      canvasScope.viewport.flyTo(canvasScope.viewport.size.center(Offset.zero) - bounds.center * zoom, zoom);
      return true;
    }
    final card = d.cards.where((c) => c.id == id && c.onCanvas && d.visible(c.layer)).firstOrNull;
    if (card == null) return false;
    canvasScope.viewport.visibility.revealSearchHit(d,card);
    canvasScope.edits.sourceHighlight=card.visualBounds;
    canvasScope.input.cursor.value++;
    canvasScope.edits.highlightTimer?.cancel();
    canvasScope.edits.highlightTimer=Timer(const Duration(milliseconds:1600),(){
      if(mounted&&document==d&&canvasScope.edits.sourceHighlight==card.visualBounds){
        canvasScope.edits.sourceHighlight=null;
        canvasScope.input.cursor.value++;
      }
    });
    canvasScope.drawer.showAssistantCard(card);
    return true;
  }

  @override
  Future<void> chooseExport() async {
    final choice = await showDialog<ExportChoice>(
      context: context,
      builder: (_) => ExportMenu(
        hasSelection: canvasScope.edits.selection.isNotEmpty || canvasScope.edits.detail.strokeIds.isNotEmpty,
      ),
    );
    if (mounted && choice != null) await _writeExport(choice);
  }

  @override
  Future<void> exportSelectionMarkdown() =>
      _writeExport((format: CanvasFormat.markdown, selected: true, mode: 'share', dpi: 192));

  Future<void> _writeExport(ExportChoice choice) async {
    final d = document;
    if (d == null) return;
    final cards = {...canvasScope.edits.selection};
    final ink = {...canvasScope.edits.detail.strokeIds};
    final api = widget.api;
    final canvasId = widget.canvasId;
    final title = choice.selected
        ? l10n.studySelectionNote
        : widget.title ?? widget.player?.lecture?.shortTitle ?? l10n.canvasUntitled;
    const destination = ExportDestination();
    try {
      String? saved;
      if (choice.format == CanvasFormat.bundle) {
        if (!await canvasScope.mount.flush() || document != d || !context.mounted) {
          if (mounted) toast(l10n.exportPending, kind: ToastKind.error);
          return;
        }
        final edit = d.edit;
        saved = await destination.save(context, title, choice.format, (file) async {
          if (!mounted || document != d || edit != d.edit) {
            throw StateError(l10n.exportPending);
          }
          await BundleExporter(api).write(canvasId, file, mode: choice.mode, saved: d);
        });
      } else {
        if (!await canvasScope.edits.saveText() || document != d || !mounted) return;
        final snapshot = await ExportSnapshot.capture(
          d,
          canvasId: canvasId,
          title: title,
          selection: choice.selected ? cards : null,
          ink: ink,
          asset: api.studyImageBytes,
          paper:choice.format==CanvasFormat.markdown?null:(card)=>renderPaper(context,card),
          conversation: (id) async => await api.studyConversation(canvasId, id) as Map,
        );
        if (!context.mounted || document != d) return;
        if (choice.format == CanvasFormat.markdown) {
          saved = await destination.markdown(
            context,
            title,
            (dir, stem) => const MarkdownExporter().write(snapshot, dir, stem),
          );
        } else {
          final scene = CanvasSceneRenderer(snapshot);
          saved = await destination.save(
            context,
            title,
            choice.format,
            (file) => choice.format == CanvasFormat.pdf ? scene.pdf(file) : scene.png(file, dpi: choice.dpi),
          );
        }
      }
      if (mounted && saved != null) {
        toast(l10n.exportSaved, kind: ToastKind.success);
      }
    } catch (e) {
      if (mounted) {
        toast(l10n.studyExportError(errorText(e)), kind: ToastKind.error);
      }
    }
  }

  @override
  Future<bool> saveCanvasText(
    String content, {
    required String name,
    required String mime,
    List<XTypeGroup> types = const [],
  }) async {
    if (mime.startsWith('text/markdown') || name.toLowerCase().endsWith('.md')) {
      content = portableFabricMarkdown(content);
    }
    if (MobilePlatform.embedded || defaultTargetPlatform == TargetPlatform.android) {
      final temp = await Directory.systemTemp.createTemp('coursive-export-');
      try {
        final file = await File(file_path.join(temp.path, file_path.basename(name))).writeAsString(content);
        if (MobilePlatform.embedded) {
          return await MobilePlatform.share(file.path);
        }
        return await AndroidBridge.saveAs(file.path, name: name, mime: mime);
      } finally {
        await temp.delete(recursive: true);
      }
    }
    final destination = await getSaveLocation(suggestedName: name, acceptedTypeGroups: types);
    if (destination == null || !mounted) return false;
    await File(destination.path).writeAsString(content);
    return true;
  }
}
