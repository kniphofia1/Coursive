import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// The end-of-row control of a foldable section. Its 48-wide slot centres the
/// chevron under a trailing icon button above, so stacked headers and
/// toolbars align optically. Folded, it sits on a tonal disc and points to
/// the reading direction.
class FoldChevron extends StatelessWidget {
  const FoldChevron({super.key, required this.open});
  final bool open;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final duration = Motion.durationOf(context, Motion.medium2);
    return SizedBox.square(
      dimension: 48,
      child: Center(
        child: AnimatedContainer(
          duration: duration,
          curve: Motion.emphasized,
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: open ? cs.surfaceContainerHighest.withValues(alpha: 0) : cs.surfaceContainerHighest,
            shape: BoxShape.circle,
          ),
          child: AnimatedRotation(
            turns: open ? 0 : (Directionality.of(context) == TextDirection.rtl ? .25 : -.25),
            duration: duration,
            curve: Motion.emphasized,
            child: Icon(Icons.expand_more_rounded, color: cs.onSurfaceVariant),
          ),
        ),
      ),
    );
  }
}
