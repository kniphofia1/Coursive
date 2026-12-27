import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';

/// A recoverable failure inside the page viewport. Keep the page extent intact
/// so retrying a render never moves existing PDF annotations.
class PdfNotice extends StatelessWidget {
  const PdfNotice(this.message, this.retry, {this.label, super.key});

  final String message;
  final VoidCallback retry;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Material(
      color: cs.errorContainer,
      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.md),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: cs.onErrorContainer),
              ),
            ),
            const SizedBox(width: Space.sm),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: cs.onErrorContainer),
              onPressed: retry,
              child: Text(label ?? l10n.commonRetry),
            ),
          ],
        ),
      ),
    );
  }
}
