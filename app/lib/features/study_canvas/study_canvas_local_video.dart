import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../player/lecture_player.dart';
import '../player/playback_focus.dart';
import '../player/player_view.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

typedef CanvasVideoPlayerBuilder = LecturePlayer Function({
  required Api api,
  required String lectureId,
  required UiPrefs prefs,
});

class CanvasLocalVideo extends StatefulWidget {
  const CanvasLocalVideo({
    super.key,
    required this.url,
    required this.initialMs,
    required this.prepare,
    required this.linked,
    required this.rate,
    required this.onRate,
    required this.focused,
    required this.onReady,
    required this.api,
    required this.title,
    this.onUnavailable,
    this.posterUrl,
    required this.onPosition,
  });
  final String url, title;
  final VoidCallback? onUnavailable;
  final String? posterUrl;
  final Api api;
  final int? initialMs;
  final double? rate;
  final ValueChanged<double> onRate;
  final Future<LinkedRecording?> Function() linked;
  final VoidCallback onReady;
  final bool focused;
  final Future<bool> Function() prepare;
  final ValueChanged<int> onPosition;
  @override
  State<CanvasLocalVideo> createState() => CanvasLocalVideoState();
}

class CanvasLocalVideoState extends State<CanvasLocalVideo> {
  LecturePlayer? session;
  void _positionChanged() => widget.onPosition(session!.positionMs);
  bool _failed = false, _fullscreen = false;
  Future<bool>? _ready;
  bool get isPlaying => session?.playing == true;
  int? get positionMs => session?.positionMs;

  @override
  void initState() {
    super.initState();
    _ensureOpen();
  }

  Future<bool> _ensureOpen() => _ready ??= _open();
  Future<bool> _open() async {
    try {
      if (!await widget.prepare()) throw const FormatException('Save failed');
      if (!mounted) return false;
      final prefs = context.read<UiPrefs?>() ?? await UiPrefs.load();
      if (!mounted) return false;
      final linked = await widget.linked();
      if (!mounted) return false;
      final create = context.read<CanvasVideoPlayerBuilder?>() ?? LecturePlayer.new;
      final ctl = session = create(api: widget.api, lectureId: linked?.lectureId ?? '', prefs: prefs);
      ctl.position.addListener(_positionChanged);
      await ctl.openMaterial(
        Source(label: widget.title, uri: widget.url, local: true),
        widget.initialMs ?? linked?.position ?? 0,
        linked: linked,
        speed: widget.rate,
      );
      if (mounted) {
        setState(() {});
        widget.onReady();
      }
      return mounted && !_failed;
    } catch (_) {
      if (mounted) setState(() => _failed = true);
      return false;
    }
  }

  Future<void> pause() async => session?.pause();

  Future<bool> play({int? ticket, int? at}) async {
    final request = ticket ?? PlaybackFocus.instance.request();
    if (!await _ensureOpen() || !mounted || !PlaybackFocus.instance.current(request)) {
      return false;
    }
    if (at == null) {
      await session?.play(ticket: request);
    } else {
      await session?.playFrom(at, ticket: request);
    }
    return session?.error == null;
  }

  Future<void> seekPaused(int ms, {required int ticket}) async {
    if (await _ensureOpen() && mounted && PlaybackFocus.instance.current(ticket)) {
      await session!.showFrameAt(ms, ticket: ticket);
    }
  }

  @override
  void dispose() {
    if (session case final ctl?) {
      ctl.position.removeListener(_positionChanged);
      widget.onRate(ctl.rate);
      unawaited(ctl.close());
    }
    super.dispose();
  }

  Future<void> _openFullscreen() async {
    if (_fullscreen || session == null) return;
    setState(() => _fullscreen = true);
    try {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (route) => Scaffold(
            backgroundColor: Colors.black,
            body: PlayerView(
              ctl: session!,
              posterUrl: widget.posterUrl,
              fullscreen: true,
              onBack: () => Navigator.pop(route),
              onFullscreen: () => Navigator.pop(route),
            ),
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _fullscreen = false);
    }
  }

  @override
  Widget build(BuildContext context) => !_failed
      ? session == null || _fullscreen
            ? const SizedBox.shrink()
            : widget.focused
            ? CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.keyK): () => session!.togglePlayback(),
                  const SingleActivator(LogicalKeyboardKey.space): () => session!.togglePlayback(),
                  const SingleActivator(LogicalKeyboardKey.keyF): _openFullscreen,
                },
                child: Focus(
                  autofocus: true,
                  child: PlayerView(
                    ctl: session!,
                    posterUrl: widget.posterUrl,
                    fullscreen: false,
                    onBack: null,
                    onFullscreen: _openFullscreen,
                  ),
                ),
              )
            : PlayerView(
                ctl: session!,
                posterUrl: widget.posterUrl,
                embedded: true,
                fullscreen: false,
                onBack: null,
                onFullscreen: _openFullscreen,
              )
      : Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.studyVideoUnavailable),
              if (widget.onUnavailable != null)
                TextButton(
                  onPressed: widget.onUnavailable,
                  child: Text(l10n.studyShelfTranscript),
                ),
            ],
          ),
        );
}
