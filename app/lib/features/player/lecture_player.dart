import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../core/activity_tracker.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../theme/prefs.dart';
import '../../l10n/l10n.dart';
import 'playback_focus.dart';

/// One video source: a remote stream or the downloaded file.
class Source {
  Source({
    required this.label,
    required this.uri,
    this.local = false,
    this.headers = const {},
  });
  final String label;
  final String uri;
  final bool local;
  final Map<String, String> headers;
}

/// Decide the initial media offset before opening the native player.
int playbackStartMs({
  int? requested,
  required int saved,
  required int duration,
  required bool autoResume,
}) {
  if (requested != null) {
    if (requested < 0) return 0;
    return duration > 0 && requested > duration ? duration : requested;
  }
  return autoResume && saved > 10000 && (duration == 0 || saved < duration - 30000)
      ? saved
      : 0;
}

Player _createRecordingPlayer() => Player(
  configuration: const PlayerConfiguration(title: 'Coursive', bufferSize: 64 * 1024 * 1024),
);

typedef LinkedRecording = ({
  String lectureId, Set<String> paths, int duration, int position,
  bool hasCaptions, List<Chapter> chapters, List<Bookmark> bookmarks,
});

/// Metadata and playhead survive eviction of the shared native decoder.
class LecturePlayer extends ChangeNotifier implements PlayerHandle {
  Future<bool> Function(Map<String, dynamic>)? canvasCommand;
  Future<void> Function(Uri)? onOpenSource;
  bool _openingSource = false;
  LecturePlayer({
    required this.api,
    required this.lectureId,
    required this.prefs,
    this.initialPositionMs,
    this.opensInCanvas = false,
    this.createDecoder = _createRecordingPlayer,
    this.attachVideo = VideoController.new,
  }) {
   _detachLibrary=api.leases.register(release:releaseForLibrarySwitch);
  }
  late final void Function() _detachLibrary;
  Future<void>? _releasing;
  bool _switching=false;
  Future<void> releaseForLibrarySwitch()=>_releasing??=_drainLibrary();
  Future<void> _drainLibrary()async{
   _switching=true;
   _focus.cancel(_ticket);
   _saver?.cancel();
   _watch?.stop();
   // Silence playback before waiting for a slow progress write. Keep the
   // library lease until the final position has been acknowledged or failed.
   try {
     await _focus.stop(this,_releaseDecoder);
   } finally {
     await save();
   }
  }

  void _bindMedia(Player player) {
    if (_subs.isNotEmpty || _disposed) return;
    _subs.addAll([
      player.stream.position.listen((p) {
        position.value = p;
        _syncPip(p);
        if (_recoverableCodecError && playing && !_checkingDecoder) {
          unawaited(_clearRecoveredCodecError(_openRevision));
        }
      }),
      player.stream.duration.listen((d) {
        if (d > Duration.zero) duration = d;
        notifyListeners();
      }),
      player.stream.buffer.listen((b) => buffer.value = b),
      player.stream.playing.listen((v) {
        playing = v;
        v ? pip?.play() : pip?.pause();
        v ? _watch?.start() : _watch?.stop();
        notifyListeners();
      }),
      player.stream.buffering.listen((v) {
        buffering = v;
        notifyListeners();
      }),
      player.stream.rate.listen((v) {
        if (!boosting) rate = v;
        pip?.setRate(v);
        notifyListeners();
      }),
      player.stream.volume.listen((v) {
        volume = v;
        notifyListeners();
      }),
      player.stream.error.listen((e) {
        _codecCheck?.cancel();
        if (e.trim().toLowerCase() == 'could not open codec.') {
          // mpv reports each failed decoder candidate, even if the next one works.
          final revision = _openRevision;
          final at = player.state.position;
          _codecCheck = Timer(const Duration(milliseconds: 1600), () async {
            if (_disposed || revision != _openRevision) return;
            final recovered = await _hasDecodedTracks();
            if (_disposed || revision != _openRevision) return;
            if (recovered && player.state.position != at) return;
            error = e;
            _recoverableCodecError = true;
            notifyListeners();
          });
        } else {
          _openRevision++;
          _recoverableCodecError = false;
          error = e;
          notifyListeners();
        }
      }),
      player.stream.completed.listen((done) {
        if (done) save();
      }),
    ]);
    if (lectureId.isNotEmpty) _saver = Timer.periodic(const Duration(seconds: 10), (_) => save());
  }

