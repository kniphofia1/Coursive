import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/course_visuals.dart';
import 'canvas_thumbnail.dart';

class CanvasCardSkeleton extends StatelessWidget {
  const CanvasCardSkeleton({super.key});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(Corners.lgIncreased),
      ),
    );
  }
}

/// A colour scheme of its own for each canvas: its course's, or one grown
/// from a hue its title picks, so the desk reads at a glance.
final _schemes = <(int, Brightness), ColorScheme>{};

ColorScheme _canvasScheme(BuildContext context, String title, Course? course) {
  if (course != null) return courseScheme(context, course);
  final theme = Theme.of(context);
  final hue = (title.hashCode.abs() % 12) * 30;
  return _schemes.putIfAbsent(
    (hue, theme.brightness),
    () => ColorScheme.fromSeed(
      seedColor: HSLColor.fromAHSL(1, hue.toDouble(), 0.5, 0.45).toColor(),
      brightness: theme.brightness,
      dynamicSchemeVariant: DynamicSchemeVariant.tonalSpot,
    ),
  );
}

class CanvasCanvasPreviewCard extends StatefulWidget {
  const CanvasCanvasPreviewCard({
    super.key,
    this.dense = false,
    required this.item,
    required this.app,
    required this.onTap,
    required this.onPin,
    required this.onRename,
    required this.onDelete,
    required this.onExport,
  });
  final bool dense;
  final Map item;
  final AppState app;
  final VoidCallback onTap;
  final VoidCallback onPin;
  final VoidCallback onRename;
  final VoidCallback onDelete;
  final ValueChanged<String> onExport;

  @override
  State<CanvasCanvasPreviewCard> createState() => _CanvasPreviewCardState();
}

class _CanvasPreviewCardState extends State<CanvasCanvasPreviewCard> {
  bool _hover = false, _down = false;

  void _handleAction(String action) {
    switch (action) {
      case 'pin':
        widget.onPin();
      case 'rename':
        widget.onRename();
      case 'delete':
        widget.onDelete();
      case 'export':
        widget.onExport('share');
      case 'export-private':
        widget.onExport('private');
      case 'export-media':
        widget.onExport('archive');
    }
  }

