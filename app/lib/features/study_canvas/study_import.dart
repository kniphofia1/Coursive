import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as file_path;

import '../../core/android_bridge.dart';
import '../../core/api.dart';
import '../../core/models.dart' hide Source;
import '../../core/open_path.dart' show libraryOriginal, openStudyOriginal, revealPath;
import '../../core/platform_drop_target.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import 'model/study_document.dart';
import 'scope/canvas_config.dart';
import 'scope/canvas_ports.dart';
import 'scope/study_snapshot_capture.dart';
import 'selection/canvas_graph_actions.dart';
import 'selection/study_link_import.dart';
import 'study_export.dart';

class ImportExportService extends ImportExportBase with StudySelectionExport, CanvasLinkImport, StudySnapshotCapture {
  ImportExportService(super.canvasScope);
  @override
  bool snapshotting = false, snapshotPreparing = false;
  @override
  final snapshotFrames = <String, Uint8List>{};

  @override
  /// Where a dragged shelf item would land, in canvas pixels.
  final dropHint = ValueNotifier<Rect?>(null);
  @override
  final importProgress = <String, ValueNotifier<double?>>{};

  @override
  Future<void> import({
    String? courseware,
    bool wholeCourse = false,
    bool fromClipboard = false,
    List<XFile> dropped = const [],
    Offset? at,
    StudyCard? retry,
  }) async {
    final d = document;
    if (d == null || !d.editable(retry?.layer ?? d.activeLayer)) {
      toast(l10n.studyPickLayer, kind: ToastKind.warning);
      return;
    }
    var picked = <AndroidMaterial>[];
    try {
      final files = dropped.map(StudyImportFile.local).toList();
      if (fromClipboard) {
        final edit = d.edit;
        final paths = Platform.isMacOS ? await widget.readClipboardFiles() : <String>[];
        for (final path in paths.toSet()) {
          if (await FileSystemEntity.type(path) == FileSystemEntityType.file) {
            files.add(StudyImportFile.local(XFile(path)));
          }
        }
        if (files.isEmpty && paths.isEmpty) {
          Uint8List? bytes;
          try {
            bytes = await widget.readClipboardImage();
          } on MissingPluginException {
            // Some hosts provide only Flutter's text clipboard.
          }
          if (bytes != null && bytes.isNotEmpty) {
            if (bytes.length > 300 << 20) {
              throw _ImportIssue(l10n.studyImportSizeLimit(300));
            }
            var ext = _clipboardImageExtension(bytes);
            if (ext == null) {
              // Windows clipboard bitmaps and platform-specific image encodings.
              final codec = await ui.instantiateImageCodec(bytes);
              try {
                final frame = await codec.getNextFrame();
                try {
                  final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
                  if (png == null) {
                    throw _ImportIssue(l10n.studyShelfUnsupported);
                  }
                  bytes = png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
                } finally {
                  frame.image.dispose();
                }
              } finally {
                codec.dispose();
              }
              ext = 'png';
            }
            final image = bytes;
            files.add(
              StudyImportFile(
                '${l10n.commonImage}-${studyId()}.$ext',
                () async => image.length,
                () => Stream.value(image),
              ),
            );
          } else {
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            if (!mounted || document != d || d.edit != edit) return;
            final text = data?.text ?? '';
            if (await pasteGraph(canvasScope, text, at)) return;
            if (!mounted || document != d || d.edit != edit) return;
            final raw = text.trim();
            if (raw.isEmpty) {
              toast(l10n.canvasPasteEmpty);
              return;
            }
            final ref = CoursiveRef.parse(raw);
            if (ref is CanvasRef && !ref.ink) {
              CanvasRef target = ref;
              if (ref.notebook) {
                final resolved = await widget.api.resolveLibraryLink(ref.external);
                if (!mounted || document != d || d.edit != edit) return;
                target = CoursiveRef.parse(resolved['uri'] as String) as CanvasRef;
              }
              insertPortal(canvasScope, target, at: at);
              return;
            }
            final uri = webAddress(raw);
            if (uri != null) {
              await importMediaLink(pasted: uri, at: at);
              return;
            }
            final local = Uri.tryParse(raw);
            final path = local?.scheme == 'file' && local!.host.isEmpty ? local.toFilePath() : raw;
            if (!Platform.isAndroid &&
                !Platform.isIOS &&
                path.length < 4096 &&
                !path.contains('\n') &&
                file_path.isAbsolute(path) &&
                await File(path).exists()) {
              files.add(StudyImportFile.local(XFile(path)));
            } else {
              if (!mounted || document != d || d.edit != edit) return;
              if (!d.canAddObjects() || utf8.encode(text).length > 800000) throw _ImportIssue(l10n.studyCardLimit);
              final center = at ?? canvasScope.viewport.visibleWorld.center;
              final markdown = RegExp(r'(^|\n)(#{1,6} |[-*] |[0-9]+[.] |> |~~~|```)|\*\*|\]\(|\$\$').hasMatch(text);
              final card = StudyCard(
                id: studyId(),
                layer: d.activeLayer,
                type: 'text',
                title: raw.split('\n').first.characters.take(48).toString(),
                format: markdown ? 'markdown' : 'text',
                text: text,
                rect: Rect.fromCenter(center: center, width: 500, height: text.length > 300 ? 520 : 240),
              );
              d.checkpoint();
              d.cards.add(card);
              canvasScope.edits.clearSelection();
              canvasScope.edits.selection.add(card.id);
              d.changed();
              return;
            }
          }
        }
      } else if (courseware == null && dropped.isEmpty) {
        if (Platform.isAndroid) {
          picked = await AndroidBridge.pickCanvasMaterials(const [], multiple: retry == null);
          files.addAll(picked.map((f) => StudyImportFile(f.name, () async => f.length ?? -1, f.openRead)));
        } else if (retry == null) {
          files.addAll((await openFiles()).map(StudyImportFile.local));
        } else {
          final file = await openFile();
          if (file != null) files.add(StudyImportFile.local(file));
        }
        if (retry != null && files.isNotEmpty && files.single.name != retry.title) {
          if (mounted) toast(l10n.studyRetrySameFile, kind: ToastKind.warning);
          return;
        }
      }
      if (!mounted || document != d || !d.editable(retry?.layer ?? d.activeLayer)) {
        return;
      }
      final inputs = <StudyImportFile?>[if (courseware != null) null, ...files];
      if (inputs.isEmpty || (retry != null && inputs.length != 1)) return;
      if (retry == null && !d.canAddObjects(inputs.length)) {
        toast(l10n.studyCardLimit, kind: ToastKind.warning);
        return;
      }
      final center = at ?? canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero));
      final pending = <StudyCard>[];
      if (retry == null) d.checkpoint();
      for (int i = 0; i < inputs.length; i++) {
        final card =
            retry ??
            StudyCard(
              id: studyId(),
              type: 'text',
              layer: d.activeLayer,
              generation: 'import-pending',
              title: inputs[i]?.name ?? file_path.posix.basename(courseware!),
              rect: Rect.fromLTWH(center.dx - 160 + i * 650, center.dy - 60, 380, 112),
            );
        if (retry == null) d.cards.add(card);
        pending.add(card);
      }
      if (retry == null) {
        canvasScope.edits.selection
          ..clear()
          ..add(pending.first.id);
        canvasScope.tools.activeTool = StudyTool.select;
        d.changed();
      }
      // All placeholders are already interactive. Copy files sequentially to bound disk I/O.
      for (int i = 0; i < inputs.length; i++) {
        if (!mounted || document != d) return;
        final slot = d.cardById(pending[i].id);
        if (slot == null || slot.generation != pending[i].generation) continue;
        await fillImport(d, slot, inputs[i], courseware, wholeCourse);
      }
    } catch (e) {
      if (mounted) {
        toast(l10n.studyImportError(e is _ImportIssue ? e.message : l10n.studyCheckFile));
      }
    } finally {
      if (picked.isNotEmpty) await AndroidBridge.releaseCanvasMaterials(picked);
    }
  }

  @override
  Future<void> insertPlainLink(StudyDocument d, Uri uri, Offset? at) async {
    if (!d.editable(d.activeLayer)) return;
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    final ref = MediaRef.publicLink(uri);
    final card = StudyCard(
      id: studyId(),
      type: ref == null ? 'text' : 'video',
      mediaRef: ref,
      layer: d.activeLayer,
      title: uri.host,
      text: ref == null ? uri.toString() : '',
      generation: ref == null ? 'web-link' : '',
      rect: Rect.fromCenter(
        center: at ?? canvasScope.viewport.toWorld(canvasScope.viewport.size.center(Offset.zero)),
        width: 380,
        height: ref == null ? 110 : 240,
      ),
    );
    d.checkpoint();
    d.cards.add(card);
    canvasScope.tools.activeTool = StudyTool.select;
    canvasScope.edits.selection
      ..clear()
      ..add(card.id);
    d.changed();
    await canvasScope.mount.flush(commitEditor: false);
  }

  @override
  Future<void> fillImport(
    StudyDocument d,
    StudyCard placeholder,
    StudyImportFile? file,
    String? courseware,
    bool wholeCourse,
  ) async {
    if (importProgress.containsKey(placeholder.id)) return;
    final progress = ValueNotifier<double?>(null);
    update(() => importProgress[placeholder.id] = progress);
    StudyCard? current() {
      if (!mounted || document != d) return null;
      final slot = d.cardById(placeholder.id);
      return slot?.generation == placeholder.generation ? slot : null;
    }

    try {
      final dynamic result;
      if (file != null) {
        final length = await file.length();
        if (current() == null) return;
        final ext = file_path.extension(file.name).toLowerCase().replaceFirst('.', '');
        final demo = ext == 'html' || ext == 'svg';
        final limit = demo
            ? 256 << 10
            : _recordingExtensions.contains(ext)
            ? 8 << 30
            : 300 << 20;
        final sizeMessage = demo ? l10n.widgetSizeLimit : l10n.studyImportSizeLimit(limit >> 20);
        if (length > limit) {
          throw _ImportIssue(sizeMessage);
        }
        var sent = 0;
        final body = file.openRead().map((chunk) {
          if (current() == null) throw StateError(l10n.commonCancel);
          sent += chunk.length;
          if (sent > limit) {
            throw _ImportIssue(sizeMessage);
          }
          if (length > 0) {
            final fraction = (sent / length).clamp(0.0, 1.0);
            if (fraction >= (progress.value ?? 0) + .01 || fraction == 1) {
              progress.value = fraction;
            }
          }
          return chunk;
        });
        result = await widget.api.importStudyAsset(widget.canvasId, file.name, body, length);
      } else {
        result = wholeCourse
            ? await widget.api.importStudyMaterial(widget.canvasId, courseware!)
            : await widget.api.importStudyCourseware(widget.canvasId, courseware!);
      }
      final slot = current();
      if (slot == null) return;
      if (!d.editable(slot.layer)) throw StateError(l10n.studyPickLayer);
      final data = result['objects'] as List;
      if (data.isEmpty) throw _ImportIssue(l10n.studyShelfUnsupported);
      // Geometry-only history needs just the first item's intrinsic size.
      late final natural = StudyCard.fromJson(data.first as Map).rect.size;
      if (!d.completeImport(
        slot,
        data.length,
        (card) => _placeImport(card, data),
        transformRect: (old) => old.rect.topLeft & _importSize(old, natural),
      )) {
        throw _ImportIssue(l10n.studyCardLimit);
      }
      await canvasScope.mount.flush(commitEditor: false);
    } catch (e) {
      if (current() != null) {
        toast(l10n.studyImportError(e is _ImportIssue ? e.message : l10n.studyCheckFile));
      }
    } finally {
      importProgress.remove(placeholder.id);
      if (mounted) update(() {});
      WidgetsBinding.instance.addPostFrameCallback((_) => progress.dispose());
    }
  }

  @override
  Widget importBody(StudyCard card) {
    final progress = importProgress[card.id];
    if (progress == null) {
      return Center(
        child: TextButton.icon(
          icon: const Icon(Icons.refresh),
          label: Text(l10n.studyRetryImport),
          onPressed: () => import(retry: card),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.lg),
      child: ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (_, value, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: Space.sm,
            children: [
              if (value == 1 && isOfficeFile(card.title)) Text(l10n.studyOfficePreview),
              LinearProgressIndicator(value: value == 1 ? null : value, semanticsLabel: l10n.studyImporting),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Future<void> openOffice(StudyCard card) async {
    final base = widget.pdfLibraryRoot;
    var source = card.generation == 'office-original' && card.source.isEmpty ? card.path : card.source;
    if (source.isEmpty || (card.generation != 'file-original' && !isOfficeFile(source))) return;
    if (base == null) {
      toast(l10n.studyOriginalUnavailable, kind: ToastKind.warning);
      return;
    }
    try {
      if (source.startsWith('materials/')) {
        // Shared materials are addressed inside the workspace that owns this canvas.
        final folder = await widget.api.listCanvasFolder(widget.canvasId);
        source = file_path.posix.join(file_path.posix.dirname(folder['library_dir'] as String), source);
      }
      final local = await libraryOriginal(base, source);
      if (local != null &&
          (card.generation == 'file-original' && !Platform.isAndroid
              ? await revealPath(local)
              : await openStudyOriginal(local))) {
        return;
      }
    } catch (_) {
      // The original may have moved, or its workspace may be out of reach.
    }
    if (mounted) toast(l10n.studyOriginalUnavailable, kind: ToastKind.warning);
  }

  @override
  Future<void> importDroppedFiles(List<DropItemFile> files, Offset at) async {
    final access = <Uint8List>[];
    try {
      if (Platform.isMacOS) {
        for (final file in files) {
          if (file.extraAppleBookmark case final bookmark?) {
            if (await DesktopDrop.instance.startAccessingSecurityScopedResource(bookmark: bookmark)) {
              access.add(bookmark);
            }
          }
        }
      }
      if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
        await import(dropped: files, at: at);
      }
    } catch (e) {
      if (mounted) toast(l10n.studyImportError(errorText(e)), kind: ToastKind.error);
    } finally {
      for (final bookmark in access) {
        try {
          await DesktopDrop.instance.stopAccessingSecurityScopedResource(bookmark: bookmark);
        } on PlatformException {
          // Release the remaining grants even if a source has disappeared.
        }
      }
    }
  }

  @override
  Future<void> seedLessonMaterials(StudyDocument d) async {
    if (canvasScope.repository.seedingMaterials) return;
    canvasScope.repository.seedingMaterials = true;
    try {
      final player = widget.ctl;
      final note = player.notes.where((n) => n.lectureId == player.lectureId).firstOrNull;
      final cards = <StudyCard>[];
      final video = d.cards.where((c) => c.type == 'lecture').firstOrNull;
      if (video == null) return;
      final right = Offset(video.rect.right + 36, video.rect.top);
      if (note != null) {
        try {
          final card = await canvasScope.bars.noteCard(note.id);
          if (card != null) {
            card.rect = right & card.rect.size;
            cards.add(card);
          }
        } catch (_) {
          // A note may still be syncing when its catalog entry arrives.
        }
      }
      if (!mounted || document != d || d.edit != 0) return;
      try {
        final files = jsonList(await widget.api.get('/api/lectures/${player.lectureId}/courseware'))
            .whereType<Map>()
            .map((m) => CoursewareFile(m.cast<String, dynamic>()));
        final pdf = files.where((f) => f.ext == 'pdf').firstOrNull;
        if (pdf != null && mounted && document == d && d.edit == 0) {
          final result = await widget.api.importStudyCourseware(player.lectureId, pdf.path);
          var position = cards.isEmpty ? right : video.rect.bottomLeft + const Offset(0, 36);
          for (final data in result['objects'] as List) {
            final card = StudyCard.fromJson(data as Map)..layer = d.activeLayer;
            card.rect = position & card.rect.size;
            cards.add(card);
            position += Offset(card.rect.width + 36, 0);
          }
        }
      } catch (_) {
        // The material shelf keeps files that cannot yet be opened on the canvas.
      }
      if (!mounted || document != d || d.edit != 0 || cards.isEmpty || !d.canAddObjects(cards.length)) return;
      d.checkpoint();
      d.cards.addAll(cards);
      canvasScope.viewport.fit(animate: false);
      d.changed();
      canvasScope.repository.initialMaterialsEdit = d.edit;
    } catch (_) {
      // A missing local file must not block opening the lesson.
    } finally {
      canvasScope.repository.seedingMaterials = false;
    }
  }
}

Size _importSize(StudyCard slot, Size natural) {
  // Fractional world coordinates can shift an untouched width by one ULP.
  final resized = (slot.rect.width - 380).abs() > 1e-7 || (slot.rect.height - 112).abs() > 1e-7;
  return resized ? slot.rect.size : natural;
}

// Preserve the placement and title at each point in the edit history.
List<StudyCard> _placeImport(StudyCard slot, List data) {
  final cards = <StudyCard>[];
  var top = slot.rect.top;
  for (final row in data) {
    final card = StudyCard.fromJson({...row as Map, if (cards.isEmpty) 'id': slot.id, 'layer': slot.layer});
    card.rect = Offset(slot.rect.left, top) & _importSize(slot, card.rect.size);
    card.headerTitle = slot.headerTitle;
    card.rotation = slot.rotation;
    card.quarterTurns = slot.quarterTurns;
    card.positionLocked = slot.positionLocked;
    card.collapsed = slot.collapsed;
    top += card.rect.height + 36;
    cards.add(card);
  }
  return cards;
}

const _recordingExtensions = {'mp4', 'mov', 'm4v', 'webm', 'mkv', 'm4a', 'wav', 'ogg', 'mp3'};

String? _clipboardImageExtension(Uint8List bytes) {
  bool matches(List<int> signature, [int at = 0]) =>
      bytes.length >= at + signature.length && listEquals(bytes.sublist(at, at + signature.length), signature);
  if (matches([137, 80, 78, 71, 13, 10, 26, 10])) return 'png';
  if (matches([255, 216, 255])) return 'jpg';
  if (matches(ascii.encode('GIF87a')) || matches(ascii.encode('GIF89a'))) {
    return 'gif';
  }
  if (matches(ascii.encode('RIFF')) && matches(ascii.encode('WEBP'), 8)) {
    return 'webp';
  }
  return null;
}

class _ImportIssue implements Exception {
  const _ImportIssue(this.message);
  final String message;
}
