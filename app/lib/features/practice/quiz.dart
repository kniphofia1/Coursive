import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import 'inline_practice.dart';
import 'quiz_models.dart';

/// A practice set: in chat after the assistant writes one, under a lecture and
/// in the library. With [live] it loads the latest scores and follows changes.
class QuizCard extends StatefulWidget {
  const QuizCard({super.key, required this.quiz, this.live = false, this.dense = false, this.focusItem});
  final int? focusItem;
  final Quiz quiz;
  final bool live;

  /// One row with a compact action, for lists.
  final bool dense;

  @override
  State<QuizCard> createState() => _QuizCardState();
}

class _QuizCardState extends State<QuizCard> {
  late Quiz _quiz = widget.quiz;
  bool _gone = false;
  late bool _expanded = widget.focusItem != null;
  late int _initialItem = widget.focusItem ?? 0;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    if (!widget.live) return;
    _refresh();
    _sub = context.read<AppState>().events.listen((e) {
      if (e['type'] == 'quizzes_changed' && (e['data'] as Map?)?['id'] == _quiz.id) _refresh();
    });
  }

  @override
  void didUpdateWidget(QuizCard old) {
    super.didUpdateWidget(old);
    if (!widget.live) _quiz = widget.quiz;
    if (widget.focusItem != null && widget.focusItem != old.focusItem) {
      _initialItem = widget.focusItem!;
      _expanded = true;
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final r = await context.read<AppState>().api.get('/api/quizzes/${_quiz.id}');
      if (mounted) setState(() => _quiz = Quiz((r as Map).cast<String, dynamic>()));
    } on ApiError catch (e) {
      if (mounted && e.status == 404) setState(() => _gone = true);
    } catch (_) {
      // The cached attempt stays visible until the next quiz event.
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final q = _quiz;
    final score = _gone ? l10n.commonDeleted : (q.best == null ? l10n.quizNone : l10n.quizBestAttempts(q.best!.label, q.attempts));
    if (_expanded && !_gone) {
      return SizedBox(
        height: MediaQuery.sizeOf(context).height * .7,
        child: InlinePractice(quizId: q.id, initialItem: _initialItem, onClose: () {
          setState(() => _expanded = false);
          unawaited(_refresh());
        }),
      );
    }
    final start = _gone ? null : () => setState(() => _expanded = true);
    final icon = Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: cs.surfaceContainerLowest.withValues(alpha: 0.7), shape: BoxShape.circle),
      child: Icon(Icons.quiz_outlined, size: 20, color: cs.onTertiaryContainer),
    );
    final texts = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(q.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: tt.titleSmall?.copyWith(color: cs.onTertiaryContainer)),
      const SizedBox(height: 2),
      Text(q.meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: tt.bodySmall?.copyWith(color: cs.onTertiaryContainer.withValues(alpha: 0.8))),
      Text(score, style: tt.labelMedium?.copyWith(color: cs.onTertiaryContainer, fontFeatures: const [FontFeature.tabularFigures()])),
    ]);
    return Material(
      color: cs.tertiaryContainer,
      borderRadius: Corners.all(Corners.lg),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: start,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.md, Space.md),
          child: widget.dense
              ? Row(children: [icon, const SizedBox(width: Space.md), Expanded(child: texts), const Icon(Icons.chevron_right_rounded)])
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [icon, const SizedBox(width: Space.md), Expanded(child: texts)]),
                  const SizedBox(height: Space.md),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: cs.tertiary, foregroundColor: cs.onTertiary),
                      onPressed: start,
                      child: Text(q.attempts == 0 ? l10n.quizStart : l10n.quizAgain),
                    ),
                  ),
                ]),
        ),
      ),
    );
  }
}

/// The practice sets of one lecture (or all, with an empty id), newest first.
class QuizList extends StatefulWidget {
  const QuizList({super.key, this.lectureId = '', this.empty, this.header, this.columns = 1});
  final String lectureId;
  final Widget? empty;

  /// Shown above the list only when there are sets.
  final Widget? header;
  final int columns;
  @override
  State<QuizList> createState() => _QuizListState();
}