  final Api api;
  @override
  final String lectureId;
  final UiPrefs prefs;
  final int? initialPositionMs;
  final bool opensInCanvas;

  late final _watch = lectureId.isEmpty ? null : ActivityTracker.forApi(api)?.clock(
    'watch',
    lectureId: lectureId,
  );

  final Player Function() createDecoder;
  final VideoController? Function(Player) attachVideo;
  Player? _nativePlayer;
  Source? _openedSource;
  VideoController? video;
  Player? pip;
  VideoController? pipVideo;
  int _views = 0;

  void attachView() => _views++;

  void detachView() {
    _views--;
    // Inline and focused views may exchange the same controller in this frame.
    scheduleMicrotask(() {
      if (_views == 0 && !_disposed) {
        _focus.cancel(_ticket);
        unawaited(_focus.stop(this, _releaseDecoder));
      }
    });
  }

  final position = ValueNotifier(Duration.zero);
  final seekEvents = ValueNotifier<int>(0);
  final buffer = ValueNotifier(Duration.zero);

  Duration duration = Duration.zero;
  bool playing = false, buffering = false, boosting = false;
  double rate = 1, volume = 100;
  String? error;

  Lecture? lecture;
  String get canvasId {
    final id=lecture?.canvasId;
    if(id==null || id.isEmpty) throw StateError('课次没有关联画布');
    return id;
  }
  Course? course;
  LectureMedia? media;
  List<Source> sources = [];
  int sourceIdx = 0;
  int? pipIdx;
  List<Slide> slides = [];
  List<Segment> segments = [];
  List<Bookmark> bookmarks = [];
  List<Note> notes = [];
  List<Chapter> chapters = [];
  List<CoursewareFile> courseware = [];
  bool outlineBusy = false;
  String? outlineError;
  final panelTab = ValueNotifier<String?>(null);
  bool loading = true;
  Object? loadError, mediaError;
  bool mediaLoading = false;
  int resumedFrom = 0;

  final _subs = <StreamSubscription>[];
  Timer? _saver;
  int _lastSaved = -1;
  Future<void>? _savingPosition;
  final _focus = PlaybackFocus.instance;
  int? _ticket, _starting;
  bool _disposed = false;

  Source? get source => sources.isEmpty ? null : sources[sourceIdx];
  @override
  int get positionMs => position.value.inMilliseconds;

  Future<void> load({int? playbackTicket}) async {
    final ticket = opensInCanvas ? null : (_ticket = playbackTicket ?? _focus.request());
    loading = true;
    loadError = mediaError = null;
    mediaLoading = true;
    notifyListeners();
    try {
      final d = (await api.get('/api/lectures/$lectureId') as Map)
          .cast<String, dynamic>();
      lecture = Lecture((d['lecture'] as Map).cast<String, dynamic>());
      if (d['course'] is Map) {
        course = Course((d['course'] as Map).cast<String, dynamic>());
      }
      bookmarks = jsonList(d['bookmarks'])
          .map((e) => Bookmark((e as Map).cast<String, dynamic>()))
          .toList();
      notes = jsonList(d['notes'])
          .map((e) => Note((e as Map).cast<String, dynamic>()))
          .toList();
      chapters = jsonList(d['timeline'])
          .map((e) => Chapter((e as Map).cast<String, dynamic>()))
          .toList();
      var localLabel = '';
      for (final a in jsonList(d['assets'])) {
        if (a is Map && a['kind'] == 'video') {
          final meta = a['meta'];
          localLabel =
              (meta is Map
                      ? meta['stream']
                      : meta is String
                      ? (jsonDecode(meta) as Map)['stream']
                      : null)
                  ?.toString() ??
              '';
        }
      }
      final pb = d['playback'];
      final resumeMs = pb is Map ? (pb['position_ms'] as num? ?? 0).toInt() : 0;

      if (_disposed) return;
      if (opensInCanvas) {
        loading = false;
        notifyListeners();
        unawaited(_loadSide());
      }
      try {
        await _loadMedia(localLabel, resumeMs, ticket);
      } catch (e) {
        if (!opensInCanvas) rethrow;
        mediaError = e;
      } finally {
        mediaLoading = false;
        if (!_disposed) notifyListeners();
      }
      if (!opensInCanvas && !_disposed) unawaited(_loadSide());
    } catch (e) {
      if (_disposed) return;
      loading = false;
      loadError = e;
      notifyListeners();
    }
  }

