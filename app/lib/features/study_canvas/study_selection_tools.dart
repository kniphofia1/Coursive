import 'canvas_config.dart';
import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'study_agent_ui.dart';
import 'study_document.dart';
import 'study_ink_alignment.dart';
import 'study_ink_cluster.dart';
import 'study_interaction_widgets.dart';
import 'study_shape.dart';
import 'study_transform.dart';

mixin StudySelectionTools on EditingBase {
  String _kindLabel(StudySelectionKind kind) => switch (kind) {
    StudySelectionKind.ink => l10n.studySelectInk,
    StudySelectionKind.text => l10n.studySelectText,
    StudySelectionKind.document => l10n.studySelectDocument,
    StudySelectionKind.video => l10n.studySelectVideo,
    StudySelectionKind.other => l10n.studySelectOther,
  };

  @override
  Future<void> editSelectionFilters() async {
    final chosen = Set.of(selectionKinds);
    final applied = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(l10n.studySelectionFilters),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final kind in StudySelectionKind.values)
                CheckboxListTile(
                  title: Text(_kindLabel(kind)),
                  value: chosen.contains(kind),
                  onChanged: (value) => update(() {
                    value == true ? chosen.add(kind) : chosen.remove(kind);
                  }),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.commonSave)),
          ],
        ),
      ),
    );
    if (!mounted || applied != true) return;
    update(() {
      selectionKinds
        ..clear()
        ..addAll(chosen);
      selection.clear();
      detail.clear();
      selectionReady = false;
      selectionBounds = regionSelection = null;
      canvasScope.input.cursor.value++;
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('study.selection.kinds', chosen.map((k) => k.name).toList());
  }

  @override
  bool get canDuplicateSelection =>
      detail.strokeIds.isNotEmpty || document!.cardsById(selection).any((c) => c.duplicable);

  Future<void> _setSelectionWidth() async {
    final w = await showDialog<double>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.studySelectionWidth),
        children: [
          for (final width in [1.0, 2.0, 3.0, 5.0, 8.0, 12.0])
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, width), child: Text('${width.toInt()}')),
        ],
      ),
    );
    if (!mounted || w == null || selectionBounds == null) return;
    final r = selectionBounds!;
    styleInk(r, width: w);
  }

  @override
  /// Editing actions for a selection, behind the bar's 「…」.
  Widget selectionActions({StudyCard? directCard}) {
    final content = selection.isNotEmpty || detail.strokeIds.isNotEmpty;
    final ink = detail.strokeIds.isNotEmpty;
    return PopupMenuButton<String>(
      key: ValueKey(directCard == null ? 'study-selection-actions' : 'study-card-selection-more'),
      tooltip: l10n.studySelectionMore,
      style: actionBarButtonStyle(context),
      enabled: !selectionBusy,
      icon: Icon(selectionBusy ? Icons.hourglass_top : Icons.more_horiz, size: 17),
      itemBuilder: (_) => [
        if (content) PopupMenuItem(value: 'export-md', child: Text(l10n.studyExportSelectedMarkdown)),
        if (directCard == null) ...[
          if (ink && !widget.standalone) PopupMenuItem(value: 'excerpt', child: Text(l10n.studyExcerpt)),
          if (content && linkStart == null) PopupMenuItem(value: 'relate', child: Text(l10n.studyRelate)),
          if (ink) PopupMenuItem(value: 'fair-copy', child: Text(l10n.inkFairCopy)),
          if (ink) PopupMenuItem(value: 'level', child: Text(l10n.inkLevel)),
          if (ink) PopupMenuItem(value: 'width', child: Text(l10n.studySelectionWidth)),
          PopupMenuItem(
            value: 'duplicate',
            enabled: canDuplicateSelection,
            child: Text(l10n.studyDuplicateCard),
          ),
          const PopupMenuDivider(),
          PopupMenuItem(value: 'rotate', child: Text(l10n.studyRotateSelection)),
          PopupMenuItem(
            value: 'upright',
            enabled: selection.length == 1,
            child: Text(l10n.studyRestoreUpright),
          ),
          PopupMenuItem(value: 'shape', enabled: ink, child: Text(l10n.studyEditShape)),
          if (linkStart != null) PopupMenuItem(value: 'cancel-link', child: Text(l10n.studyLinkCancel)),
          PopupMenuItem(value: 'filters', child: Text(l10n.studySelectionFilters)),
          const PopupMenuDivider(),
          PopupMenuItem(value: 'delete', enabled: content, child: Text(l10n.commonDelete)),
        ],
        PopupMenuItem(value: 'clear', child: Text(l10n.studySelectionClear)),
      ],
      onSelected: (value) {
        switch (value) {
          case 'export-md':
            selectionJob(canvasScope.transfer.exportSelectionMarkdown);
          case 'duplicate':
            duplicateSelection();
          case 'rotate':
            selectionJob(_rotateSelected);
          case 'upright':
            final d = document!;
            final card = d.cards.where((c) => selection.contains(c.id)).single;
            final session = StudyTransformSession(d, Set.of(selection), {}, pivot: card.rect.center);
            session.preview(angle: -StudyCardTransform(card).angle);
            session.commit();
            canvasScope.scene.invalidateScene();
            update(() {});
          case 'shape':
            selectionJob(_editSelectedShape);
          case 'excerpt':
            unawaited(captureRegionCard());
          case 'relate':
            selectionJob(linkSelection);
          case 'fair-copy':
            selectionJob(_copyInk);
          case 'level':
            selectionJob(_levelInk);
          case 'width':
            unawaited(_setSelectionWidth());
          case 'cancel-link':
            update(() {
              linkStart = null;
              linkStartBounds = null;
            });
          case 'filters':
            editSelectionFilters();
          case 'delete':
            deleteSelection();
          case 'clear':
            clearSelection();
        }
      },
    );
  }

  @override
  Future<void> selectionJob(Future<void> Function() work) async {
    if (selectionBusy || document == null) return;
    update(() => selectionBusy = true);
    try {
      await work();
    } catch (e) {
      if (mounted) toast(l10n.studySelectionError('$e'), kind: ToastKind.error);
    } finally {
      if (mounted) update(() => selectionBusy = false);
    }
  }

  @override
  void checkSelectionEdit(StudyDocument d, int edit, {int added = 1}) {
    if (!mounted || document != d || d.edit != edit) {
      throw FormatException(l10n.studySelectionChanged);
    }
    if (!d.editable(d.activeLayer)) throw FormatException(l10n.studyLocked);
    if (!d.canAddObjects(added)) throw FormatException(l10n.studyCardLimit);
  }

  @override
  Future<List<StudyAnchor>> selectionSources(Map<String, dynamic> query) async {
    if (!await canvasScope.mount.flush()) throw FormatException(l10n.studySelectionChanged);
    if (!mounted) return [];
    query['revision'] = document!.revision;
    final context = await widget.api.studyContext(widget.apiWorkspace, query);
    return [for (final s in context['sources'] as List? ?? []) StudyAnchor.fromJson(s['anchor'] as Map)];
  }

  @override
  Future<Uint8List> regionImage(Rect region, {List<Offset> polygon = const []}) async {
    update(() => canvasScope.viewport.visibility.capture = region);
    try {
      return await _paintRegion(region, polygon);
    } finally {
      if (mounted) update(() => canvasScope.viewport.visibility.capture = null);
    }
  }

  Future<Uint8List> _paintRegion(Rect region, List<Offset> polygon) async {
    final d = document!;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) throw FormatException(l10n.studySelectionChanged);
    final boundary = canvasScope.scene.capture.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) throw FormatException(l10n.studyCaptureOutside);
    final screen = Rect.fromLTWH(
      region.left * d.zoom + d.camera.dx,
      region.top * d.zoom + d.camera.dy,
      region.width * d.zoom,
      region.height * d.zoom,
    );
    if (screen.width < 2 ||
        screen.height < 2 ||
        !(Offset.zero & boundary.size).inflate(.5).contains(screen.topLeft) ||
        !(Offset.zero & boundary.size).inflate(.5).contains(screen.bottomRight)) {
      throw FormatException(l10n.studyCaptureOutside);
    }
    final ratio = selectionRasterRatio(boundary.size);
    final full = await boundary.toImage(pixelRatio: ratio);
    try {
      final scale = math.min(ratio, 1600 / math.max(screen.width, screen.height));
      final size = Size((screen.width * scale).roundToDouble(), (screen.height * scale).roundToDouble());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      if (polygon.length >= 3) {
        canvas.clipPath(
          Path()..addPolygon(
            polygon
                .map(
                  (p) => Offset(
                    (p.dx - region.left) / region.width * size.width,
                    (p.dy - region.top) / region.height * size.height,
                  ),
                )
                .toList(),
            true,
          ),
        );
      }
      canvas.drawImageRect(
        full,
        Rect.fromLTWH(screen.left * ratio, screen.top * ratio, screen.width * ratio, screen.height * ratio),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.medium,
      );
      final picture = recorder.endRecording();
      final cropped = await picture.toImage(size.width.toInt(), size.height.toInt());
      try {
        return (await cropped.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      } finally {
        cropped.dispose();
        picture.dispose();
      }
    } finally {
      full.dispose();
    }
  }

  @override
  Future<void> captureRegionCard() => selectionJob(() async {
    final d = document!, edit = d.edit, region = regionSelection;
    if (region == null) throw FormatException(l10n.studySelectionEmpty);
    final query = canvasScope.drawer.selectedQuery();
    final bytes = await regionImage(region);
    checkSelectionEdit(d, edit);
    final sources = await selectionSources(query);
    checkSelectionEdit(d, edit);
    final imported = await widget.api.importStudyAsset(
      widget.canvasId,
      'selection-${studyId()}.png',
      Stream.value(bytes),
      bytes.length,
    );
    checkSelectionEdit(d, edit);
    final card = StudyCard.fromJson((imported['objects'] as List).single as Map);
    card
      ..layer = d.activeLayer
      ..title = l10n.studyCaptureCard
      ..sources = sources;
    card.rect = canvasScope.drawer.freeSpot(card.rect.size);
    d.checkpoint();
    d.cards.add(card);
    d.changed();
    update(() {
      captureLasso = false;
      selectionReady = false;
      canvasScope.tools.activeTool = StudyTool.select;
      selection
        ..clear()
        ..add(card.id);
    });
    await canvasScope.evidence.focusSource(StudyAnchor(id: studyId(), objectId: card.id, kind: 'image'));
    if (mounted) await canvasScope.mount.flush();
  });

  @override
  Future<void> linkSelection() async {
    final d = document!, edit = d.edit, bounds = regionSelection;
    if (bounds == null) throw FormatException(l10n.studySelectionEmpty);
    final sources = await selectionSources(canvasScope.drawer.selectedQuery());
    checkSelectionEdit(d, edit, added: 2);
    if (sources.isEmpty) throw FormatException(l10n.studySelectionEmpty);
    if (linkStart == null) {
      linkStart = sources;
      linkStartBounds = bounds;
      toast(l10n.studyLinkPending);
      return;
    }
    bool exists(StudyAnchor a) => a.kind == 'ink'
        ? a.strokeIds.every((id) => d.strokes.any((s) => s.id == id))
        : d.cards.any((c) => c.id == a.objectId);
    if (!linkStart!.every(exists)) {
      throw FormatException(l10n.studySelectionChanged);
    }
    StudyCard endpoint(Rect at, List<StudyAnchor> targets) => StudyCard(
      id: studyId(),
      type: 'knowledge',
      layer: d.activeLayer,
      rect: Rect.fromLTWH(at.right + 24, at.top, 280, 180),
      title: l10n.studyLinkTitle,
      blocks: [StudyBlock(type: 'paragraph', text: l10n.studyLinkDescription)],
      sources: targets,
    );
    final a = endpoint(linkStartBounds!, sources), b = endpoint(bounds, linkStart!);
    d.checkpoint();
    d.cards.addAll([a, b]);
    d.connections.add(StudyConnection(studyId(), a.id, b.id, l10n.studyLinkTitle));
    d.changed();
    linkStart = null;
    linkStartBounds = null;
    await canvasScope.mount.flush();
  }

  Future<void> _rotateSelected() async {
    final d = document!;
    if (!d.canRotateSelection(selection, detail.strokeIds)) {
      throw FormatException(l10n.studyRotateUnsupported);
    }
    final bounds = boundsOfSelection();
    if (bounds == null) return;
    d.rotateSelection(Set.of(selection), Set.of(detail.strokeIds), bounds.center);
    update(() {
      selectionPolygon = [];
      selectionBounds = regionSelection = boundsOfSelection();
      detail.region = regionSelection;
      detail.objectId = null;
      canvasScope.input.cursor.value++;
    });
    await canvasScope.mount.flush();
  }

  Future<void> _levelInk() async {
    final d = document!, edit = d.edit;
    final aligned = alignedInk(d, detail.strokeIds);
    if (aligned == null) throw FormatException(l10n.inkLevelSkip);
    if (!await previewAlignment(context, aligned) || !mounted) return;
    checkSelectionEdit(d, edit, added: 0);
    if (!setEquals(detail.strokeIds, aligned.map((s) => s.id).toSet())) return;
    applyAlignedInk(d, aligned);
    update(() {
      selectionPolygon = [];
      selectionBounds = regionSelection = boundsOfSelection();
      detail.region = regionSelection;
      canvasScope.input.cursor.value++;
    });
    await canvasScope.mount.flush();
  }

  Future<void> _copyInk() async {
    final d = document!;
    final ink = detail.strokeIds.map(d.strokeById).whereType<StudyStroke>().where(d.strokeVisible).toList();
    if (ink.isEmpty) throw FormatException(l10n.studySelectionEmpty);
    final bounds = ink.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)).inflate(8);
    final panel = canvasScope.drawer.panelKey.currentState;
    if (panel == null) throw FormatException(l10n.studySelectionChanged);
    await panel.fairCopySelection(InkCluster(ink.map((s) => s.id).toSet(), bounds, ink.last.bounds.center));
  }

  Future<void> _editSelectedShape() async {
    final d = document!, edit = d.edit;
    final ink = d.strokes.where((s) => detail.strokeIds.contains(s.id)).toList();
    if (ink.isEmpty ||
        ink.map((s) => s.gesture).toSet().length != 1 ||
        ink.any((s) => !d.editable(s.layer))) {
      throw FormatException(l10n.studyShapeUnavailable);
    }
    if (d.strokes
        .where((s) => s.gesture == ink.first.gesture)
        .any((s) => !d.editable(s.layer) || !detail.strokeIds.contains(s.id))) {
      throw FormatException(l10n.studyShapeUnavailable);
    }
    final points = <Offset>[];
    for (final s in ink) {
      for (final p in s.points) {
        if (points.isEmpty || points.last != p.p) points.add(p.p);
      }
    }
    if (points.length == 2) points.insert(1, (points.first + points.last) / 2);
    final shape = recognizeStudyShape(points, zoom: d.zoom);
    if (shape == null) throw FormatException(l10n.studyShapeUnavailable);
    final changed = await showDialog<List<Offset>>(
      context: context,
      builder: (_) => _ShapeAnchorDialog(shape: shape),
    );
    if (!mounted || changed == null) return;
    checkSelectionEdit(d, edit, added: 0);
    final original = ink.first;
    final replacement = StudyStroke(
      id: original.gesture,
      layer: original.layer,
      gesture: original.gesture,
      anchor: original.anchor,
      page: original.page,
      tool: original.tool,
      brush: original.brush,
      width: original.width,
      color: original.color,
      points: [for (final p in changed) InkPoint(p, original.points.first.pressure)],
    );
    d.checkpoint();
    d.strokes.removeWhere((s) => s.gesture == original.gesture);
    final chunks = StudyDocument.chunks(replacement);
    d.strokes.addAll(chunks);
    d.changed();
    update(() {
      detail.strokeIds
        ..clear()
        ..addAll(chunks.map((s) => s.id));
      selectionPolygon = [];
      selectionBounds = regionSelection = boundsOfSelection();
      canvasScope.input.cursor.value++;
    });
    await canvasScope.mount.flush();
  }

  @override
  Future<void> recognizeSelectedInk() async {
    final d = document!, edit = d.edit;
    final ink = d.strokes.where((s) => detail.strokeIds.contains(s.id) && d.strokeVisible(s)).toList();
    if (ink.isEmpty) throw FormatException(l10n.studySelectionEmpty);
    final query = <String, dynamic>{
      'objects': <String>[],
      'include_video': false,
      'selection': {'stroke_ids': ink.map((s) => s.id).toList()},
    };
    final consent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.studyRecognizeInk),
        content: Text(l10n.studyRecognizeConsent),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.studyRecognizeStart)),
        ],
      ),
    );
    if (!mounted || consent != true) return;
    checkSelectionEdit(d, edit);
    final sources = await selectionSources(query);
    checkSelectionEdit(d, edit);
    final bounds = ink.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)).inflate(8);
    Uint8List? bytes;
    for (final edge in [1000.0, 720.0, 480.0]) {
      final scale = math.min(1.0, edge / math.max(bounds.width, bounds.height));
      final recorder = ui.PictureRecorder();
      // A dedicated ink raster includes no unselected page or handwriting.
      final c = Canvas(recorder);
      c.drawColor(Colors.white, BlendMode.src);
      c.scale(scale);
      c.translate(-bounds.left, -bounds.top);
      for (final stroke in ink) {
        paintInk(c, stroke.points, 0xff111111, stroke.width, stroke.tool, brush: stroke.brush);
      }
      final picture = recorder.endRecording();
      final image = await picture.toImage(
        math.max(1, (bounds.width * scale).ceil()),
        math.max(1, (bounds.height * scale).ceil()),
      );
      try {
        bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      } finally {
        image.dispose();
        picture.dispose();
      }
      if (bytes.length <= 450000) break;
    }
    if (bytes == null || bytes.length > 450000) {
      throw FormatException(l10n.studySelectionImageLimit);
    }
    checkSelectionEdit(d, edit);
    if (!context.mounted) return;
    final result = await showDialog<String>(
      barrierDismissible: false,
      context: context,
      builder: (_) => _InkRecognitionDialog(
        api: widget.api,
        request: {
          'lecture_id': widget.ctl.lectureId,
          'question': l10n.studyRecognizePrompt,
          'selection': query,
          'allow_images': true,
          'visuals': [
            {'source_id': 'selected-ink', 'mime_type': 'image/png', 'data': base64Encode(bytes!)},
          ],
        },
      ),
    );
    if (!mounted || result == null || result.trim().isEmpty) return;
    checkSelectionEdit(d, edit);
    d.checkpoint();
    d.cards.add(
      StudyCard(
        id: studyId(),
        type: 'text',
        layer: d.activeLayer,
        rect: canvasScope.drawer.freeSpot(const Size(480, 320)),
        title: l10n.studyRecognizeInk,
        text: result,
        sources: sources,
      ),
    );
    d.changed();
    await canvasScope.mount.flush();
  }
}