  List<PopupMenuEntry<String>> _menu(ColorScheme cs) {
    final pinned = widget.item['pinned'] == true;
    Widget row(IconData icon, String label, [Color? color]) => Row(
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: Space.sm),
        Text(label, style: color == null ? null : TextStyle(color: color)),
      ],
    );
    return [
      PopupMenuItem(
        value: 'pin',
        child: row(
          pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
          pinned ? l10n.canvasUnpin : l10n.canvasPin,
        ),
      ),
      PopupMenuItem(
        value: 'rename',
        child: row(Icons.edit_outlined, l10n.commonRename),
      ),
      PopupMenuItem(
        value: 'export',
        child: row(Icons.ios_share_rounded, l10n.bundleShare),
      ),
      PopupMenuItem(
        value: 'export-private',
        child: row(Icons.devices, l10n.bundlePrivate),
      ),
      PopupMenuItem(
        value: 'export-media',
        child: row(Icons.movie_outlined, l10n.bundleArchive),
      ),
      PopupMenuItem(
        value: 'delete',
        child: row(Icons.delete_outline_rounded, l10n.commonDelete, cs.error),
      ),
    ];
  }

  Future<void> _showContextMenu(BuildContext context, Offset globalPos) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        globalPos & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: _menu(Theme.of(context).colorScheme),
    );
    if (mounted && action != null) _handleAction(action);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final item = widget.item;
    final title = '${item['title'] ?? l10n.canvasUntitled}';
    final cardCount = item['card_count'] as int? ?? 0;
    final drafts = item['pending_drafts'] as int? ?? 0;
    final pinned = item['pinned'] == true;
    final isLecture = item['kind'] == 'lecture';
    final packs = [
      for (final id in (item['pack_ids'] as List?) ?? const [])
        widget.app.course('$id'),
    ];
    final course = packs.whereType<Course>().firstOrNull;
    final packName =
        course?.title ??
        (packs.isEmpty ? null : '${(item['pack_ids'] as List).first}');
    final lastOpened = (item['last_opened_at'] as num?)?.toInt() ?? 0;
    final updated = (item['updated_at'] as num?)?.toInt() ?? 0;
    final updatedSec = lastOpened > 0 ? lastOpened : updated;
    final updatedLabel = updatedSec > 0
        ? fmtRelative(DateTime.fromMillisecondsSinceEpoch(updatedSec * 1000))
        : '';
    final scheme = _canvasScheme(context, title, course);
    final meta = [
      packName ?? l10n.canvasCardCount(cardCount),
      if (updatedLabel.isNotEmpty) updatedLabel,
    ].join(' · ');

    // A row: the desk in a small square, then its title and what it holds.
    Widget dense(double h) => Padding(
      padding: const EdgeInsets.all(Space.sm),
      child: Row(
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Corners.md),
              child: CustomPaint(
                painter: CanvasDeskThumbPainter(
                  scheme: scheme,
                  cardCount: cardCount,
                  seed: title.hashCode.abs(),
                  lecture: isLecture,
                  lift: h,
                ),
              ),
            ),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (pinned) ...[
                      Icon(
                        Icons.push_pin_rounded,
                        size: 14,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 3),
                    ],
                    Flexible(
                      child: Text(
                        title,
                        style: tt.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: Color.lerp(cs.onSurface, scheme.primary, h),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  drafts > 0 ? l10n.canvasDraftCount(drafts) : meta,
                  style: tt.bodySmall?.copyWith(
                    color: drafts > 0 ? scheme.tertiary : cs.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onLongPressStart: (d) => _showContextMenu(context, d.globalPosition),
        onSecondaryTapUp: (d) => _showContextMenu(context, d.globalPosition),
        child: AnimatedScale(
          scale: _down ? 0.97 : 1,
          duration: Motion.short4,
          curve: Motion.emphasized,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _hover ? 1 : 0),
            duration: Motion.medium4,
            curve: Motion.emphasized,
            builder: (context, h, _) => Transform.translate(
              offset: Offset(0, -3 * h),
              child: Material(
                color: Color.lerp(
                  cs.surfaceContainerLowest,
                  scheme.surfaceContainerLowest,
                  0.5,
                ),
                elevation: h * 4,
                shadowColor: scheme.shadow.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(
                  widget.dense ? Corners.lg : Corners.lgIncreased,
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: widget.onTap,
                  onTapDown: (_) => setState(() => _down = true),
                  onTapCancel: () => setState(() => _down = false),
                  onTapUp: (_) => setState(() => _down = false),
                  child: widget.dense
                      ? dense(h)
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: CustomPaint(
                                      painter: CanvasDeskThumbPainter(
                                        scheme: scheme,
                                        cardCount: cardCount,
                                        seed: title.hashCode.abs(),
                                        lecture: isLecture,
                                        lift: h,
                                      ),
                                    ),
                                  ),
                                  if (pinned)
                                    Positioned(
                                      top: Space.sm,
                                      left: Space.sm,
                                      child: _Pill(
                                        color: scheme.primary,
                                        child: Icon(
                                          Icons.push_pin_rounded,
                                          size: 13,
                                          color: scheme.onPrimary,
                                        ),
                                      ),
                                    ),
                                  if (isLecture)
                                    Positioned(
                                      left: Space.sm,
                                      bottom: Space.sm,
                                      child: _Pill(
                                        color: scheme.tertiaryContainer,
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              Icons.play_arrow_rounded,
                                              size: 14,
                                              color: scheme.onTertiaryContainer,
                                            ),
                                            const SizedBox(width: 2),
                                            Text(
                                              l10n.canvasLectureBadge,
                                              style: tt.labelSmall?.copyWith(
                                                color:
                                                    scheme.onTertiaryContainer,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  if (drafts > 0)
                                    Positioned(
                                      right: Space.sm,
                                      bottom: Space.sm,
                                      child: _Pill(
                                        color: scheme.tertiary,
                                        child: Text(
                                          l10n.canvasDraftCount(drafts),
                                          style: tt.labelSmall?.copyWith(
                                            color: scheme.onTertiary,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Positioned(
                                    top: Space.xs,
                                    right: Space.xs,
                                    child: AnimatedOpacity(
                                      opacity: 0.72 + 0.28 * h,
                                      duration: Motion.short4,
                                      child: Material(
                                        color: cs.surfaceContainerLowest
                                            .withValues(alpha: 0.92),
                                        shape: const CircleBorder(),
                                        clipBehavior: Clip.antiAlias,
                                        child: PopupMenuButton<String>(
                                          tooltip: l10n.commonMore,
                                          padding: EdgeInsets.zero,
                                          iconSize: 18,
                                          constraints: const BoxConstraints(
                                            minWidth: 28,
                                            minHeight: 28,
                                          ),
                                          onSelected: _handleAction,
                                          itemBuilder: (_) => _menu(cs),
                                          icon: Icon(
                                            Icons.more_horiz_rounded,
                                            color: cs.onSurfaceVariant,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.fromLTRB(
                                Space.md,
                                Space.sm,
                                Space.md,
                                Space.md,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    style: tt.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                      color: Color.lerp(
                                        cs.onSurface,
                                        scheme.primary,
                                        h,
                                      ),
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      Container(
                                        width: 8,
                                        height: 8,
                                        decoration: BoxDecoration(
                                          color: scheme.primary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: Space.xs + 2),
                                      Expanded(
                                        child: Text(
                                          meta,
                                          style: tt.bodySmall?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.color, required this.child});
  final Color color;
  final Widget child;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(Corners.full),
    ),
    child: child,
  );
}

/// The canvas in miniature, in its own colours: a sheet of paper with a few
/// cards on it — as many as the canvas holds, up to four — joined by a
/// thread of ink. Hovered, the cards rise off the paper at different depths.
