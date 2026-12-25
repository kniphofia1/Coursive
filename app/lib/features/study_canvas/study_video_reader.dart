import 'canvas_ports.dart';
import '../../core/models.dart';
import '../../core/api.dart';
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../widgets/states.dart';
import '../player/lecture_player.dart';
import '../player/playback_focus.dart';
import '../player/player_view.dart';
import '../player/recording_page_builder.dart';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'study_canvas_local_video.dart';
import 'study_document.dart';
import 'study_media_reconnect.dart';

mixin StudyVideoReader on MaterialReaderBase {
  void focusReader(StudyCard card);

  Future<LinkedRecording?> _recordingInfo(StudyCard card) {
    final key = (card.sourceLectureId, card.originalPath);
    return canvasScope.media.recordings.putIfAbsent(key, () async {
      try {
        final detail = await widget.api.get(
          '/api/lectures/${Uri.encodeComponent(key.$1)}',
        );
        final videos = (detail['assets'] as List? ?? const [])
            .whereType<Map>()
            .where((asset) => asset['kind'] == 'video');
        // The lecture player resolves the first recording. Attachments can
        // share the lecture directory without sharing its timeline.
        if (videos.firstOrNull?['path'] != key.$2) return null;
        final lecture = detail['lecture'] as Map?;
        final playback = detail['playback'] as Map?;
        return (
          lectureId: key.$1,
          paths: {key.$2},
          chapters: [
            for (final row in jsonList(detail['timeline']).whereType<Map>())
              Chapter(row.cast()),
          ],
          bookmarks: [
            for (final row in jsonList(detail['bookmarks']).whereType<Map>())
              Bookmark(row.cast()),
          ],
          hasCaptions:
              ((lecture?['segments'] as num?) ?? 0) > 0 ||
              (detail['assets'] as List? ?? const []).whereType<Map>().any(
                (a) => a['kind'] == 'transcript',
              ),
          duration: (lecture?['duration_s'] as num? ?? 0).toInt() * 1000,
          position: (playback?['position_ms'] as num? ?? 0).toInt(),
        );
      } catch (_) {
        canvasScope.media.recordings.remove(
          key,
        ); // Retry offline metadata on the next action.
        return null;
      }
    });
  }

  Widget _videoPoster(StudyCard card) {
    final poster = card.source.toLowerCase().endsWith('.jpg')
        ? Image.network(
            widget.api.fileUrl(card.source),
            fit: BoxFit.contain,
            cacheWidth: 448,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          )
        : null;
    final prefs = context.watch<UiPrefs?>();
    return FutureBuilder(
      future: card.sourceLectureId.isEmpty || card.originalPath.isEmpty
          ? null
          : _recordingInfo(card),
      builder: (_, snapshot) => EmbeddedVideoPreview(
        poster: poster,
        rate: canvasScope.media.videoRates[card.id] ?? prefs?.defaultSpeed ?? 1,
        onRate: (rate) =>
            update(() => canvasScope.media.videoRates[card.id] = rate),
        captions: snapshot.data?.hasCaptions == true
            ? prefs?.showSubtitles
            : null,
        onCaptions: () =>
            prefs?.update((p) => p.showSubtitles = !p.showSubtitles),
        onBookmark: snapshot.data == null
            ? null
            : () async {
                final info = snapshot.data!;
                try {
                  final mark = await LecturePlayer.bookmarkAt(
                    widget.api,
                    info.lectureId,
                    canvasScope.media.localVideoTimes[card.id] ?? info.position,
                  );
                  canvasScope.media.recordings.remove((
                    card.sourceLectureId,
                    card.originalPath,
                  ));
                  if (mounted) {
                    toast(
                      l10n.playerBookmarkAdded(fmtClock(mark.tMs)),
                      kind: ToastKind.success,
                    );
                  }
                } catch (_) {
                  if (mounted) {
                    toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
                  }
                }
              },
        durationMs: snapshot.data?.duration ?? 0,
        positionMs:
            canvasScope.media.localVideoTimes[card.id] ??
            snapshot.data?.position ??
            0,
        onPlay: () => openVideo(card, expanded: false),
        onExpand: () => openVideo(card, expanded: true),
        onSeek: (ms) => openVideo(card, expanded: false, at: ms),
      ),
    );
  }

  final _videoLinks = <String, String>{};
  final _offsets = <String, int>{};
  @override
  Future<void> openVideo(
    StudyCard card, {
    required bool expanded,
    int? at,
    bool paused = false,
  }) async {
    final focus = PlaybackFocus.instance;
    final ticket = focus.request();
    final ref = card.mediaRef;
    final anchor = at ?? canvasScope.media.localVideoTimes[card.id] ?? 0;
    final reconnect = MediaReconnect(canvasScope, card);
    try {
      if (ref != null) {
        final resolved = await reconnect.resolve();
        if (!reconnect.current || !focus.current(ticket)) return;
        _videoLinks.remove(card.id);
        _offsets.remove(card.id);
        switch (resolved['kind']) {
          case 'bound':
            final offset = resolved['offset_ms'] as int;
            _offsets[card.id] = offset;
            at = (anchor + offset).clamp(0, 604800000);
          case 'asset':
            break;
          case 'lecture':
            await playReadingReference(
              resolved['lecture_id'] as String,
              at,
              ticket: ticket,
            );
            return;
          case 'link':
            _videoLinks[card.id] = widget.api.uri('/api/sources/links/stream', {
              'provider': ref.provider,
              'media_ref': ref.id,
              'token': widget.api.token,
            }).toString();
          case 'public':
            final url = ref.at(anchor);
            if (url == null ||
                !await launchUrl(url, mode: LaunchMode.externalApplication)) {
              await reconnect.read(anchor);
            }
            return;
          default:
            await reconnect.read(anchor);
            return;
        }
      }
      if (expanded) {
        if (at != null) {
          canvasScope.media.localVideoTimes[card.id] =
              at - (_offsets[card.id] ?? 0);
        }
        focusReader(card);
        return;
      }
      update(() => canvasScope.media.activeLocalVideo = card.id);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted &&
          focus.current(ticket) &&
          canvasScope.media.activeLocalVideo == card.id) {
        while (canvasScope.media.localVideoKeys[card.id]?.currentState ==
                null &&
            canvasScope.viewport.fly.isAnimating) {
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted ||
              !focus.current(ticket) ||
              canvasScope.media.activeLocalVideo != card.id) {
            return;
          }
        }
        final video = canvasScope.media.localVideoKeys[card.id]?.currentState;
        if (paused && video != null) {
          await video.seekPaused(at ?? 0, ticket: ticket);
          return;
        }
        if (video == null || !await video.play(ticket: ticket, at: at)) {
          if (ref != null && focus.current(ticket)) {
            await reconnect.read(anchor);
            return;
          }
          if (mounted && focus.current(ticket)) {
            toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
          }
        }
      }
    } catch (_) {
      if (ref != null && reconnect.current && focus.current(ticket)) {
        await reconnect.read(anchor);
      } else if (mounted) {
        toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
      }
    }
  }

  Widget videoBody(StudyCard card) =>
      canvasScope.media.activeLocalVideo != card.id
      ? _videoPoster(card)
      : CanvasLocalVideo(
          key: canvasScope.media.localVideoKeys.putIfAbsent(
            card.id,
            () => GlobalKey<CanvasLocalVideoState>(),
          ),
          url:
              _videoLinks[card.id] ??
              (card.path.isEmpty || _offsets.containsKey(card.id)
                  ? widget.api.studyMediaUrl(widget.canvasId, card.id)
                  : widget.api.fileUrl(card.path)),
          api: widget.api,
          title: card.title,
          onUnavailable: card.transcript == null
              ? null
              : () => showDialog<void>(
                  context: context,
                  builder: (_) => Dialog(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 720,
                        maxHeight: 640,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: canvasScope.transfer.transcriptBody(card),
                      ),
                    ),
                  ),
                ),
          prepare: canvasScope.mount.flush,
          posterUrl: card.source.toLowerCase().endsWith('.jpg')
              ? widget.api.fileUrl(card.source)
              : null,
          linked: () =>
              card.sourceLectureId.isEmpty || card.originalPath.isEmpty
              ? Future.value(null)
              : _recordingInfo(card),
          rate: canvasScope.media.videoRates[card.id],
          onRate: (rate) => canvasScope.media.videoRates[card.id] = rate,
          focused: focusedMaterial?.id == card.id,
          onReady: () {
            if (mounted && focusedMaterial == card) update(() {});
          },
          initialMs: _offsets.containsKey(card.id)
              ? ((canvasScope.media.localVideoTimes[card.id] ?? 0) +
                        _offsets[card.id]!)
                    .clamp(0, 604800000)
              : canvasScope.media.localVideoTimes[card.id],
          onPosition: (position) {
            final ms = (position - (_offsets[card.id] ?? 0)).clamp(
              0,
              604800000,
            );
            canvasScope.media.localVideoTimes[card.id] = ms;
            if (canvasScope.media.activeLocalVideo == card.id) {
              canvasScope.media.publishPosition(card.sourceLectureId, ms);
            }
          },
        );

  @override
  Future<void> playReadingReference(
    String lecture,
    int? ms, {
    int? ticket,
  }) async {
    if (!mounted || lecture.isEmpty) return;
    final focus = PlaybackFocus.instance;
    final request = ticket ?? focus.request();
    if (!focus.current(request)) return;
    final recording = widget.standalone || lecture != widget.ctl.lectureId
        ? null
        : document!.cards.where((card) => card.type == 'lecture').firstOrNull;
    if (recording != null &&
        !widget.ctl.mediaLoading &&
        widget.ctl.mediaError == null &&
        widget.ctl.source != null) {
      returnToMaterial = focusedMaterial;
      openMaterialReader(recording);
      try {
        await widget.ctl.playFrom(
          ms ?? widget.ctl.position.value.inMilliseconds,
          ticket: request,
        );
      } catch (_) {
        if (mounted) toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
      }
      return;
    }
    if (!widget.standalone) await widget.ctl.pause();
    if (!context.mounted ||
        !focus.current(request) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final buildRecording = context.read<RecordingPageBuilder>();
    final origin = document;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => Provider<CanvasRecordingPosition>.value(
          value: (id, position) {
            if (mounted && document == origin && id == lecture) {
              canvasScope.media.publishPosition(id, position.inMilliseconds);
            }
          },
          child: buildRecording(
            lectureId: lecture,
            startMs: ms,
            playbackTicket: request,
          ),
        ),
      ),
    );
  }
}