class _QuizListState extends State<QuizList> {
  List<Quiz>? _quizzes;
  StreamSubscription? _sub;

  @override
  void initState() {
    super.initState();
    _load();
    _sub = context.read<AppState>().events.listen((e) {
      if (e['type'] == 'quizzes_changed') _load();
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = jsonList(await context.read<AppState>().api.get('/api/quizzes', {if (widget.lectureId.isNotEmpty) 'lecture_id': widget.lectureId}));
      if (mounted) setState(() => _quizzes = [for (final q in r) Quiz((q as Map).cast<String, dynamic>())]);
    } catch (_) {
      // This optional lecture section stays hidden until the next quiz event.
    }
  }

  @override
  Widget build(BuildContext context) {
    final qs = _quizzes;
    if (qs == null) return const SizedBox.shrink();
    if (qs.isEmpty) return widget.empty ?? const SizedBox.shrink();
    final list = LayoutBuilder(builder: (context, c) {
      final cols = widget.columns;
      final w = (c.maxWidth - Space.md * (cols - 1)) / cols;
      return Wrap(spacing: Space.md, runSpacing: Space.sm, children: [
        for (final q in qs) SizedBox(width: w, child: QuizCard(key: ValueKey(q.id), quiz: q, dense: true)),
      ]);
    });
    return widget.header == null ? list : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [widget.header!, list]);
  }
}

/// Asks the assistant for a practice set on a lecture: count, difficulty and
/// an optional focus. [onAsk] receives the prompt.
Future<void> showQuizSheet(BuildContext context, {required String lectureId, required ValueChanged<String> onAsk}) => showModalBottomSheet(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => _QuizSheet(lectureId: lectureId, onAsk: onAsk),
    );

class _QuizSheet extends StatefulWidget {
  const _QuizSheet({required this.lectureId, required this.onAsk});
  final String lectureId;
  final ValueChanged<String> onAsk;
  @override
  State<_QuizSheet> createState() => _QuizSheetState();
}

class _QuizSheetState extends State<_QuizSheet> {
  int _count = 10;
  String _difficulty = 'medium';
  final _focus = TextEditingController();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  String get prompt {
    final f = _focus.text.trim();
    return l10n.promptCreateQuiz(widget.lectureId, _count, difficultyLabel(_difficulty), f.isEmpty ? l10n.quizFocusAll : l10n.quizFocusOn(f));
  }

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    Widget label(String t) => Padding(padding: const EdgeInsets.only(bottom: Space.sm), child: Text(t, style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)));
    return Padding(
      padding: EdgeInsets.fromLTRB(Space.xl, 0, Space.xl, Space.xl + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l10n.quizCreateTitle, style: tt.titleLarge),
        const SizedBox(height: Space.xs),
        Text(l10n.quizCreateHint, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
        const SizedBox(height: Space.xl),
        label(l10n.quizSize),
        SegmentedButton<int>(
          showSelectedIcon: false,
          segments: [for (final n in const [5, 10, 15]) ButtonSegment(value: n, label: Text(l10n.quizQuestions(n)))],
          selected: {_count},
          onSelectionChanged: (v) => setState(() => _count = v.first),
        ),
        const SizedBox(height: Space.lg),
        label(l10n.quizDifficulty),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: [for (final d in const ['easy', 'medium', 'hard']) ButtonSegment(value: d, label: Text(difficultyLabel(d)))],
          selected: {_difficulty},
          onSelectionChanged: (v) => setState(() => _difficulty = v.first),
        ),
        const SizedBox(height: Space.lg),
        TextField(
          controller: _focus,
          decoration: InputDecoration(labelText: l10n.quizFocus, hintText: l10n.quizFocusHint, border: OutlineInputBorder()),
        ),
        const SizedBox(height: Space.xl),
        FilledButton.icon(
          onPressed: () {
            Navigator.pop(context);
            widget.onAsk(prompt);
          },
          icon: const Icon(Icons.auto_awesome_outlined),
          label: Text(l10n.quizCreate),
        ),
      ]),
    );
  }
}
