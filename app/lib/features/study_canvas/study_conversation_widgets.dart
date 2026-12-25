import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';

import 'package:flutter/material.dart';

import 'reading_glow.dart';
import 'study_card.dart';
import 'study_document.dart';

const double _sidebarRadius = Corners.xl;

const double _sidebarInset = Space.md;

const double innerRadius = _sidebarRadius - _sidebarInset;

/// A reading surface inside the sidebar: lighter than the frost in light
/// mode, raised from it in dark mode. [strong] is the composer's.
Color wellOf(ColorScheme cs, {bool strong = false}) => cs.brightness == Brightness.dark
    ? cs.surfaceBright.withValues(alpha: strong ? .55 : .38)
    : cs.surfaceContainerLowest.withValues(alpha: strong ? .94 : .78);

/// A tonal surface inside a glass pane. Unlike [GlassSurface] it does not
/// blur again, so nested content stays crisp and cheap.
class CanvasWell extends StatelessWidget {
  const CanvasWell({
    super.key,
    required this.radius,
    required this.color,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.outline,
  });
  final double radius;
  final Color color;
  final Color? outline;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
      side: outline == null ? BorderSide.none : BorderSide(color: outline!, width: 1.5),
    );
    return AnimatedContainer(
      duration: Motion.durationOf(context, Motion.short3),
      decoration: ShapeDecoration(shape: shape, color: color),
      child: Material(
        type: MaterialType.transparency,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Slides the sidebar in from its edge and back out, keeping its state
/// while hidden.
class CanvasPinButton extends StatelessWidget {
  const CanvasPinButton({super.key, required this.pinned, required this.onPin, required this.onShow});
  final StudyCard? pinned;
  final VoidCallback onPin;
  final ValueChanged<StudyCard> onShow;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: Motion.durationOf(context, Motion.short4),
    switchInCurve: Motion.emphasizedDecelerate,
    switchOutCurve: Motion.emphasizedAccelerate,
    transitionBuilder: (child, a) => FadeTransition(
      opacity: a,
      child: ScaleTransition(scale: Tween(begin: .92, end: 1.0).animate(a), child: child),
    ),
    child: pinned == null
        ? TextButton.icon(
            key: const ValueKey('pin'),
            onPressed: onPin,
            icon: const Icon(Icons.push_pin_outlined, size: 18),
            label: const Text('留在画布'),
          )
        : TextButton.icon(
            key: const ValueKey('pinned'),
            onPressed: () => onShow(pinned!),
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('已在画布 · 查看'),
          ),
  );
}

/// An outline draft in the conversation: what it holds, how far its review
/// went and the way into 「审核提纲」.
class CanvasShot extends StatelessWidget {
  const CanvasShot({
    super.key,
    required this.image,
    this.uploading = false,
    this.failed = false,
    this.onRemove,
    this.onRetry,
  });
  final ImageProvider image;
  final bool uploading, failed;
  final VoidCallback? onRemove, onRetry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final shape = BorderRadius.circular(Corners.sm);
    return SizedBox(
      width: 68,
      height: 50,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ReadingGlow(
              active: uploading,
              radius: Corners.sm,
              child: Material(
                color: cs.surfaceContainerHighest,
                borderRadius: shape,
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: failed
                      ? onRetry
                      : uploading
                      ? null
                      : () => _viewShot(context, image),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      AnimatedOpacity(
                        opacity: uploading || failed ? .5 : 1,
                        duration: Motion.durationOf(context, Motion.short4),
                        child: Image(
                          image: image,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          semanticLabel: l10n.studyShot,
                          errorBuilder: (_, _, _) =>
                              Icon(Icons.broken_image_outlined, size: 18, color: cs.outline),
                        ),
                      ),
                      if (failed)
                        Tooltip(
                          message: l10n.studySnapshotRetry,
                          child: Icon(Icons.refresh_rounded, size: 20, color: cs.error),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: shape,
                          border: Border.all(color: failed ? cs.error : cs.outlineVariant),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (onRemove != null)
            Positioned(
              top: -Space.xs - 2,
              right: -Space.xs - 2,
              child: Tooltip(
                message: l10n.studySnapshotRemove,
                child: Material(
                  color: cs.surfaceContainerHighest,
                  shape: CircleBorder(side: BorderSide(color: cs.outlineVariant)),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: onRemove,
                    child: const Padding(
                      padding: EdgeInsets.all(3),
                      child: Icon(Icons.close_rounded, size: 12),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

void _viewShot(BuildContext context, ImageProvider image) => showDialog<void>(
  context: context,
  useRootNavigator: true,
  barrierColor: Colors.black87,
  builder: (c) => Dialog.fullscreen(
    backgroundColor: Colors.transparent,
    child: Stack(
      children: [
        Positioned.fill(
          child: InteractiveViewer(
            maxScale: 6,
            child: Center(
              child: Image(image: image, fit: BoxFit.contain),
            ),
          ),
        ),
        Positioned(
          top: Space.lg,
          right: Space.lg,
          child: IconButton.filledTonal(
            tooltip: l10n.commonClose,
            onPressed: () => Navigator.pop(c),
            icon: const Icon(Icons.close_rounded),
          ),
        ),
      ],
    ),
  ),
);
