import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../courses/download_sheet.dart';
import 'lecture_player.dart';
import '../../l10n/l10n.dart';

class PlayerSlidesTab extends StatefulWidget {
  const PlayerSlidesTab({super.key, required this.ctl});
  final LecturePlayer ctl;
  @override
  State<PlayerSlidesTab> createState() => _SlidesTabState();
}

class _SlidesTabState extends State<PlayerSlidesTab>
    with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  bool _keyOnly = true;
  int _current = -1;
  double _extent = 200;
  DateTime _userScrolled = DateTime(0);

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.ctl.position.addListener(_onPos);
    widget.ctl.seekEvents.addListener(_onSeek);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onPos();
    });
  }

  @override
  void dispose() {
    widget.ctl.seekEvents.removeListener(_onSeek);
    widget.ctl.position.removeListener(_onPos);
    _scroll.dispose();
    super.dispose();
  }

  List<Slide> get _list => _keyOnly && widget.ctl.slides.any((s) => s.isKey)
      ? widget.ctl.slides.where((s) => s.isKey).toList()
      : widget.ctl.slides;

  int _indexAt(int ms) {
    final l = _list;
    var ans = -1;
    for (var i = 0; i < l.length; i++) {
      if (l[i].tSec * 1000 <= ms) {
        ans = i;
      } else {
        break;
      }
    }
    return ans;
  }

  void _onSeek() {
    _userScrolled = DateTime(0);
    _onPos(force: true);
  }

  void _onPos({bool force = false}) {
    final i = _indexAt(widget.ctl.positionMs);
    if (!force && i == _current) return;
    setState(() => _current = i);
    final follow = context.read<UiPrefs>().slideFollow;
    if (follow &&
        i >= 0 &&
        _scroll.hasClients &&
        DateTime.now().difference(_userScrolled) > const Duration(seconds: 4)) {
      final target = (i * _extent - _scroll.position.viewportDimension * 0.3)
          .clamp(0.0, _scroll.position.maxScrollExtent);
      _scroll.animateTo(
        target,
        duration: Motion.long2,
        curve: Motion.emphasized,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ctl = widget.ctl;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final prefs = context.watch<UiPrefs>();
    final list = _list;
    if (ctl.slides.isEmpty) {
      return EmptyState(
        icon: Icons.slideshow_outlined,
        title: l10n.slidesEmpty,
        body: l10n.slidesEmptyBody,
      );
    }
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, 0),
          child: Row(
            children: [
              // Without page-change marks there is nothing to filter.
              if (ctl.slides.any((s) => s.isKey)) ...[
                FilterChip(
                  label: Text(l10n.slidesPageOnly),
                  selected: _keyOnly,
                  onSelected: (v) => setState(() => _keyOnly = v),
                ),
                const SizedBox(width: Space.sm),
              ],
              FilterChip(
                label: Text(l10n.slidesFollow),
                selected: prefs.slideFollow,
                onSelected: (v) => prefs.update((p) => p.slideFollow = v),
              ),
              const Spacer(),
              if (!ctl.slides.any((s) => s.path.isNotEmpty))
                IconButton(
                  tooltip: l10n.slidesDownload,
                  onPressed: () => showDownloadSheet(context, [
                    ctl.lectureId,
                  ], title: ctl.lecture?.shortTitle),
                  icon: const Icon(Icons.download_outlined),
                ),
            ],
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, c) {
              final w = c.maxWidth - Space.md * 2;
              _extent = w * 9 / 16 + 34 + Space.md;
              return NotificationListener<UserScrollNotification>(
                onNotification: (_) {
                  _userScrolled = DateTime.now();
                  return false;
                },
                child: ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.all(Space.md),
                  itemExtent: _extent,
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final s = list[i];
                    final on = i == _current;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: Space.md),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(Corners.lg),
                        onTap: () => ctl.seekTo(s.tSec * 1000),
                        onDoubleTap: () => _openViewer(context, list, i),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            AnimatedContainer(
                              duration: Motion.durationOf(
                                context,
                                Motion.medium2,
                              ),
                              curve: Motion.emphasized,
                              padding: EdgeInsets.all(on ? 3 : 0),
                              decoration: BoxDecoration(
                                color: on ? cs.primary : Colors.transparent,
                                borderRadius: BorderRadius.circular(Corners.lg),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  on ? Corners.md : Corners.lg,
                                ),
                                child: AspectRatio(
                                  aspectRatio: 16 / 9,
                                  child: Image.network(
                                    ctl.slideUrl(s),
                                    headers: ctl.media?.headers,
                                    fit: BoxFit.cover,
                                    cacheWidth:
                                        (w *
                                                MediaQuery.devicePixelRatioOf(
                                                  context,
                                                ))
                                            .round(),
                                    frameBuilder: (_, child, frame, sync) =>
                                        AnimatedOpacity(
                                          opacity: frame == null && !sync
                                              ? 0
                                              : 1,
                                          duration: Motion.durationOf(
                                            context,
                                            Motion.medium1,
                                          ),
                                          child: child,
                                        ),
                                    errorBuilder: (_, _, _) => ColoredBox(
                                      color: cs.surfaceContainerHighest,
                                      child: const Icon(
                                        Icons.broken_image_outlined,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Row(
                              children: [
                                Text(
                                  l10n.slidesIndex(s.idx),
                                  style: tt.labelMedium?.copyWith(
                                    color: on
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                  ),
                                ),
                                const Spacer(),
                                Text(
                                  fmtClock(s.tSec * 1000),
                                  style: tt.labelMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  void _openViewer(BuildContext context, List<Slide> list, int start) {
    final ctl = widget.ctl;
    final page = PageController(initialPage: start);
    var cur = start;
    showDialog(
      context: context,
      useRootNavigator: true,
      barrierColor: Colors.black87,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowRight): () => page
                .nextPage(duration: Motion.medium2, curve: Motion.emphasized),
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                page.previousPage(
                  duration: Motion.medium2,
                  curve: Motion.emphasized,
                ),
          },
          child: Focus(
            autofocus: true,
            child: Dialog.fullscreen(
              backgroundColor: Colors.transparent,
              child: Stack(
                children: [
                  PageView.builder(
                    controller: page,
                    itemCount: list.length,
                    onPageChanged: (i) => set(() => cur = i),
                    itemBuilder: (_, i) => InteractiveViewer(
                      maxScale: 5,
                      child: Center(
                        child: Image.network(
                          ctl.slideUrl(list[i]),
                          headers: ctl.media?.headers,
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: Space.lg,
                    right: Space.lg,
                    child: IconButton.filledTonal(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                  Positioned(
                    bottom: Space.xl,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton.filledTonal(
                            onPressed: () => page.previousPage(
                              duration: Motion.medium2,
                              curve: Motion.emphasized,
                            ),
                            icon: const Icon(Icons.chevron_left_rounded),
                          ),
                          const SizedBox(width: Space.md),
                          FilledButton.icon(
                            onPressed: () {
                              ctl.seekTo(list[cur].tSec * 1000);
                              Navigator.pop(context);
                            },
                            icon: const Icon(Icons.play_arrow_rounded),
                            label: Text(
                              l10n.slidesPosition(
                                cur + 1,
                                list.length,
                                fmtClock(list[cur].tSec * 1000),
                              ),
                            ),
                          ),
                          const SizedBox(width: Space.md),
                          IconButton.filledTonal(
                            onPressed: () => page.nextPage(
                              duration: Motion.medium2,
                              curve: Motion.emphasized,
                            ),
                            icon: const Icon(Icons.chevron_right_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- transcript
