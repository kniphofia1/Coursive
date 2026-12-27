import '../../core/api.dart' show errorText;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'study_ink_cluster.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'reading_glow.dart';
import 'study_attachment.dart';
import 'study_document.dart';

mixin StudySnapshotCapture on ImportExportBase {
  @override
  Future<StudySnapshot> prepareSelectionSnapshot() async {
    // An IME can shrink the canvas after the selection was made. Restore the
    // reading viewport before measuring/rasterising it; do not move the camera.
    if (View.of(context).viewInsets.bottom > 0) {
      FocusManager.instance.primaryFocus?.unfocus();
      await SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      for (var i = 0; i < 30 && context.mounted && View.of(context).viewInsets.bottom > 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) throw FormatException(l10n.studySelectionChanged);
    }
    final single = canvasScope.edits.singleFrameCard;
    Rect? currentRegion() =>
        single == null ? canvasScope.edits.regionSelection : canvasScope.edits.singleFrameCard?.visualBounds;
    final d = document!, region = currentRegion();
    if (region == null) throw FormatException(l10n.studySelectionEmpty);
    final polygon = List<Offset>.of(single?.corners ?? canvasScope.edits.selectionPolygon);
    final zoom = d.zoom, camera = d.camera, edit = d.edit;
    final query = canvasScope.drawer.selectedQuery();
    final selectedIds = (query['objects'] as List).toSet();
    final selectedInk = Set.of(canvasScope.edits.detail.strokeIds);
    final cards = d.cards.where((card) => selectedIds.contains(card.id));
    void check() {
      if (!mounted ||
          document != d ||
          d.edit != edit ||
          d.zoom != zoom ||
          d.camera != camera ||
          currentRegion() != region ||
          !setEquals(selectedInk, canvasScope.edits.detail.strokeIds) ||
          !setEquals(selectedIds, (canvasScope.drawer.selectedQuery()['objects'] as List).toSet())) {
        throw FormatException(l10n.studySelectionChanged);
      }
    }

    final sources = await canvasScope.edits.selectionSources(query);
    check();
    try {
      // RepaintBoundary cannot reliably include native video textures. Replace
      // just the displayed video area during capture, below the ink layer.
      for (final c in cards.where((c) => !c.collapsed && (c.type == 'video' || c.type == 'lecture'))) {
        final ms = c.type == 'lecture'
            ? query['video_ms'] as int
            : ((query['object_video_ms'] as Map)[c.id] as int? ?? 0);
        final bytes = await recordingFrame(c, ms, check);
        check();
        if (!context.mounted) throw FormatException(l10n.studySelectionChanged);
        await precacheImage(MemoryImage(bytes), context);
        snapshotFrames[c.id] = bytes;
      }
      check();
      update(() => snapshotting = true);
      final bytes = await canvasScope.edits.regionImage(region, polygon: polygon);
      check();
      if (bytes.length > 3 * 1024 * 1024) {
        throw FormatException(l10n.studySnapshotTooLarge);
      }
      return StudySnapshot(bytes, {
        'bounds': [region.left, region.top, region.width, region.height],
        'polygon': polygon.map((p) => [p.dx, p.dy]).toList(),
        'sources': sources.map((a) => a.json()).toList(),
      }, query: query);
    } finally {
      snapshotFrames.clear();
      if (mounted) update(() => snapshotting = false);
    }
  }

  @override
  Future<Uint8List> recordingFrame(StudyCard c, int ms, VoidCallback check) async {
    final task = await widget.api.prepareStudyMedia(widget.apiWorkspace, {
      'object_id': c.id,
      'from_ms': ms,
      'to_ms': ms + 1,
      'frame': true,
      'transcribe': false,
    });
    final deadline = DateTime.now().add(const Duration(seconds: 150));
    try {
      while (true) {
        check();
        final current = await widget.api.studyMediaTask(widget.apiWorkspace, '${task['id']}');
        if (current['state'] == 'done') {
          final file = '${current['result']?['image_path'] ?? ''}';
          if (file.isEmpty) {
            throw FormatException(l10n.studySnapshotVideoFailed);
          }
          final bytes = await widget.api.studyImageBytes(file);
          check();
          return bytes;
        }
        if (current['state'] != 'running' || DateTime.now().isAfter(deadline)) {
          throw FormatException(l10n.studySnapshotVideoFailed);
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } finally {
      await widget.api.cancelStudyMedia(widget.apiWorkspace, '${task['id']}');
    }
  }

  @override
  Widget snapshotVideo(StudyCard card, Widget child) => Stack(
    fit: StackFit.expand,
    children: [
      child,
      if (snapshotting && snapshotFrames[card.id] != null)
        Positioned.fill(
          child: ColoredBox(
            color: Colors.black,
            child: Image.memory(snapshotFrames[card.id]!, fit: BoxFit.contain),
          ),
        ),
    ],
  );

  @override
  Widget snapshotDragHandle() {
    final drop = StudySelectionDrop();
    return Draggable<StudySelectionDrop>(
      data: drop,
      maxSimultaneousDrags: canvasScope.edits.selectionBusy || snapshotPreparing ? 0 : 1,
      onDragEnd: (_) {
        if (mounted) update(() => canvasScope.edits.draggingSnapshot = false);
      },
      onDragStarted: () {
        update(() {
          canvasScope.edits.draggingSnapshot = true;
          snapshotPreparing = true;
        });
        drop.snapshot = prepareSelectionSnapshot();
        // Catch immediately even when the user drops outside the composer.
        drop.snapshot!.then(
          (_) {
            if (mounted) {
              update(() {
                snapshotPreparing = false;
              });
            }
          },
          onError: (Object e) {
            if (mounted) {
              update(() => snapshotPreparing = false);
              toast(errorText(e), kind: ToastKind.error);
            }
          },
        );
      },
      feedback: GlassSurface(
        radius: Corners.full,
        depth: GlassDepth.float,
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.add_photo_alternate_outlined, size: 18),
            const SizedBox(width: Space.sm),
            Text(l10n.studySnapshotDrag),
          ],
        ),
      ),
      // A tap attaches it too, for those who do not drag.
      child: IconButton(
        key: const ValueKey('study-snapshot-attach'),
        style: canvasToolFeedback(context),
        tooltip: l10n.studySnapshotDrag,
        onPressed: canvasScope.edits.selectionBusy || snapshotPreparing
            ? null
            : attachSnapshot,
        icon: snapshotPreparing
            ? const ReadingOrb()
            : const Icon(Icons.add_photo_alternate_outlined, size: 16),
      ),
    );
  }

  @override
  Future<void> attachSnapshot() => canvasScope.edits.selectionJob(() async {
                update(() => snapshotPreparing = true);
                try {
                  await acceptSnapshot(StudySelectionDrop()..snapshot = prepareSelectionSnapshot());
                } finally {
                  if (mounted) update(() => snapshotPreparing = false);
                }
              });

  @override
  Future<void> acceptSnapshot(StudySelectionDrop drop, {String? threadId}) async {
    try {
      final pending = drop.snapshot;
      if (pending == null) return;
      final snapshot = await pending;
      if (!mounted) return;
      await canvasScope.drawer.startConversation(bind: false, snapshot: snapshot);
    } catch (e) {
      if (mounted) toast(errorText(e), kind: ToastKind.error);
    }
  }
}

