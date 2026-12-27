import 'anchor_graph.dart';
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
import 'study_shape.dart';
import 'ink_review_request.dart';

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

  @override
  Future<void> setSelectionWidth() async {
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

  Future<Uint8List> _paintRegion(Rect region, List<Offset> polygon,{double edge=1600}) async {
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
      final scale = math.min(ratio, edge / math.max(screen.width, screen.height));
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
    checkSelectionEdit(d, edit, added: 0);
    if (sources.isEmpty) throw FormatException(l10n.studySelectionEmpty);
    if (linkStart == null) {
      linkStart = sources;
      toast(l10n.studyLinkPending);
      return;
    }
    bool exists(StudyAnchor a) => a.kind == 'ink'
        ? a.strokeIds.every((id) => d.strokes.any((s) => s.id == id))
        : d.cards.any((c) => c.id == a.objectId);
    if (!linkStart!.every(exists)) {
      throw FormatException(l10n.studySelectionChanged);
    }
    final links=<StudyConnection>[];
    for(final left in linkStart!){
      for(final right in sources){
        Locator local(StudyAnchor a){
          final point=Locator.legacy(a);
          final s=d.strokeById(point.card);
          final layer=d.cardById(point.card)?.layer??s?.layer;
          if(layer==null||!d.editable(layer)||point.strokeIds.any((id)=>!d.editable(d.strokeById(id)?.layer??'')))throw FormatException(l10n.studyLocked);
          return Locator.read({...point.json(),'canvas_id':''})!;
        }
        final from=local(left),to=local(right);
        if(from.card==to.card)continue;
        final id=studyId();
        links.add(StudyConnection(id,from.card,to.card,l10n.studyLinkTitle,
          anchorLink:AnchorLink(id,from,to,AnchorRelation.compare,l10n.studyLinkTitle)));
      }
    }
    if(links.isEmpty||links.length+d.connections.length>4000)throw FormatException(l10n.studySelectionEmpty);
    d.checkpoint();
    d.connections.addAll(links);
    d.changed();
    linkStart=null;
    await canvasScope.mount.flush();
  }

  @override
  Future<void> rotateSelected() async {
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

  @override
  Future<void> levelInk() async {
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

  @override
  Future<void> copyInk() async {
    final d = document!;
    final ink = detail.strokeIds.map(d.strokeById).whereType<StudyStroke>().where(d.strokeVisible).map(d.worldStroke).toList();
    if (ink.isEmpty) throw FormatException(l10n.studySelectionEmpty);
    final bounds = ink.map((s) => s.bounds).reduce((a, b) => a.expandToInclude(b)).inflate(8);
    final panel = canvasScope.drawer.panelKey.currentState;
    if (panel == null) throw FormatException(l10n.studySelectionChanged);
    await panel.fairCopySelection(InkCluster(ink.map((s) => s.id).toSet(), bounds, ink.last.bounds.center));
  }

  @override
  Future<void> editSelectedShape() async {
    final d = document!, edit = d.edit;
    final ink = d.strokes.where((s) => detail.strokeIds.contains(s.id)).map(d.worldStroke).toList();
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
    final chunks = StudyDocument.chunks(d.storeStroke(replacement));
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
  Future<void> beautifyInk({StudyCard? card, bool visible = false}) async {
    final d = document!, r = d.review;
    if (r.busy || r.preview != null) return;
    final viewport = canvasScope.viewport.visibleWorld;
    final area = regionSelection;
    final selected = detail.strokeIds;
    final source = d.strokes.where((s) {
      if (s.marker || !d.editable(s.layer) || !isLiveInk(d, s)) return false;
      if (card != null) {
        return s.anchor == (card.pdfColumn.isEmpty ? card.id : card.pdfColumn) &&
            (s.page == 0 || s.page == card.page);
      }
      if (!visible && selected.isNotEmpty) return selected.contains(s.id);
      return (visible ? viewport : area ?? viewport).overlaps(d.worldStroke(s).bounds);
    }).toList();
    final existing = source.map((s) => r.owner(s.id)).nonNulls.toSet();
    if (!visible && card == null && selected.isNotEmpty && existing.isNotEmpty) {
      editInkGroups(existing.toList());
      return;
    }
    source.removeWhere((s) => r.owner(s.id) != null);
    if (source.isEmpty) {
      toast(l10n.inkBeautyEmpty);
      return;
    }
    if (source.length > 1500) {
      toast(l10n.inkBeautyLimit);
      return;
    }
    final request = InkReviewRequest(source, source.map(d.worldStroke).toList());
    final online = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.inkBeauty),
        content: Text(l10n.inkBeautyConsent),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l10n.commonCancel)),
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.inkBeautyLocal)),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.studyRecognizeStart)),
        ],
      ),
    );
    if (!mounted || document != d || online == null) return;
    r.snapshot = request.sources;
    final api = widget.api;
    String? run;
    bool stopped = false;
    bool active() => !stopped && mounted && document == d && identical(r.snapshot, request.sources);
    void cancel() {
      if (stopped) return;
      stopped = true;
      if (run != null) unawaited(api.cancelCanvasRun(run).catchError((_) => null));
    }

    r.busy = true;
    r.cancel = cancel;
    d.refreshReview();
    try {
      List<InkBeautifyGroup> groups;
      if (!online) {
        groups = request.local();
      } else {
        final bounds = request.bounds;
        final region = bounds.inflate(math.max(120, bounds.longestSide * .4)).intersect(viewport);
        if (region.isEmpty) throw FormatException(l10n.studyCaptureOutside);
        final hints = d.cards
            .where((c) => c.onCanvas && d.visible(c.layer) && !c.collapsed && c.visualBounds.overlaps(region))
            .take(6)
            .map((c) => '${c.title} ${String.fromCharCodes(c.text.runes.take(110))}')
            .join('\n');
        if (!await canvasScope.mount.flush() || !active()) throw FormatException(l10n.studySelectionChanged);
        final requestRevision = d.revision;
        final requestEdit = d.edit;
        final crop = await _inkRaster(request.projected, bounds, beautify: true);
        if (!active()) return;
        Uint8List? surroundings;
        update(() => canvasScope.viewport.visibility.capture = region);
        try {
          for (final size in [1600.0, 1080.0, 720.0, 480.0]) {
            if (!active()) return;
            surroundings = await _paintRegion(region, const [], edge: size);
            if (surroundings.length <= 450000) break;
          }
        } finally {
          if (mounted) update(() => canvasScope.viewport.visibility.capture = null);
        }
        if (!active()) return;
        if (surroundings == null || surroundings.length > 450000) {
          throw FormatException(l10n.studySelectionImageLimit);
        }
        if (d.edit != requestEdit ||
            d.revision != requestRevision ||
            source.any((s) => d.strokeById(s.id) != s || !d.strokeVisible(s))) {
          throw FormatException(l10n.studySelectionChanged);
        }
        final out = await api.startCanvasRun({
          ...widget.agentWorkspace,
          'task': 'ink_beautify',
          'question': l10n.inkBeauty,
          'selection': {
            'revision': requestRevision,
            'objects': <String>[],
            'include_video': false,
            'selection': {'stroke_ids': source.map((s) => s.id).toList()},
          },
          'ink': request.metadata(),
          'keywords': String.fromCharCodes(hints.runes.take(480)),
          'allow_images': true,
          'visuals': [
            {'source_id': 'selected-ink', 'mime_type': 'image/png', 'data': base64Encode(crop)},
            {'source_id': 'ink-context', 'mime_type': 'image/png', 'data': base64Encode(surroundings)},
          ],
        });
        run = out['id'] as String;
        if (!active()) {
          await api.cancelCanvasRun(run);
          return;
        }
        while (true) {
          final result = await api.canvasRun(run);
          if (!active()) return;
          if (result['state'] == 'done') {
            groups = request.parse(result['blocks'] as List);
            break;
          }
          if (result['state'] == 'cancelled' || result['state'] == 'error') {
            throw FormatException(result['error'] as String? ?? l10n.studyRecognizeFailed);
          }
          await Future<void>.delayed(const Duration(milliseconds: 700));
          if (!active()) return;
        }
      }
      if (!active()) return;
      if (groups.isEmpty) throw FormatException(l10n.inkBeautyEmpty);
      if (source.any((s) => d.strokeById(s.id) != s || r.owner(s.id) != null)) {
        throw FormatException(l10n.studySelectionChanged);
      }
      r.preview = groups;
      r.busy = false;
      r.cancel = null;
      r.snapshot = {
        for (final g in groups)
          for (final id in g.sourceStrokeIds) id: request.sources[id]!,
      };
      d.refreshReview();
    } catch (error) {
      if (active()) {
        cancel();
        r.reset();
        d.refreshReview();
        toast(
          error is FormatException && error.message.isNotEmpty ? error.message : l10n.studyRecognizeFailed,
          kind: ToastKind.error,
        );
      }
    }
  }

  @override
  void editInkGroups(List<InkBeautifyGroup> groups) {
    final d = document!, r = d.review;
    if (r.busy || r.preview != null || groups.isEmpty || groups.any((g) => !d.editable(g.layerId))) return;
    r.snapshot = {
      for (final g in groups)
        for (final id in g.sourceStrokeIds) id: d.strokeById(id)!,
    };
    r.preview = groups.map((g) => g.copy(original: false)).toList();
    d.refreshReview();
  }

  Future<Uint8List> _inkRaster(List<StudyStroke> ink, Rect bounds, {bool beautify = false}) async {
    Uint8List? bytes;
    for (final edge in [if (beautify) 1600.0, 1000.0, 720.0, 480.0]) {
      final scale = math.min(beautify ? 3.0 : 1.0, edge / math.max(bounds.width, bounds.height));
      final recorder = ui.PictureRecorder();
      // A dedicated ink raster includes no unselected page or handwriting.
      final c = Canvas(recorder);
      c.drawColor(Colors.white, BlendMode.src);
      c.scale(scale);
      c.translate(-bounds.left, -bounds.top);
      for (final stroke in ink) {
        paintInk(
          c,
          stroke.points,
          beautify && Color(stroke.color).computeLuminance() < .86 ? stroke.color : 0xff111111,
          stroke.width,
          stroke.tool,
          brush: stroke.brush,
        );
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
    return bytes;
  }

  @override
  Future<void> recognizeSelectedInk() async {
    final d = document!, edit = d.edit;
    final ink = d.strokes.where((s) => detail.strokeIds.contains(s.id) && d.strokeVisible(s)).map(d.worldStroke).toList();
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
    final bytes=await _inkRaster(ink,bounds);
    checkSelectionEdit(d, edit);
    if (!context.mounted) return;
    final result = await showDialog<String>(
      barrierDismissible: false,
      context: context,
      builder: (_) => _InkRecognitionDialog(
        api: widget.api,
        request: {
          ...widget.agentWorkspace,
          'question': l10n.studyRecognizePrompt,
          'selection': query,
          'allow_images': true,
          'visuals': [
            {'source_id': 'selected-ink', 'mime_type': 'image/png', 'data': base64Encode(bytes)},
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