  Future<void> _loadMedia(String localLabel, int resumeMs, int? ticket) async {
    media = LectureMedia(
      (await api.get('/api/lectures/$lectureId/media') as Map)
          .cast<String, dynamic>(),
    );
    sources = [
      for (final s in media!.streams)
        Source(
          label: s.label,
          uri: media!.relayed
              ? api.uri(s.url, {'token': api.token}).toString()
              : s.url,
          headers: media!.headers,
        ),
    ];
    if (media!.localPath.isNotEmpty) {
      sources.insert(
        0,
        Source(
          label: localLabel.isEmpty ? l10n.commonLocal : localLabel,
          uri: Uri.file(media!.localPath).toString(),
          local: true,
        ),
      );
    }
    if (_disposed) return;
    if (sources.isEmpty && !media!.transcriptOnly) throw StateError(l10n.playerNoVideo);
    sourceIdx = 0;
    if (media!.duration > 0) duration = Duration(seconds: media!.duration);
    loading = false;
    notifyListeners();

    final start = !canSeek ? 0 : playbackStartMs(
      requested: initialPositionMs,
      saved: resumeMs,
      duration: duration.inMilliseconds,
      autoResume: prefs.autoResume,
    );
    resumedFrom = initialPositionMs == null ? start : 0;
    position.value = Duration(milliseconds: start);
    rate = prefs.defaultSpeed;
    if (ticket != null && sources.isNotEmpty) await play(ticket: ticket);
  }

  Future<void> _loadSide() async {
    try {
      final sl = jsonList(await api.get('/api/lectures/$lectureId/slides'));
      slides = sl.map((e) => Slide((e as Map).cast<String, dynamic>())).toList()
        ..sort((a, b) => a.tSec - b.tSec);
      notifyListeners();
    } catch (_) {
      // Slides are optional. Continue loading the transcript and courseware independently.
    }
    await reloadTranscript();
    await reloadCourseware();
  }

  Future<void> reloadTimeline() async {
    try {
      final r = jsonList(await api.get('/api/lectures/$lectureId/timeline'));
      chapters = r
          .map((e) => Chapter((e as Map).cast<String, dynamic>()))
          .toList();
      notifyListeners();
    } catch (_) {
      // Keep the last timeline when a background update fails.
    }
  }

  Future<void> reloadCourseware() async {
    try {
      final r = jsonList(await api.get('/api/lectures/$lectureId/courseware'));
      courseware = r
          .map((e) => CoursewareFile((e as Map).cast<String, dynamic>()))
          .toList();
      notifyListeners();
    } catch (_) {
      // Preserve the last file list until the next refresh.
    }
  }

