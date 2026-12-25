import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../../widgets/reading_selection_menu.dart';
import '../schedule/schedule_store.dart';
import '../schedule/schedule_kind.dart';
import '../schedule/schedule_widgets.dart';
import 'lecture_player.dart';
import 'transcript_review.dart';
import '../practice/quiz.dart';
import '../../l10n/l10n.dart';

class PlayerTranscriptTab extends StatefulWidget {
  const PlayerTranscriptTab({super.key, required this.ctl, this.onAsk});
  final LecturePlayer ctl;
  final ValueChanged<String>? onAsk;
  @override
  State<PlayerTranscriptTab> createState() => _TranscriptTabState();
}

class _TranscriptTabState extends State<PlayerTranscriptTab>
    with AutomaticKeepAliveClientMixin {
  final _scroll = ScrollController();
  final _q = TextEditingController();
  final _keys = <int, GlobalKey>{};
  int _current = -1;
  bool _follow = true;
  bool _showReview = true;
  Map<String, dynamic> _review = {};
  DateTime _userScrolled = DateTime(0);

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    widget.ctl.position.addListener(_onPos);
  }

  @override
  void dispose() {
    widget.ctl.position.removeListener(_onPos);
    _scroll.dispose();
    _q.dispose();
    super.dispose();
  }

  void _onPos() {
    final i = widget.ctl.segmentAt(widget.ctl.positionMs);
    if (i == _current) return;
    setState(() => _current = i);
    if (!_follow ||
        i < 0 ||
        _q.text.isNotEmpty ||
        DateTime.now().difference(_userScrolled) < const Duration(seconds: 5)) {
      return;
    }
    _reveal(i);
  }

  void _reveal(int i) {
    final ctx = _keys[i]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.3,
        duration: Motion.long2,
        curve: Motion.emphasized,
      );
      return;
    }
    if (!_scroll.hasClients) return;
    // Not built yet: jump near it by estimate, then align precisely.
    final est = (i * 52.0).clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.jumpTo(est);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _keys[i]?.currentContext;
      if (c != null) Scrollable.ensureVisible(c, alignment: 0.3);
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ctl = widget.ctl;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    if (ctl.segments.isEmpty) {
      return EmptyState(
        icon: Icons.subject_rounded,
        title: l10n.transcriptEmpty,
        body: l10n.transcriptEmptyBody,
        action: FilledButton.tonalIcon(
          onPressed: () async {
            await context.read<AppState>().enqueue(
              [ctl.lectureId],
              ['transcript'],
            );
            if (context.mounted) showToast(context, l10n.asrQueuedShowLater);
          },
          icon: const Icon(Icons.auto_awesome_outlined),
          label: Text(l10n.asrStart),
        ),
      );
    }
    final q = _q.text.trim();
    final marks = <int, List<ScheduleItem>>{};
    for (final it in context.watch<ScheduleStore>().forLecture(ctl.lectureId)) {
      if (it.tMs < 0) continue;
      final i = ctl.segmentAt(it.tMs);
      if (i >= 0) (marks[i] ??= []).add(it);
    }
    // Index of the segment that opens each chapter.
    final heads = <int, Chapter>{};
    if (q.isEmpty) {
      var seg = 0;
      for (final c in ctl.chapters) {
        while (seg < ctl.segments.length &&
            ctl.segments[seg].endMs <= c.startMs) {
          seg++;
        }
        if (seg < ctl.segments.length) heads.putIfAbsent(seg, () => c);
      }
    }
    final idx = <int>[
      for (var i = 0; i < ctl.segments.length; i++)
        if (q.isEmpty || ctl.segments[i].text.contains(q)) i,
    ];
    return Column(
      children: [
        TranscriptReviewBar(
          lectureId: ctl.lectureId,
          call: ctl.api.call,
          onChanged: (r, visible) {
            if (mounted) {
              setState(() {
                _review = r;
                _showReview = visible;
              });
            }
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.sm, 0),
          child: Row(
            children: [
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: TextField(
                    controller: _q,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: l10n.transcriptFindHint,
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      contentPadding: EdgeInsets.zero,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Corners.full),
                        borderSide: BorderSide.none,
                      ),
                      suffixText: q.isEmpty
                          ? null
                          : l10n.transcriptMatches(idx.length),
                    ),
                  ),
                ),
              ),
              IconButton(
                tooltip: _follow
                    ? l10n.transcriptFollowOn
                    : l10n.transcriptFollowOff,
                isSelected: _follow,
                onPressed: () {
                  setState(() => _follow = !_follow);
                  if (_follow && _current >= 0) _reveal(_current);
                },
                icon: const Icon(Icons.my_location_outlined),
                selectedIcon: const Icon(Icons.my_location_rounded),
              ),
              MenuAnchor(
                menuChildren: [
                  MenuItemButton(
                    leadingIcon: const Icon(Icons.copy_rounded),
                    onPressed: () {
                      Clipboard.setData(
                        ClipboardData(
                          text: ctl.segments
                              .map((s) => '[${fmtClock(s.startMs)}] ${s.text}')
                              .join('\n'),
                        ),
                      );
                      showToast(
                        context,
                        l10n.transcriptCopied,
                        kind: ToastKind.success,
                      );
                    },
                    child: Text(l10n.transcriptCopyAll),
                  ),
                  if (widget.onAsk != null) ...[
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.auto_awesome_outlined),
                      onPressed: () => widget.onAsk!(l10n.promptNotes),
                      child: Text(l10n.panelAskNotes),
                    ),
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.quiz_outlined),
                      onPressed: () => showQuizSheet(
                        context,
                        lectureId: ctl.lectureId,
                        onAsk: widget.onAsk!,
                      ),
                      child: Text(l10n.panelQuizMore),
                    ),
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.summarize_outlined),
                      onPressed: () =>
                          widget.onAsk!(l10n.promptSummarizeRecent),
                      child: Text(l10n.panelSummarizeRecent),
                    ),
                  ],
                ],
                builder: (context, m, _) => IconButton(
                  onPressed: () => m.isOpen ? m.close() : m.open(),
                  icon: const Icon(Icons.more_vert_rounded),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<UserScrollNotification>(
            onNotification: (_) {
              _userScrolled = DateTime.now();
              return false;
            },
            child: SelectionArea(
              contextMenuBuilder: readingSelectionMenu,
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(
                  Space.sm,
                  Space.sm,
                  Space.sm,
                  Space.xxl,
                ),
                itemCount: idx.length,
                itemBuilder: (context, k) {
                  final i = idx[k];
                  final s = ctl.segments[i];
                  final on = i == _current;
                  final head = heads[i];
                  final row = KeyedSubtree(
                    key: _keys.putIfAbsent(i, GlobalKey.new),
                    child: AnimatedContainer(
                      duration: Motion.durationOf(context, Motion.medium1),
                      curve: Motion.emphasized,
                      margin: const EdgeInsets.only(bottom: 2),
                      decoration: BoxDecoration(
                        color: on ? cs.secondaryContainer : Colors.transparent,
                        borderRadius: BorderRadius.circular(Corners.md),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(Corners.md),
                        onTap: () => ctl.openCitedTime(s.startMs),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.sm,
                            vertical: 6,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: 52,
                                child: Text(
                                  fmtClock(s.startMs),
                                  style: tt.labelSmall?.copyWith(
                                    color: on
                                        ? cs.onSecondaryContainer
                                        : cs.primary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                    height: 1.9,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    ReviewedTranscriptText(
                                      text: s.text,
                                      query: q,
                                      style: tt.bodyMedium!.copyWith(
                                        height: 1.55,
                                        color: on
                                            ? cs.onSecondaryContainer
                                            : cs.onSurface,
                                      ),
                                      suggestions:
                                          !_showReview ||
                                              _review['stale'] == true
                                          ? []
                                          : ((_review['suggestions']
                                                        as List?) ??
                                                    [])
                                                .where(
                                                  (a) => a['segment'] == s.idx,
                                                )
                                                .map(
                                                  (a) => (a as Map)
                                                      .cast<String, dynamic>(),
                                                )
                                                .toList(),
                                      onDismiss: (id) async {
                                        final r = await ctl.api
                                            .dismissTranscriptSuggestion(
                                              ctl.lectureId,
                                              id,
                                            );
                                        if (mounted) {
                                          setState(
                                            () => _review = (r as Map)
                                                .cast<String, dynamic>(),
                                          );
                                        }
                                      },
                                    ),
                                    for (final it
                                        in marks[i] ?? const <ScheduleItem>[])
                                      _MarkChip(item: it),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                  if (head == null) return row;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ChapterHeader(
                        chapter: head,
                        first: i == 0,
                        onTap: () => ctl.panelTab.value = 'outline',
                      ),
                      row,
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Chapter title woven into the transcript.
class _ChapterHeader extends StatelessWidget {
  const _ChapterHeader({
    required this.chapter,
    required this.first,
    required this.onTap,
  });
  final Chapter chapter;
  final bool first;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Space.sm,
        first ? Space.xs : Space.lg,
        Space.sm,
        Space.xs,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(Corners.sm),
        onTap: onTap,
        child: Row(
          children: [
            Text(
              '${chapter.idx + 1}'.padLeft(2, '0'),
              style: tt.labelMedium?.copyWith(
                color: cs.primary,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Text(
                chapter.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.titleSmall?.copyWith(color: cs.primary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A schedule item the teacher mentioned at this line.
class _MarkChip extends StatelessWidget {
  const _MarkChip({required this.item});
  final ScheduleItem item;
  @override
  Widget build(BuildContext context) {
    final st = KindStyle.of(context, item.kind);
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xs, bottom: 2),
      child: Material(
        color: st.container,
        shape: const StadiumBorder(),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: () => showScheduleEditor(context, item: item),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 3, 10, 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  item.done ? Icons.check_rounded : st.icon,
                  size: 14,
                  color: st.onContainer,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '${st.label} · ${item.title} · ${fmtDue(item)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: tt.labelSmall?.copyWith(color: st.onContainer),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- notes
