import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'study_document.dart';

mixin StudySourceNavigation on EvidenceBase {
  @override
  /// A bound material's pill or a card's source, shown like a citation.
  Future<void> focusSource(StudyAnchor anchor) => followEvidence({
    'id': anchor.id,
    'kind': anchor.end > anchor.start && anchor.quote.isNotEmpty ? 'exact_text' : 'source',
    'status': 'verified',
    'anchor': anchor.json(),
  });

  @override
  bool showCanvasRecording(String lecture, int? time, {bool play = false}) {
    final d = document!;
    if (lecture.isEmpty) return false;
    final available = d.cards.where((card) => card.onCanvas && d.visible(card.layer));
    final isCurrent = lecture == widget.player?.lectureId;
    final videos = available.where((c) => c.type == 'video');
    final local = videos
        .where((c) => c.generation != 'desk-lecture' && (c.sourceLectureId == lecture || c.mediaRef?.id == lecture))
        .firstOrNull;
    final lesson = isCurrent ? available.where((c) => c.type == 'lecture').firstOrNull : null;
    final online = videos
        .where(
          (c) => c.generation == 'desk-lecture' && canvasScope.media.lectureLinks.recordingId(c) == lecture,
        )
        .firstOrNull;
    final card = local ?? lesson ?? online;
    if (card == null) return false;
    if (card == online || play && time != null) {
      canvasScope.media.focusDocumentTarget(card);
      if (card == local) {
        unawaited(canvasScope.reader.openVideo(card, expanded: false, at: time));
      } else if (card == lesson && widget.ctl.media?.transcriptOnly == true) {
        if (widget.ctl.media?.sourceAt(time ?? 0) == null) {
          toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
        } else {
          unawaited(widget.ctl.openCitedTime(time ?? 0));
        }
      } else if (card == lesson && widget.ctl.source != null) {
        unawaited(
          widget.ctl.playFrom(time ?? 0).catchError((_) {
            if (mounted) toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
          }),
        );
      } else {
        unawaited(canvasScope.desk.openDeskTime(lecture, time, waitForFocus: true));
      }
      return true;
    }
    if (card == lesson && time != null && widget.ctl.lecture?.has('video') == false) return false;
    showCanvasReference(card, time: time);
    return true;
  }

  @override
  bool followCanvasReference(CoursiveRef ref, String lecture) {
    if (ref is CanvasRef && ref.canvasId == widget.canvasId) {
      final card = document?.cardById(ref.cardId);
      if(ref.locator case final point?){
        final anchor=anchorAt(point,studyId());
        if(anchor!=null){unawaited(focusSource(anchor));return true;}
        toast(l10n.studyEvidenceStale, kind:ToastKind.warning);
        return true;
      }
      if (!ref.ink && card != null && card.onCanvas && document!.visible(card.layer)) {
        final page = ref.page, seconds = ref.seconds;
        if (page != null && page > 0 && page <= card.pageCount && (card.type == 'pdfdoc' || card.type == 'pdf')) {
          unawaited(focusSource(StudyAnchor(id: studyId(), objectId: card.id, kind: 'pdf', page: page)));
          return true;
        }
        if (seconds != null && seconds >= 0 && seconds <= 604800 && (card.type == 'lecture' || card.type == 'video')) {
          showCanvasReference(card, time: seconds * 1000);
          return true;
        }
      }
      return canvasScope.transfer.showExportTarget(ref.targetId);
    }
    if (ref is TimeRef && ref.quote == null) {
      return showCanvasRecording(
        ref.lectureId.isEmpty ? lecture : ref.lectureId,
        ref.startMs ?? ref.seconds * 1000,
      );
    }
    if (ref is LectureRef) return showCanvasRecording(ref.lectureId, null);
    final d = document!;
    final card = d.cards.where((card) {
      if (!card.onCanvas || !d.visible(card.layer)) return false;
      return switch (ref) {
        CanvasRef() => false,
        NoteRef() => card.markdownReader && ref.noteId == card.documentId,
        FileRef() => ref.path == card.originalPath || ref.path == card.path,
        _ => false,
      };
    }).firstOrNull;
    if (card == null) return false;
    showCanvasReference(card);
    return true;
  }

  @override
  void showCanvasReference(StudyCard card, {int? time}) {
    if (canvasScope.reader.focusedMaterial != null) {
      update(() {
        canvasScope.reader.focusedMaterial = null;
        canvasScope.reader.returnToMaterial = null;
      });
    }
    if (card.collapsed && document!.editable(card.layer)) {
      canvasScope.scene.setCardCollapsed(card, false);
      document!.changed();
    }
    unawaited(
      focusSource(
        StudyAnchor(
          id: studyId(),
          objectId: card.id,
          kind: time == null ? 'source' : 'video',
          timeStartMs: time ?? 0,
        ),
      ),
    );
  }

  @override
  /// A course passage is re-read by the daemon first; a second click while
  /// that runs joins it instead of importing the material twice.
  Future<void> followCourseEvidence(Map evidence) {
    final source = Map<String, dynamic>.from(evidence['course_source'] as Map);
    final key = '${source['id']}:${source['fingerprint']}:${source['offset']}:${source['end']}';
    return sourceNavigations.putIfAbsent(
      key,
      () => _resolveCourseEvidence(evidence, source).whenComplete(() => sourceNavigations.remove(key)),
    );
  }

  /// Finds the card holding a cited course passage, importing the material
  /// once, and follows the passage there. A changed file is reported, not
  /// guessed at.
  Future<void> _resolveCourseEvidence(Map evidence, Map<String, dynamic> cited) async {
    final d = document!;
    try {
      final source = Map<String, dynamic>.from(
        await widget.api.resolveStudySource(widget.canvasId, cited) as Map,
      );
      if (!mounted || document != d) return;
      final text = '${source['text'] ?? ''}';
      if (source['offset_unit'] != null &&
          (source['offset_unit'] != 'utf16' || source['end'] != (source['offset'] as int) + text.length)) {
        throw const FormatException('Invalid UTF-16 evidence span');
      }
      final path = '${source['video_path'] ?? source['path']}';
      final lecture = '${source['lecture_id']}';
      final page = (source['page'] as num? ?? 0).toInt();
      final exactPDF = source['kind'] == 'pdf' && page > 0;
      final video = source['video_path'] != null;
      if (video && (source['time_end_ms'] as num? ?? 0) > (source['time_start_ms'] as num? ?? 0)) {
        final time = (source['time_start_ms'] as num? ?? 0).toInt();
        if (!showCanvasRecording(lecture, time)) {
          await canvasScope.reader.playReadingReference(lecture, time);
        }
        return;
      }
      final excerpt = !video && !exactPDF;
      final identity = excerpt
          ? 'excerpt:${source['id']}:${source['offset']}:${source['end']}:${source['fingerprint']}'
          : '';
      final legacyIdentity = 'excerpt:${source['id']}:${source['offset']}:${source['fingerprint']}';
      var card = d.cards
          .where(
            (c) =>
                c.originalPath == path &&
                c.sourceLectureId == lecture &&
                (excerpt
                    ? (c.documentId == identity ||
                          // Legacy cards omitted the end offset. Reuse only an
                          // unchanged full excerpt, never a shorter prefix.
                          c.documentId == legacyIdentity && c.contentText == text)
                    : c.type == (video ? 'video' : 'pdfdoc')),
          )
          .firstOrNull;
      if (card != null && !d.visible(card.layer)) {
        throw FormatException(l10n.studyEvidenceMissing);
      }
      if (card == null) {
        if (!d.editable(d.activeLayer)) throw FormatException(l10n.studyLocked);
        if (!d.canAddObjects()) throw FormatException(l10n.studyCardLimit);
        if (excerpt) {
          card = StudyCard(
            id: studyId(),
            type: 'text',
            layer: d.activeLayer,
            rect: canvasScope.drawer.freeSpot(const Size(480, 360)),
            title: '${evidence['label'] ?? ''}',
            text: text,
            originalPath: path,
            sourceLectureId: lecture,
            documentId: identity,
          );
        } else {
          final imported = await widget.api.importStudyMaterial(widget.canvasId, path);
          if (!mounted || document != d) return;
          card = StudyCard.fromJson((imported['objects'] as List).first as Map);
          card.layer = d.activeLayer;
          card.rect = canvasScope.drawer.freeSpot(card.rect.size);
        }
        if (!d.editable(card.layer)) throw FormatException(l10n.studyLocked);
        if (!d.canAddObjects()) throw FormatException(l10n.studyCardLimit);
        d.checkpoint();
        d.cards.add(card);
        d.changed();
        if (!await canvasScope.mount.flush() || !mounted || document != d) return;
        update(() {});
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || document != d) return;
      }
      var start = 0, end = 0, quote = '';
      if (excerpt) {
        end = text.length;
        quote = text;
      } else if (exactPDF) {
        // The passage is lit where the page's own text holds it verbatim;
        // otherwise the page itself is the citation.
        final shown = card.page == page
            ? card.text
            : '${(await widget.api.studyPDFPage(widget.canvasId, card.source, page) as Map)['text']}';
        if (!mounted || document != d) return;
        final words = text.trim();
        final at = words.isEmpty ? -1 : shown.indexOf(words);
        if (at >= 0) {
          start = at;
          end = at + words.length;
          quote = words;
        }
      }
      if (excerpt && card.sources.isEmpty) {
        card.sources.add(
          StudyAnchor(
            id: '${evidence['id']}',
            objectId: card.id,
            kind: 'text',
            workspaceId: widget.canvasId,
            sourceLectureId: lecture,
            originalPath: path,
            quote: text.substring(0, math.min(2000, text.length)),
          ),
        );
      }
      await followEvidence({
        'id': evidence['id'],
        'label': evidence['label'],
        'kind': video
            ? 'timestamped_transcript'
            : end > start
            ? 'exact_text'
            : 'source',
        'status': 'verified',
        'anchor': StudyAnchor(
          id: '${evidence['id']}',
          objectId: card.id,
          kind: video
              ? 'video'
              : exactPDF
              ? 'pdf'
              : 'text',
          workspaceId: widget.canvasId,
          sourceLectureId: lecture,
          originalPath: path,
          page: page,
          start: start,
          end: end,
          timeStartMs: (source['time_start_ms'] as num? ?? 0).toInt(),
          timeEndMs: (source['time_end_ms'] as num? ?? 0).toInt(),
          quote: quote,
        ).json(),
      });
    } on ApiError catch (e) {
      // 409: the file changed since the answer read it.
      if (mounted) {
        toast(e.status == 409 ? l10n.studyEvidenceStale : l10n.studyCitationUnavailable);
      }
    } catch (e) {
      if (mounted) {
        toast(e is FormatException ? e.message : l10n.studyCitationUnavailable);
      }
    }
  }
}
