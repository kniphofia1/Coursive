import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../fabric_chrome.dart';
import '../fabric_context.dart';
import '../fabric_parser.dart';

Widget fabricCheck(BuildContext context, FabricBinding view) {
  final questions = fabricQuestions(view.block).take(3).toList();
  if (questions.isEmpty) return view.markdown(view.block.body);
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < questions.length; i++) ...[
        if (i > 0) const SizedBox(height: Space.lg),
        _question(context, view, i, questions[i], questions.length > 1),
      ],
    ],
  );
}

Widget _question(
  BuildContext context,
  FabricBinding view,
  int i,
  FabricQuestion q,
  bool numbered,
) {
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final key = 'pick$i';
  final pick = view.read(key);
  final options = q.choices;
  final selected = int.tryParse(pick ?? '');
  bool right(int j) =>
      q.correct == null ? q.answer == options[j] : q.correct == j;
  final graded = pick != null && q.answer.isNotEmpty;
  final correct = options.isEmpty
      ? pick?.trim().toLowerCase() == q.answer.toLowerCase()
      : selected != null &&
            selected >= 0 &&
            selected < options.length &&
            right(selected);
  final verdict = correct ? cs.primary : cs.error;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (numbered) ...[
            Container(
              width: 22,
              height: 22,
              margin: const EdgeInsets.only(top: Space.xxs),
              alignment: Alignment.center,
              decoration: ShapeDecoration(
                color: cs.tertiaryContainer,
                shape: const CircleBorder(),
              ),
              child: Text(
                '${i + 1}',
                style: fabricFigures(
                  theme.textTheme.labelSmall!.copyWith(
                    color: cs.onTertiaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Space.sm),
          ],
          Expanded(
            child: view.markdown(
              q.prompt,
              style: const TextStyle(fontWeight: FontWeight.w600, height: 1.45),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.sm),
      if (options.isEmpty && q.answer.isNotEmpty)
        _FreeAnswer(
          initial: pick ?? '',
          onSubmit: (v) => view.set(key, v.trim()),
        )
      else
        for (var j = 0; j < options.length; j++)
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs + Space.xxs),
            child: _Option(
              letter: String.fromCharCode(65 + j % 26),
              picked: pick == '$j',
              state: !graded
                  ? null
                  : pick == '$j'
                  ? right(j)
                  : (!correct && right(j) ? true : null),
              onTap: () => view.set(key, '$j'),
              child: view.markdown(
                options[j],
                style: const TextStyle(height: 1.45),
              ),
            ),
          ),
      if (graded)
        Container(
          margin: const EdgeInsets.only(top: Space.xs),
          padding: const EdgeInsets.all(Space.md),
          decoration: ShapeDecoration(
            color: verdict.withValues(alpha: .09),
            shape: RoundedSuperellipseBorder(
              borderRadius: Corners.all(Corners.md),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    correct
                        ? Icons.check_circle_rounded
                        : Icons.lightbulb_rounded,
                    size: 18,
                    color: verdict,
                  ),
                  const SizedBox(width: Space.sm),
                  Text(
                    correct ? l10n.fabricCorrect : l10n.fabricIncorrect,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: verdict,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              // A choice question already marks the right option above.
              if (!correct && options.isEmpty) ...[
                const SizedBox(height: Space.xs),
                view.markdown(q.answer, selectable: false),
              ],
              if (q.why.isNotEmpty) ...[
                const SizedBox(height: Space.xs),
                view.markdown(q.why),
              ],
            ],
          ),
        ),
    ],
  );
}

class _Option extends StatelessWidget {
  const _Option({
    required this.letter,
    required this.picked,
    required this.state,
    required this.onTap,
    required this.child,
  });
  final String letter;
  final bool picked;

  /// true: the right answer; false: a wrong pick; null: not graded.
  final bool? state;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final accent = switch (state) {
      true => cs.primary,
      false => cs.error,
      null => picked ? cs.secondary : null,
    };
    final filled = picked || state == false;
    return Material(
      color: picked
          ? (accent ?? cs.secondary).withValues(alpha: .1)
          : Colors.transparent,
      shape: RoundedSuperellipseBorder(
        borderRadius: Corners.all(Corners.md),
        side: BorderSide(
          color: accent ?? cs.outlineVariant,
          width: accent == null ? 1 : 1.5,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.md,
              vertical: Space.sm,
            ),
            child: Row(
              children: [
                AnimatedContainer(
                  duration: Motion.durationOf(context, Motion.short4),
                  curve: Motion.emphasized,
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: filled ? accent : Colors.transparent,
                    border: Border.all(color: accent ?? cs.outline, width: 1.5),
                  ),
                  child: state == null
                      ? Text(
                          letter,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: filled
                                ? cs.onSecondary
                                : cs.onSurfaceVariant,
                          ),
                        )
                      : Icon(
                          state! ? Icons.check_rounded : Icons.close_rounded,
                          size: 16,
                          color: filled
                              ? (state! ? cs.onPrimary : cs.onError)
                              : accent,
                        ),
                ),
                const SizedBox(width: Space.md),
                Expanded(child: child),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FreeAnswer extends StatefulWidget {
  const _FreeAnswer({required this.initial, required this.onSubmit});
  final String initial;
  final ValueChanged<String> onSubmit;
  @override
  State<_FreeAnswer> createState() => _FreeAnswerState();
}

class _FreeAnswerState extends State<_FreeAnswer> {
  late final _text = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return TextField(
      controller: _text,
      maxLength: 100,
      textInputAction: TextInputAction.done,
      onSubmitted: widget.onSubmit,
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: cs.onSurface.withValues(alpha: .05),
        hintText: l10n.fabricAnswer,
        counterText: '',
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.md,
        ),
        border: OutlineInputBorder(
          borderRadius: Corners.all(Corners.md),
          borderSide: BorderSide.none,
        ),
        suffixIcon: IconButton(
          tooltip: l10n.fabricSubmit,
          color: cs.primary,
          icon: const Icon(Icons.arrow_upward_rounded),
          onPressed: () => widget.onSubmit(_text.text),
        ),
      ),
    );
  }
}
