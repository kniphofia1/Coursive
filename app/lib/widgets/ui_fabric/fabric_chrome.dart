import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';

/// A component sits on paper, a glass pane or a page. A translucent tint and
/// hairline separate it from any of them; an opaque tone would vanish on one.
ShapeDecoration fabricSurface(
  BuildContext context, {
  double radius = Corners.lg,
  double tint = 1,
}) {
  final cs = Theme.of(context).colorScheme;
  final dark = Theme.of(context).brightness == Brightness.dark;
  return ShapeDecoration(
    color: cs.onSurface.withValues(alpha: (dark ? .055 : .03) * tint),
    shape: RoundedSuperellipseBorder(
      borderRadius: Corners.all(radius),
      side: BorderSide(
        color: cs.outlineVariant.withValues(alpha: dark ? .55 : .8),
      ),
    ),
  );
}

/// Inset tone for a region inside a component, such as a plot or raw source.
ShapeDecoration fabricInset(BuildContext context, {Color? color}) =>
    ShapeDecoration(
      color:
          color ??
          Theme.of(context).colorScheme.onSurface.withValues(alpha: .045),
      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
    );

/// Titles take the size of the prose around the component: 14 in a chat
/// drawer, 16 on a canvas card or in the reader.
TextStyle fabricTitleStyle(BuildContext context, [Color? color]) {
  final theme = Theme.of(context);
  return theme.textTheme.titleSmall!.copyWith(
    fontSize: DefaultTextStyle.of(context).style.fontSize,
    fontWeight: FontWeight.w600,
    height: 1.35,
    color: color ?? theme.colorScheme.onSurface,
  );
}

TextStyle fabricFigures(TextStyle style) =>
    style.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

(IconData, String, Color, Color) fabricKind(BuildContext context, String kind) {
  final cs = Theme.of(context).colorScheme;
  final primary = (cs.primaryContainer, cs.onPrimaryContainer);
  final secondary = (cs.secondaryContainer, cs.onSecondaryContainer);
  final tertiary = (cs.tertiaryContainer, cs.onTertiaryContainer);
  final (icon, label, (fill, ink)) = switch (kind) {
    'steps' => (
      Icons.format_list_numbered_rounded,
      l10n.fabricSteps,
      secondary,
    ),
    'check' => (Icons.quiz_rounded, l10n.fabricCheck, tertiary),
    'compare' => (Icons.compare_arrows_rounded, l10n.fabricCompare, secondary),
    'formula' => (Icons.functions_rounded, l10n.fabricFormula, primary),
    'plot' => (Icons.show_chart_rounded, l10n.fabricPlot, primary),
    'cards' => (Icons.style_rounded, l10n.fabricCards, tertiary),
    'flow' => (Icons.account_tree_rounded, l10n.fabricFlow, secondary),
    _ => (Icons.code_rounded, l10n.fabricDetails, secondary),
  };
  return (icon, label, fill, ink);
}

/// The kind of a component at a glance: a tonal squircle with its glyph.
class FabricBadge extends StatelessWidget {
  const FabricBadge(this.icon, this.fill, this.ink, {super.key});
  final IconData icon;
  final Color fill, ink;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: fill,
      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md)),
    ),
    child: SizedBox.square(
      dimension: 32,
      child: Icon(icon, size: 18, color: ink),
    ),
  );
}

/// Markdown source as written, for copying or checking a component.
class FabricRaw extends StatelessWidget {
  const FabricRaw(this.source, {super.key});
  final String source;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(Space.md),
      decoration: fabricInset(context),
      child: SelectableText(
        source,
        style: theme.textTheme.bodySmall?.copyWith(
          fontFamily: 'monospace',
          height: 1.5,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// Light disclosure for `<details>` and unknown blocks: a chevron row whose
/// body grows in place. The header never cross-fades.
class FabricDisclosure extends StatelessWidget {
  const FabricDisclosure({
    super.key,
    required this.title,
    required this.open,
    required this.onToggle,
    required this.child,
    this.leading,
  });
  final Widget title;
  final Widget? leading;
  final bool open;
  final VoidCallback onToggle;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: fabricSurface(context, radius: Corners.md, tint: .6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onToggle,
            customBorder: RoundedSuperellipseBorder(
              borderRadius: Corners.all(Corners.md),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.sm,
                ),
                child: Row(
                  children: [
                    FabricChevron(open: open, color: cs.onSurfaceVariant),
                    const SizedBox(width: Space.sm),
                    if (leading != null) ...[
                      leading!,
                      const SizedBox(width: Space.sm),
                    ],
                    Expanded(child: title),
                  ],
                ),
              ),
            ),
          ),
          FabricReveal(
            open: open,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                0,
                Space.md,
                Space.md,
              ),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

class FabricChevron extends StatelessWidget {
  const FabricChevron({super.key, required this.open, this.color});
  final bool open;
  final Color? color;
  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: open ? .25 : 0,
    duration: Motion.durationOf(context, Motion.medium2),
    curve: Motion.emphasized,
    child: Icon(Icons.chevron_right_rounded, size: 20, color: color),
  );
}

/// Grows or shrinks a body in place with the emphasized curve.
class FabricReveal extends StatelessWidget {
  const FabricReveal({super.key, required this.open, required this.child});
  final bool open;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final body = open ? child : const SizedBox(width: double.infinity);
    final duration = Motion.durationOf(context, Motion.medium2);
    // AnimatedSize cannot run a zero-length animation inside layout.
    if (duration == Duration.zero) return body;
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: Motion.emphasized,
        alignment: Alignment.topCenter,
        child: body,
      ),
    );
  }
}

/// Horizontal scroll with edge fades that show there is more to either side.
class FabricSideScroll extends StatefulWidget {
  const FabricSideScroll({super.key, required this.child});
  final Widget child;
  @override
  State<FabricSideScroll> createState() => _FabricSideScrollState();
}

class _FabricSideScrollState extends State<FabricSideScroll> {
  final _controller = ScrollController();
  var _before = false, _after = true;

  bool _update(ScrollMetrics m) {
    final before = m.extentBefore > 1, after = m.extentAfter > 1;
    if (before != _before || after != _after) {
      setState(() {
        _before = before;
        _after = after;
      });
    }
    return false;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const fade = 28.0;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _update(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _update(n.metrics),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            colors: [
              _before ? Colors.transparent : Colors.black,
              Colors.black,
              Colors.black,
              _after ? Colors.transparent : Colors.black,
            ],
            stops: [0, fade / rect.width, 1 - fade / rect.width, 1],
          ).createShader(rect),
          child: SingleChildScrollView(
            controller: _controller,
            scrollDirection: Axis.horizontal,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
