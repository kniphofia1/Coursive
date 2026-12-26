import 'package:flutter/material.dart';

import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'lecture_player.dart';

const kSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];

String speedLabel(double speed) {
  if (speed == speed.truncateToDouble()) return '${speed.toStringAsFixed(1)}×';
  final fixed = speed.toStringAsFixed(2);
  return '${fixed.endsWith('0') ? fixed.substring(0, fixed.length - 1) : fixed}×';
}

Widget recordingTime(int position, int duration) => Text(
  '${fmtClock(position)}  /  ${duration > 0 ? fmtClock(duration) : '—'}',
  style: const TextStyle(color: Colors.white, fontFeatures: [FontFeature.tabularFigures()]),
);

class RecordingControls extends StatelessWidget {
  const RecordingControls({
    super.key,
    required this.track,
    required this.clock,
    required this.playing,
    required this.onPlay,
    required this.rate,
    required this.onRate,
    required this.fullscreen,
    required this.onFullscreen,
    this.captions,
    this.onCaptions,
    this.onBookmark,
    this.onMenuOpen,
    this.onMenuClose,
    this.extra = const [],
  });
  final Widget track, clock;
  final List<Widget> extra;
  final bool playing, fullscreen;
  final bool? captions;
  final double rate;
  final ValueChanged<double> onRate;
  final VoidCallback onPlay, onFullscreen;
  final VoidCallback? onCaptions, onBookmark, onMenuOpen, onMenuClose;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      track,
      const SizedBox(height: Space.xs),
      LayoutBuilder(
        builder: (_, bounds) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: bounds.maxWidth),
            child: IconTheme(
              data: const IconThemeData(color: Colors.white),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      _PlayButton(playing: playing, onPressed: onPlay),
                      if (bounds.maxWidth >= 730) ...extra,
                      const SizedBox(width: Space.sm),
                      clock,
                    ],
                  ),
                  Row(
                    children: [
                      MenuAnchor(
                        onOpen: onMenuOpen,
                        onClose: onMenuClose,
                        menuChildren: [
                          for (final speed in kSpeeds)
                            MenuItemButton(
                              onPressed: () => onRate(speed),
                              leadingIcon: Icon((speed - rate).abs() < 0.01 ? Icons.check_rounded : null),
                              child: Text(speedLabel(speed)),
                            ),
                        ],
                        builder: (_, menu, _) => Tooltip(
                          message: l10n.playerSpeedTooltip,
                          child: TextButton(
                            onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: Colors.white.withValues(alpha: 0.14),
                              shape: const StadiumBorder(),
                            ),
                            child: Text(speedLabel(rate)),
                          ),
                        ),
                      ),
                      if (captions case final enabled?)
                        IconButton(
                          tooltip: l10n.playerSubtitlesTooltip,
                          onPressed: onCaptions,
                          icon: Icon(
                            enabled ? Icons.closed_caption_rounded : Icons.closed_caption_off_outlined,
                          ),
                        ),
                      if (onBookmark != null)
                        IconButton(
                          tooltip: l10n.playerBookmarkTooltip,
                          onPressed: onBookmark,
                          icon: const Icon(Icons.bookmark_add_outlined),
                        ),
                      IconButton(
                        tooltip: fullscreen ? l10n.playerExitFullscreen : l10n.playerFullscreen,
                        onPressed: onFullscreen,
                        icon: Icon(fullscreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class VolumeControl extends StatefulWidget {
  const VolumeControl({super.key, required this.ctl});
  final LecturePlayer ctl;
  @override
  State<VolumeControl> createState() => _VolumeControlState();
}

class _VolumeControlState extends State<VolumeControl> {
  bool _hover = false;
  double _before = 100;
  @override
  Widget build(BuildContext context) {
    final v = widget.ctl.volume;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.playerMute,
            color: Colors.white,
            onPressed: () {
              if (v > 0) {
                _before = v;
                widget.ctl.setVolume(0);
              } else {
                widget.ctl.setVolume(_before);
              }
            },
            icon: Icon(
              v == 0
                  ? Icons.volume_off_rounded
                  : v < 50
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded,
            ),
          ),
          AnimatedContainer(
            duration: Motion.durationOf(context, Motion.medium1),
            curve: Motion.emphasized,
            width: _hover ? 96 : 0,
            height: kMinInteractiveDimension,
            // Slider keeps a value-indicator overlay even at zero width. Its
            // accessibility parent disappears when clipped on desktop.
            child: LayoutBuilder(
              builder: (context, bounds) {
                if (bounds.maxWidth < kMinInteractiveDimension) {
                  return const SizedBox.shrink();
                }
                return SliderTheme(
                  data: SliderTheme.of(context)
                      .copyWith(trackHeight: 4, overlayShape: SliderComponentShape.noOverlay),
                  child: Slider(value: v.clamp(0, 100), max: 100, onChanged: widget.ctl.setVolume),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Play/pause that morphs: a circle while paused, a rounded square while
/// playing (M3 Expressive shape morph).
class _PlayButton extends StatelessWidget {
  const _PlayButton({required this.playing, required this.onPressed});
  final bool playing;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(playing ? 14 : 24);
    return Tooltip(
      message: playing ? l10n.playerPauseTooltip : l10n.playerPlayTooltip,
      child: AnimatedContainer(
        duration: Motion.durationOf(context, Motion.medium2),
        curve: Motion.emphasized,
        width: 48,
        height: 48,
        decoration: BoxDecoration(color: Colors.white, borderRadius: r),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: r,
            onTap: onPressed,
            child: AnimatedSwitcher(
              duration: Motion.durationOf(context, Motion.short4),
              transitionBuilder: (c, a) => ScaleTransition(
                scale: Tween(begin: 0.6, end: 1.0).animate(a),
                child: FadeTransition(opacity: a, child: c),
              ),
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                key: ValueKey(playing),
                size: 28,
                color: Colors.black87,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
