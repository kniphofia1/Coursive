import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';

class ProviderTestResult extends StatelessWidget {
  const ProviderTestResult({
    super.key,
    required this.message,
    required this.passed,
    required this.testing,
    required this.isNew,
    required this.configured,
    required this.onRetest,
  });

  final String? message;
  final bool? passed;
  final bool testing, isNew, configured;
  final VoidCallback? onRetest;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (icon, color, surface) = message == null
        ? (Icons.speed_rounded, cs.onSurfaceVariant, cs.surfaceContainerHigh)
        : switch (passed) {
            true => (Icons.check_circle_rounded, cs.primary, cs.primaryContainer),
            false => (Icons.error_outline_rounded, cs.error, cs.errorContainer),
            null => (Icons.info_outline_rounded, cs.onSurfaceVariant, cs.surfaceContainerHighest),
          };
    return AnimatedSwitcher(
      duration: Motion.durationOf(context, Motion.medium1),
      child: Container(
        key: ValueKey('$testing$message'),
        padding: const EdgeInsets.fromLTRB(Space.md, Space.md, Space.sm, Space.md),
        decoration: ShapeDecoration(
          color: surface.withValues(alpha: .6),
          shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.lg)),
        ),
        child: Row(
          children: [
            testing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(icon, color: color, size: 20),
            const SizedBox(width: Space.md),
            Expanded(
              child: Text(
                testing
                    ? l10n.providerTesting
                    : message ?? (configured && !isNew ? l10n.providerTestIdleSaved : l10n.providerTestIdle),
                style: tt.bodyMedium?.copyWith(
                  color: passed == false && message != null ? cs.error : cs.onSurface,
                ),
              ),
            ),
            if (onRetest != null)
              TextButton.icon(
                onPressed: onRetest,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.providerRetest),
              ),
          ],
        ),
      ),
    );
  }
}
