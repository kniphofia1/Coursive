import 'package:flutter/material.dart';

import '../../theme/tokens.dart';

enum ProviderStepState { done, current, pending }

/// One step of the setup timeline: a node on a thread at the leading edge,
/// the step's form on a tonal surface beside it.
class ProviderStep extends StatelessWidget {
  const ProviderStep({
    super.key,
    required this.n,
    required this.title,
    required this.hint,
    required this.state,
    required this.child,
    this.last = false,
  });
  final int n;
  final String title, hint;
  final ProviderStepState state;
  final Widget child;
  final bool last;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final done = state == ProviderStepState.done;
    final current = state == ProviderStepState.current;
    final duration = Motion.durationOf(context, Motion.medium2);
    // The thread is a layer under the nodes, so the step never measures its
    // form's intrinsic height (model lists are lazy viewports).
    return Stack(
      children: [
        if (!last)
          PositionedDirectional(
            start: 15,
            top: Space.lg + 32 + Space.xs,
            bottom: Space.xs,
            child: AnimatedContainer(
              duration: duration,
              width: 2,
              decoration: BoxDecoration(
                color: done
                    ? cs.primary.withValues(alpha: .5)
                    : cs.outlineVariant,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: Space.lg),
              child: AnimatedContainer(
                duration: duration,
                curve: Motion.emphasized,
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: done
                      ? cs.primary
                      : current
                      ? cs.primaryContainer
                      : cs.surfaceContainerHighest,
                  shape: BoxShape.circle,
                  border: current
                      ? Border.all(color: cs.primary, width: 2)
                      : null,
                ),
                alignment: Alignment.center,
                child: done
                    ? Icon(Icons.check_rounded, size: 18, color: cs.onPrimary)
                    : Text(
                        '$n',
                        style: tt.labelLarge?.copyWith(
                          color: current
                              ? cs.onPrimaryContainer
                              : cs.onSurfaceVariant,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: Space.md),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: last ? 0 : Space.md),
                // A Material, not a decoration, so model rows keep their ink
                // and selection colour.
                child: Material(
                  color: current ? cs.surfaceContainer : cs.surfaceContainerLow,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(Corners.xl),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.lg),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(title, style: tt.titleMedium),
                        const SizedBox(height: Space.xxs),
                        Text(
                          hint,
                          style: tt.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: Space.md),
                        child,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class ProviderStatusChip extends StatelessWidget {
  const ProviderStatusChip({
    super.key,
    required this.icon,
    required this.text,
    required this.color,
  });
  final IconData icon;
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        Space.sm,
        Space.xs,
        Space.md,
        Space.xs,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Corners.full),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: color),
          const SizedBox(width: Space.xs),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium
                  ?.copyWith(color: cs.onSurface),
            ),
          ),
        ],
      ),
    );
  }
}

class ProviderCallout extends StatelessWidget {
  const ProviderCallout({super.key, required this.text, required this.action});
  final String text;
  final Widget action;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        Space.md,
        Space.sm,
        Space.xs,
        Space.sm,
      ),
      decoration: ShapeDecoration(
        color: cs.secondaryContainer.withValues(alpha: .6),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(Corners.md),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: cs.onSecondaryContainer),
            ),
          ),
          action,
        ],
      ),
    );
  }
}
