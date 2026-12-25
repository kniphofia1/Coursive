import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/shell_navigation.dart';
import '../../theme/tokens.dart';
import '../../widgets/organic_shapes.dart';
import 'home_layout.dart';

void homeGo(int tab) => ShellNav.goTo(tab);

/// A home tile's surface: a tonal container with the module's mark, title
/// and one action, over a body that fills the rest. [dense] is for strips
/// one row high: a shorter header leaves the row its room.
class HomeTileFrame extends StatelessWidget {
  const HomeTileFrame({
    super.key,
    required this.module,
    required this.child,
    this.action,
    this.title,
    this.color,
    this.padding,
    this.dense = false,
  });

  final HomeModule module;
  final Widget child;
  final Widget? action;
  final String? title;
  final Color? color;
  final EdgeInsets? padding;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final pad =
        padding ??
        (dense
            ? const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, Space.md)
            : const EdgeInsets.fromLTRB(
                Space.lg,
                Space.md,
                Space.lg,
                Space.lg,
              ));
    return Material(
      color: color ?? cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: pad,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: dense ? 28 : 36,
              child: Padding(
                padding: EdgeInsets.only(right: pad.right == 0 ? Space.sm : 0),
                child: Row(
                  children: [
                    HomeMark(icon: module.icon, size: dense ? 24 : 28),
                    SizedBox(width: dense ? Space.xs + 2 : Space.sm),
                    Expanded(
                      child: Text(
                        title ?? module.title,
                        style: (dense ? tt.titleSmall : tt.titleMedium)
                            ?.copyWith(fontWeight: FontWeight.w600),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ?action,
                  ],
                ),
              ),
            ),
            SizedBox(height: dense ? Space.xs : Space.sm),
            Expanded(child: child),
          ],
        ),
      ),
    );
  }
}

/// A module's icon set in a small soft-cornered tonal shape.
class HomeMark extends StatelessWidget {
  const HomeMark({super.key, required this.icon, this.size = 28});
  final IconData icon;
  final double size;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(Corners.sm),
      ),
      child: Icon(icon, size: size * 0.58, color: cs.onSecondaryContainer),
    );
  }
}

/// The text action at the end of a tile's header.
class HomeLink extends StatelessWidget {
  const HomeLink({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      visualDensity: VisualDensity.compact,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
    ),
    onPressed: onTap,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label),
        const Icon(Icons.chevron_right_rounded, size: 18),
      ],
    ),
  );
}

/// A quiet line in an empty tile, with a way forward; on one line in a
/// [dense] strip.
class HomeEmpty extends StatelessWidget {
  const HomeEmpty({
    super.key,
    required this.icon,
    required this.text,
    this.action,
    this.onAction,
    this.dense = false,
  });
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;
  final bool dense;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = Text(
      text,
      textAlign: TextAlign.center,
      maxLines: dense ? 1 : 2,
      overflow: TextOverflow.ellipsis,
      style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
    );
    final button = action == null
        ? null
        : TextButton(onPressed: onAction, child: Text(action!));
    return Center(
      child: dense
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: cs.outline, size: 20),
                const SizedBox(width: Space.sm),
                Flexible(child: label),
                ?button,
              ],
            )
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: cs.outline, size: 28),
                const SizedBox(height: Space.xs),
                label,
                ?button,
              ],
            ),
    );
  }
}

/// A small square tile with one figure: the module's mark in an organic
/// shape at the top (it turns under the pointer), the figure and its label
/// at the bottom. [corner] sits opposite the mark.
class HomeGlance extends StatefulWidget {
  const HomeGlance({
    super.key,
    required this.icon,
    required this.value,
    required this.label,
    this.onTap,
    this.markColor,
    this.onMark,
    this.shape = OrganicShape.cookie9,
    this.corner,
  });
  final IconData icon;
  final String value, label;
  final VoidCallback? onTap;
  final Color? markColor, onMark;
  final OrganicShape shape;
  final Widget? corner;

  @override
  State<HomeGlance> createState() => _GlanceState();
}

class _GlanceState extends State<HomeGlance> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final fg = cs.onSurface;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(Corners.xl),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AnimatedRotation(
                      turns: _hover ? 0.08 : 0,
                      duration: Motion.medium4,
                      curve: Motion.emphasized,
                      child: CustomPaint(
                        size: const Size.square(40),
                        painter: HomeShapeFill(
                          widget.shape,
                          widget.markColor ?? cs.secondaryContainer,
                          0,
                        ),
                        child: SizedBox.square(
                          dimension: 40,
                          child: AnimatedRotation(
                            turns: _hover ? -0.08 : 0,
                            duration: Motion.medium4,
                            curve: Motion.emphasized,
                            child: Icon(
                              widget.icon,
                              size: 20,
                              color: widget.onMark ?? cs.onSecondaryContainer,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    ?widget.corner,
                  ],
                ),
                const Spacer(),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    widget.value,
                    maxLines: 1,
                    style: tt.headlineMedium?.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w500,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: tt.labelMedium?.copyWith(
                    color: fg.withValues(alpha: 0.72),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A short label on a rounded tonal pill.
class HomePill extends StatelessWidget {
  const HomePill({
    super.key,
    required this.text,
    required this.color,
    required this.onColor,
    this.icon,
  });
  final String text;
  final Color color, onColor;
  final IconData? icon;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: 3),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(Corners.full),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: onColor),
          const SizedBox(width: 3),
        ],
        Text(
          text,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: onColor),
        ),
      ],
    ),
  );
}

class HomeShapeFill extends CustomPainter {
  HomeShapeFill(this.shape, this.color, this.turn);
  final OrganicShape shape;
  final Color color;
  final double turn;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    shapePath(
      shapeRadii(shape),
      Offset.zero & size,
      rotation: turn * math.pi * 2,
    ),
    Paint()..color = color,
  );
  @override
  bool shouldRepaint(HomeShapeFill o) => o.turn != turn || o.color != color;
}