  Future<List<Chapter>?> generateOutline({bool detailed = false}) async {
    if (outlineBusy) return null;
    outlineBusy = true;
    outlineError = null;
    notifyListeners();
    try {
      final r = (await api.post('/agent/timeline', {
        'lecture_id': lectureId,
        'detail': detailed ? 'detailed' : 'concise',
        'base': [for (final chapter in chapters) chapter.j],
      }, const Duration(minutes: 4)) as Map).cast<String, dynamic>();
      final saved = jsonList(r['chapters'])
          .map((e) => Chapter((e as Map).cast<String, dynamic>()))
          .toList();
      chapters = saved;
      return saved;
    } catch (e) {
      outlineError = errorText(e);
      if (!_disposed && e is ApiError && e.status == 409) {
        await reloadTimeline();
      }
      return null;
    } finally {
      outlineBusy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> restoreOutline(
    List<Chapter> previous,
    List<Chapter> expected,
  ) async {
    try {
      await api.put('/api/lectures/$lectureId/timeline/confirmed', {
        'base': [for (final chapter in expected) chapter.j],
        'chapters': [for (final chapter in previous) chapter.j],
      });
    } finally {
      await reloadTimeline();
    }
  }

  Future<void> deleteOutline() async {
    chapters = [];
    notifyListeners();
    await api.delete('/api/lectures/$lectureId/timeline');
  }

  int chapterAt(int ms) {
    for (var i = chapters.length - 1; i >= 0; i--) {
      if (chapters[i].startMs <= ms) return i;
    }
    return chapters.isEmpty ? -1 : 0;
  }

  Future<void> reloadTranscript() async {
    try {
      final sg = jsonList(await api.get('/api/lectures/$lectureId/transcript'));
      segments = sg
          .map((e) => Segment((e as Map).cast<String, dynamic>()))
          .toList();
      notifyListeners();
    } catch (_) {
      // Do not erase the current transcript on a failed read.
    }
  }

  Future<void> reloadNotes() async {
    try {
      final ns = jsonList(
        await api.get('/api/notes', {'lecture_id': lectureId}),
      );
      notes = ns.map((e) => Note((e as Map).cast<String, dynamic>())).toList();
      notifyListeners();
    } catch (_) {
      // Preserve loaded notes until the next note event.
    }
  }

  Timer? _codecCheck;
  int _openRevision = 0;
  bool _recoverableCodecError = false, _checkingDecoder = false;

  Future<bool> _hasDecodedTracks() async {
    final player = _nativePlayer;
    if (player == null) return false;
    final native = player.platform;
    if (native is! NativePlayer) return false;
    try {
      final tracks = player.state.tracks;
      final hasVideo = tracks.video.any((t) => t.id != 'auto' && t.id != 'no');
      final hasAudio = tracks.audio.any((t) => t.id != 'auto' && t.id != 'no');
      if (!hasVideo && !hasAudio) return false;
      final videoWidth = hasVideo ? await native.getProperty('video-dec-params/w') : '';
      final sampleRate = hasAudio ? await native.getProperty('audio-params/samplerate') : '';
      return (!hasVideo || (int.tryParse(videoWidth) ?? 0) > 0) &&
          (!hasAudio || (int.tryParse(sampleRate) ?? 0) > 0);
    } catch (_) {
      return false;
    }
  }

  Future<void> _clearRecoveredCodecError(int revision) async {
    _checkingDecoder = true;
    try {
      if (await _hasDecodedTracks() && !_disposed && revision == _openRevision && _recoverableCodecError) {
        _recoverableCodecError = false;
        error = null;
        notifyListeners();
      }
    } finally {
      _checkingDecoder = false;
    }
  }

  /// Canvas media always plays its scoped asset. Only a verified course link
  /// supplies the shared transcript, bookmarks and progress record.
  Future<void> openMaterial(Source material, int at, {LinkedRecording? linked, double? speed}) async {
    duration = Duration(milliseconds: linked?.duration ?? 0);
    rate = speed ?? prefs.defaultSpeed;
    if (linked != null) {
      assert(linked.lectureId == lectureId);
      bookmarks = [...linked.bookmarks];
      chapters = linked.chapters;
      await reloadTranscript();
    }
    if (_disposed) return;
    sources = [material];
    position.value = Duration(milliseconds: at);
    buffering = false;
    notifyListeners();
  }

  Future<void> retryPlayback() => _start(_focus.request(), reopen: true);

  Future<void> _openSource(Source next) async {
    final start = position.value, speed = rate, level = volume;
    if(_switching||_disposed)return;
 final player = _nativePlayer ??= createDecoder();
    _bindMedia(player);
    video ??= attachVideo(player);
    _codecCheck?.cancel();
    _openRevision++;
    _recoverableCodecError = false;
    error = null;
    buffering = true;
    notifyListeners();
    await video?.platform.future;
    if (_disposed) return;
    await player.open(Media(next.uri, httpHeaders: next.headers,
        start: canSeek && start > Duration.zero ? start : null), play: false);
    await player.setRate(speed);
    await player.setVolume(level);
    _openedSource = next;
    buffering = false;
    notifyListeners();
  }

  Future<void> switchSource(int i) async {
    if (i < 0 || i >= sources.length) return;
    if (pipIdx == i) await setPip(null);
    sourceIdx = i;
    notifyListeners();
    if (playing) {
      await play();
    } else {
      await _focus.withOwner(this, () async {
        if (!_disposed && source != _openedSource) await _openSource(source!);
      });
    }
  }

  /// Shows a second camera in a floating window, kept in sync with the main one.
  Future<void> setPip(int? index) async {
    if (index == null || !canSeek) {
      await _focus.withOwner(this, _closePip);
      return;
    }
    if (_disposed || index < 0 || index >= sources.length || index == sourceIdx) return;
    final ticket = _ticket = _focus.request();
    await _focus.start(ticket, this, release: _releaseDecoder, play: () async {
      if (_disposed || index == pipIdx) return;
      await _closePip();
      if (_openedSource != source) await _openSource(source!);
      if (_disposed || _switching || !_focus.current(ticket)) return;
      final companion = createDecoder();
      try {
        await companion.setVolume(0);
        final output = attachVideo(companion);
        await output?.platform.future;
        final angle = sources[index];
        await companion.open(Media(angle.uri, httpHeaders: angle.headers, start: position.value), play: playing);
        await companion.setRate(rate);
        pip = companion;
        pipVideo = output;
        pipIdx = index;
        notifyListeners();
      } catch (_) {
        await companion.dispose();
        rethrow;
      }
    });
  }

  Future<void> _closePip() async {
    final companion = pip;
    if (companion == null) return;
    await companion.dispose();
    pip = null;
    pipVideo = null;
    pipIdx = null;
    notifyListeners();
  }

  DateTime _lastPipSync = DateTime(0);
  void _syncPip(Duration main) {
    final p = pip;
    if (p == null) return;
    final now = DateTime.now();
    if (now.difference(_lastPipSync) < const Duration(seconds: 2)) return;
    _lastPipSync = now;
    final drift = (p.state.position - main).inMilliseconds.abs();
    if (drift > 1200) p.seek(main);
  }

  Future<void> playRestored() async {
    if (_disposed || _switching) return;
    final at = positionMs;
    await _loadMedia(l10n.commonLocal, at, null);
    if (_disposed || _switching || sources.isEmpty) return;
    position.value = Duration(milliseconds: at);
    await play();
  }

  Future<void> openCitedTime(int ms) async {
    if (media?.transcriptOnly != true) {
      seekTo(ms);
      return;
    }
    final url = media?.sourceAt(ms);
    if (_openingSource || url == null || onOpenSource == null) return;
    _openingSource = true;
    try {
      await onOpenSource!(url);
    } finally {
      _openingSource = false;
    }
  }

  bool get canSeek => source?.local == true || media?.allowDrag != false;

  @override
  void seekTo(int ms) {
    if (!canSeek) return;
    if (media?.transcriptOnly == true) return;
    if (_starting != null) _focus.cancel(_starting);
    unawaited(seek(ms));
  }

  Future<void> _releaseDecoder() async {
    final player = _nativePlayer;
    if (player == null) return;
    await player.pause();
    _watch?.stop();
    _codecCheck?.cancel();
    _saver?.cancel();
    _openRevision++;
    await Future.wait([for (final sub in _subs) sub.cancel()]);
    _subs.clear();
    await _closePip();
    await player.dispose();
    _nativePlayer = null;
    _openedSource = null;
    video = null;
    buffering = playing = boosting = false;
    buffer.value = Duration.zero;
    notifyListeners();
    if (!_switching) await save();
  }

  Future<void> pause() {
    _focus.cancel(_ticket);
    return _focus.withOwner(this, () async => _nativePlayer?.pause());
  }

  Future<void> togglePlayback() =>
      playing || (_starting != null && _focus.current(_starting!)) ? pause() : play();

  Future<void> play({int? ticket}) => _start(ticket ?? _focus.request());
  Future<void> playFrom(int ms, {int? ticket}) => _start(ticket ?? _focus.request(), at: ms);

  Future<void> showFrameAt(int ms, {int? ticket}) =>
      _start(ticket ?? _focus.request(), at: ms, autoplay: false);

  Future<void> _start(int ticket, {int? at, bool reopen = false, bool autoplay = true}) async {
    if (_disposed || _switching || !_focus.current(ticket) || source == null) return;
    if (!canSeek) at = null;
    _ticket = _starting = ticket;
    try {
      await _focus.start(ticket, this, release: _releaseDecoder, play: () async {
        if (_disposed) return;
        final next = source!;
        if (at != null) _setPosition(at);
        if (_openedSource != next || reopen) {
          await _openSource(next);
        } else if (at != null) {
          await _nativePlayer!.seek(position.value);
        }
        if (!_disposed && _focus.current(ticket)) {
          if (autoplay) {
            await _nativePlayer!.play();
          } else {
            await _nativePlayer!.pause();
          }
        }
      });
    } catch (e) {
      if (!_disposed && _focus.current(ticket)) {
        error = e.toString();
        buffering = false;
        notifyListeners();
      }
    } finally {
      if (_starting == ticket) _starting = null;
    }
  }

  Duration _setPosition(int ms) {
    final requested = ms < 0 ? 0 : ms;
    final next = Duration(milliseconds: requested.clamp(
      0, duration.inMilliseconds > 0 ? duration.inMilliseconds : requested,
    ));
    position.value = next;
    seekEvents.value++;
    return next;
  }

  Future<void> seek(int ms) {
    if (!canSeek || media?.transcriptOnly == true) return Future.value();
    final next = _setPosition(ms);
    return _focus.withOwner(this, () async {
      await _nativePlayer?.seek(next);
      await pip?.seek(next);
    });
  }

  void seekBy(int seconds) => seekTo(positionMs + seconds * 1000);

  Future<void> setRate(double r) async {
    rate = r;
    await _nativePlayer?.setRate(r);
    notifyListeners();
  }

  void startBoost() {
    if (boosting || !playing) return;
    boosting = true;
    _nativePlayer?.setRate(prefs.boostSpeed);
    notifyListeners();
  }

  void endBoost() {
    if (!boosting) return;
    boosting = false;
    _nativePlayer?.setRate(rate);
    notifyListeners();
  }

  void setVolume(double v) {
    volume = v.clamp(0, 100);
    _nativePlayer?.setVolume(volume);
    notifyListeners();
  }

  // ---- derived lookups ----

  int slideAt(int ms) {
    if (slides.isEmpty) return -1;
    final s = ms ~/ 1000;
    var lo = 0, hi = slides.length - 1, ans = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (slides[mid].tSec <= s) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  int segmentAt(int ms) {
    if (segments.isEmpty) return -1;
    var lo = 0, hi = segments.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (segments[mid].startMs <= ms) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  String slideUrl(Slide s) => switch (s) {
    _ when s.path.isNotEmpty => api.fileUrl(s.path),
    // daemon fetches remote slides with any headers the source needs.
    _ => api.uri(
      '/api/lectures/$lectureId/slides/${s.idx}/image',
      {'token': api.token},
    ).toString(),
  };

  // ---- persistence ----

  Future<void> save() async {
    // Closing can race the periodic save. Read the latest position after the
    // previous write finishes so a late response cannot rewind the next visit.
    while (_savingPosition != null) {
      await _savingPosition;
    }
    if (lectureId.isEmpty) return;
    final ms = positionMs;
    if (ms <= 0 || (ms - _lastSaved).abs() < 2000) return;
    final write = _writePosition(ms);
    _savingPosition = write;
    try {
      await write;
    } finally {
      _savingPosition = null;
    }
  }

  Future<void> _writePosition(int ms) async {
    try {
      await api.put('/api/lectures/$lectureId/playback', {
        'position_ms': ms,
        'duration_ms': duration.inMilliseconds,
        'speed': rate,
      });
      _lastSaved = ms;
    } catch (_) {
      // Leave the previous acknowledgement intact so close can retry.
    }
  }

  Future<void> reloadSyncedState() async {
    try {
      final d = await api.get('/api/lectures/$lectureId') as Map;
      if (_disposed) return;
      bookmarks = jsonList(d['bookmarks'])
          .map((e) => Bookmark((e as Map).cast<String, dynamic>()))
          .toList();
      notifyListeners();
      await Future.wait([
        reloadNotes(),
        reloadTranscript(),
        reloadCourseware(),
      ]);
    } catch (_) {
      // Keep the prior snapshot on a failed sync refresh. No local writes depend on it.
    }
  }

  static Future<Bookmark> bookmarkAt(Api api, String lectureId, int positionMs, [String label = '']) async {
    final row = await api.post('/api/lectures/${Uri.encodeComponent(lectureId)}/bookmarks', {
      't_ms': positionMs, 'label': label,
    });
    return Bookmark((row as Map).cast<String, dynamic>());
  }

  Future<Bookmark?> addBookmark([String label = '']) async {
    try {
      final b = await bookmarkAt(api, lectureId, positionMs, label);
      bookmarks = [...bookmarks, b]..sort((a, b) => a.tMs - b.tMs);
      notifyListeners();
      return b;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteBookmark(Bookmark b) async {
    await api.delete('/api/bookmarks/${b.id}');
    if (_disposed) return;
    bookmarks = bookmarks.where((x) => x.id != b.id).toList();
    notifyListeners();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    try{await releaseForLibrarySwitch();}finally{_detachLibrary();}
    panelTab.dispose();
    seekEvents.dispose();
    position.dispose();
    buffer.dispose();
  }
}
