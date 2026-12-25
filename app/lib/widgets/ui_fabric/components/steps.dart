import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../fabric_chrome.dart';
import '../fabric_context.dart';
import '../fabric_parser.dart';

/// A numbered rail. Opening a step marks it read; the rail fills behind it.
Widget fabricSteps(BuildContext context, FabricBinding view) {
  final steps = view.block.items;
  if (steps.isEmpty) return view.markdown(view.block.body);
  final theme = Theme.of(context);
  final cs = theme.colorScheme;
  final initial = view.host.surface == UiFabricSurface.canvas ? '1' : '0';
  final open = (view.read('steps') ?? '')
      .padRight(steps.length, initial)
      .split('');
  final count = open.take(steps.length).where((v) => v == '1').length;
  final all = count == steps.length;
  final ask = view.host.onAskFollowup;
  final canAsk =
      view.block.closed && (ask != null || view.host.onAskStep != null);
  const badge = 24.0;
  Widget step(int i) {
    final parts = fabricCells(steps[i], table: false);
    final title = parts.removeAt(0).trim();
    final body = parts.join('|').trim();
    final active = open[i] == '1';
    final last = i == steps.length - 1;
    return Stack(
      children: [
        if (!last)
          PositionedDirectional(
            start: badge / 2 - 1,
            top: badge + Space.sm + Space.xxs,
            bottom: Space.xxs,
            width: 2,
            child: AnimatedContainer(
              duration: Motion.durationOf(context, Motion.medium2),
              curve: Motion.emphasized,
              decoration: BoxDecoration(
                color: active
                    ? cs.primary.withValues(alpha: .45)
                    : cs.outlineVariant,
                borderRadius: Corners.all(Corners.full),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.only(bottom: last ? 0 : Space.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              InkWell(
                customBorder: RoundedSuperellipseBorder(
                  borderRadius: Corners.all(Corners.sm),
                ),
                onTap: () {
                  open[i] = active ? '0' : '1';
                  view.set('steps', open.join());
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.xs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnimatedContainer(
                        duration: Motion.durationOf(context, Motion.medium2),
                        curve: Motion.emphasized,
                        width: badge,
                        height: badge,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: active ? cs.primary : Colors.transparent,
                          border: Border.all(
                            color: active ? cs.primary : cs.outline,
                            width: 1.5,
                          ),
                        ),
                        child: Text(
                          '${i + 1}',
                          style: fabricFigures(
                            theme.textTheme.labelMedium!.copyWith(
                              fontWeight: FontWeight.w700,
                              color: active
                                  ? cs.onPrimary
                                  : cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: Space.xxs),
                          child: view.markdown(
                            title,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ),
                      if (body.isNotEmpty || canAsk)
                        FabricChevron(open: active, color: cs.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
              FabricReveal(
                open: active && (body.isNotEmpty || canAsk),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: badge + Space.md,
                    bottom: Space.sm,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (body.isNotEmpty) view.markdown(body),
                      if (canAsk)
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.sm,
                            ),
                          ),
                          icon: const Icon(
                            Icons.help_outline_rounded,
                            size: 18,
                          ),
                          onPressed: () {
                            if (ask != null) {
                              ask(steps[i]);
                            } else {
                              view.host.onAskStep!(view.block, i);
                            }
                          },
                          label: Text(l10n.fabricAskStep),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Text(
            '$count / ${steps.length}',
            style: fabricFigures(
              theme.textTheme.labelMedium!.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          const Spacer(),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: Space.sm),
            ),
            onPressed: () =>
                view.set('steps', (all ? '0' : '1') * steps.length),
            child: Text(all ? l10n.fabricCollapse : l10n.fabricExpand),
          ),
        ],
      ),
      const SizedBox(height: Space.xs),
      for (var i = 0; i < steps.length; i++) step(i),
    ],
  );
}