class _InkRecognitionDialog extends StatefulWidget {
  const _InkRecognitionDialog({required this.api, required this.request});
  final Api api;
  final Map<String, dynamic> request;
  @override
  State<_InkRecognitionDialog> createState() => _InkRecognitionDialogState();
}

class _InkRecognitionDialogState extends State<_InkRecognitionDialog> {
  final text = TextEditingController();
  String? run, error;
  bool busy = true, stopped = false, finished = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final out = await widget.api.startCanvasRun(widget.request);
      run = '${out['id']}';
      if (!mounted || stopped) {
        await widget.api.cancelCanvasRun(run!);
        return;
      }
      await _poll();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          busy = false;
        });
      }
    }
  }

  Future<void> _poll() async {
    try {
      final out = await widget.api.canvasRun(run!);
      if (!mounted || stopped) return;
      if (out['state'] == 'done') {
        finished = true;
        setState(() {
          text.text = '${out['answer'] ?? ''}';
          busy = false;
        });
      } else if (out['state'] == 'error' || out['state'] == 'cancelled') {
        finished = true;
        setState(() {
          error = '${out['error'] ?? l10n.studyRecognizeFailed}';
          busy = false;
        });
      } else {
        timer = Timer(const Duration(milliseconds: 700), _poll);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = '$e';
          busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    stopped = true;
    timer?.cancel();
    if (!finished && run != null) {
      unawaited(widget.api.cancelCanvasRun(run!).catchError((_) => null));
    }
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(busy ? l10n.studyRecognizeWorking : l10n.studyRecognizeReview),
    content: SizedBox(
      width: 520,
      child: busy
          ? const LinearProgressIndicator()
          : error != null
          ? Text(error!)
          : TextField(controller: text, minLines: 5, maxLines: 12, maxLength: 200000),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
      FilledButton(
        onPressed: busy || error != null ? null : () => Navigator.pop(context, text.text),
        child: Text(l10n.studyRecognizeInsert),
      ),
    ],
  );
}

class _ShapeAnchorDialog extends StatefulWidget {
  const _ShapeAnchorDialog({required this.shape});
  final StudyShape shape;
  @override
  State<_ShapeAnchorDialog> createState() => _ShapeAnchorDialogState();
}

class _ShapeAnchorDialogState extends State<_ShapeAnchorDialog> {
  late List<Offset> points = List.of(widget.shape.points);
  late final Rect bounds = points
      .map((p) => Rect.fromCircle(center: p, radius: 1))
      .reduce((a, b) => a.expandToInclude(b))
      .inflate(35);
  int? drag;
  List<Offset>? baseline;
  bool get ellipse => const {'circle', 'ellipse'}.contains(widget.shape.kind);
  List<Offset> get anchors {
    if (ellipse) {
      final b = points.map((p) => Rect.fromPoints(p, p)).reduce((a, b) => a.expandToInclude(b));
      return [b.topLeft, b.bottomRight];
    }
    return points.toSet().toList();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.studyEditShape),
    content: SizedBox(
      width: 560,
      height: 360,
      child: Column(
        children: [
          Text(l10n.studyShapeDragHint),
          Expanded(
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                final scale = math.min(
                  constraints.maxWidth / bounds.width,
                  constraints.maxHeight / bounds.height,
                );
                final offset =
                    Offset(
                      (constraints.maxWidth - bounds.width * scale) / 2,
                      (constraints.maxHeight - bounds.height * scale) / 2,
                    ) -
                    bounds.topLeft * scale;
                Offset world(Offset p) => (p - offset) / scale;
                return GestureDetector(
                  key: const ValueKey('study-shape-editor'),
                  onPanStart: (e) {
                    final p = world(e.localPosition), list = anchors;
                    final nearby = [
                      for (var i = 0; i < list.length; i++)
                        if ((list[i] - p).distance * scale < 24) i,
                    ];
                    drag = nearby.firstOrNull;
                    baseline = List.of(points);
                  },
                  onPanUpdate: (e) {
                    if (drag == null) return;
                    final old = anchors[drag!];
                    var target = world(e.localPosition);
                    for (final p in anchors) {
                      if (p == old) continue;
                      if ((p.dx - target.dx).abs() * scale < 6) {
                        target = Offset(p.dx, target.dy);
                      }
                      if ((p.dy - target.dy).abs() * scale < 6) {
                        target = Offset(target.dx, p.dy);
                      }
                    }
                    if (!ellipse && anchors.any((p) => p != old && (p - target).distance * scale < 4)) {
                      return;
                    }
                    setState(() {
                      if (ellipse) {
                        final box = Rect.fromPoints(anchors.first, anchors.last);
                        final next = Rect.fromPoints(anchors[1 - drag!], target);
                        if (next.width < 4 / scale || next.height < 4 / scale) {
                          return;
                        }
                        points = [
                          for (final p in points)
                            Offset(
                              next.left + (p.dx - box.left) * next.width / box.width,
                              next.top + (p.dy - box.top) * next.height / box.height,
                            ),
                        ];
                      } else {
                        points = [for (final p in points) p == old ? target : p];
                      }
                    });
                  },
                  onPanEnd: (_) {
                    drag = null;
                    baseline = null;
                  },
                  onPanCancel: () {
                    if (baseline != null) setState(() => points = baseline!);
                    drag = null;
                    baseline = null;
                  },
                  child: CustomPaint(
                    size: constraints.biggest,
                    painter: _ShapeAnchorPainter(points, anchors, offset, scale),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
      FilledButton(onPressed: () => Navigator.pop(context, points), child: Text(l10n.commonSave)),
    ],
  );
}

class _ShapeAnchorPainter extends CustomPainter {
  _ShapeAnchorPainter(this.points, this.anchors, this.offset, this.scale);
  final List<Offset> points, anchors;
  final Offset offset;
  final double scale;
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xff42639a)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = Path()..moveTo((points.first * scale + offset).dx, (points.first * scale + offset).dy);
    for (final p in points.skip(1)) {
      final v = p * scale + offset;
      path.lineTo(v.dx, v.dy);
    }
    canvas.drawPath(path, line);
    for (final p in anchors) {
      final v = p * scale + offset;
      final guide = Paint()
        ..color = const Color(0x3342639a)
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 10) {
        canvas.drawLine(Offset(x, v.dy), Offset(math.min(size.width, x + 4), v.dy), guide);
      }
      for (var y = 0.0; y < size.height; y += 10) {
        canvas.drawLine(Offset(v.dx, y), Offset(v.dx, math.min(size.height, y + 4)), guide);
      }
      canvas.drawCircle(v, 7, Paint()..color = const Color(0xff42639a));
    }
  }

  @override
  bool shouldRepaint(_ShapeAnchorPainter old) => true;
}