/// No screen readback, textures or surrounding ink. Render only the selected
/// IDs, in document order. The drawer still requires explicit image consent.
Future<StudySnapshot> captureInk(StudyDocument d, InkCluster cluster) async {
  final strokes = cluster.live(d);
  final r = cluster.bounds;
  if (strokes.isEmpty || !r.isFinite || r.isEmpty) throw FormatException(l10n.studySelectionEmpty);
  final edit = d.edit;
  final scale = math.min(3.0, 2048 / r.longestSide);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..scale(scale)
    ..translate(-r.left, -r.top)
    ..clipRect(r);
  canvas.drawColor(Colors.white, BlendMode.src);
  for (final s in strokes) {
    s.recordInk(canvas);
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage((r.width * scale).ceil(), (r.height * scale).ceil());
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null || data.lengthInBytes > 3 * 1024 * 1024) {
        throw FormatException(l10n.studySnapshotTooLarge);
      }
      if (d.edit != edit || !listEquals(strokes, cluster.live(d))) {
        throw FormatException(l10n.studySelectionChanged);
      }
      final source = StudyAnchor(
        id: studyId(),
        objectId: '',
        kind: 'ink',
        region: r,
        strokeIds: strokes.map((s) => s.id).toList(),
      );
      return StudySnapshot(data.buffer.asUint8List(), {
        'bounds': [r.left, r.top, r.width, r.height],
        'sources': [source.json()],
      },query:{'local_ink_edit':edit});
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
