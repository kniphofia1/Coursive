import 'package:flutter/material.dart';

import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';

class CitationPreview extends StatelessWidget {
  const CitationPreview({
    super.key,
    required this.locator,
    required this.evidence,
    required this.number,
    required this.problem,
    this.onLocate,
  });
  final String locator;
  final Map evidence;
  final int number;
  final String? problem;
  final VoidCallback? onLocate;

  static const double maxWidth = 300;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final quote = '${(evidence['anchor'] as Map?)?['quote'] ?? ''}'.trim();
    final label = '${evidence['label'] ?? ''}';

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: GlassSurface(
        depth: GlassDepth.float,
        radius: Corners.md,
        padding: const EdgeInsets.fromLTRB(
          Space.md,
          Space.sm,
          Space.md,
          Space.sm,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                if (label.isNotEmpty && label != locator) label,
                locator,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
            ),
            if (quote.isNotEmpty) ...[
              const SizedBox(height: Space.xs),
              DecoratedBox(
                decoration: BoxDecoration(
                  border: BorderDirectional(
                    start: BorderSide(
                      color: cs.primary.withValues(alpha: .5),
                      width: 2,
                    ),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: Space.sm),
                  child: Text(
                    quote,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: tt.bodySmall?.copyWith(height: 1.5),
                  ),
                ),
              ),
            ] else if (evidence['kind'] == 'visual_observation') ...[
              const SizedBox(height: Space.xs),
              Text(l10n.studyEvidenceSeenBody, style: tt.bodySmall),
            ],
            if (problem != null) ...[
              const SizedBox(height: Space.xs),
              Text(problem!, style: tt.labelSmall?.copyWith(color: cs.error)),
            ],
            if (onLocate != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: TextButton.icon(
                  onPressed: onLocate,
                  icon: const Icon(Icons.my_location_rounded, size: 16),
                  label: Text(l10n.studyEvidenceLocate),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// How much of an answer rests on material: passages, transcript lines and
/// inspected images, and how many of those no longer hold.
