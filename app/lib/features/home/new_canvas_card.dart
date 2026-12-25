import 'dart:async';
import 'dart:math' as math;

import "package:flutter/foundation.dart" show Float64List, listEquals;

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/organic_shapes.dart';

class CanvasNewCanvasCard extends StatefulWidget {
  const CanvasNewCanvasCard({
    super.key,
    this.dense = false,
    required this.dropping,
    required this.working,
    required this.empty,
    required this.onTap,
    required this.onImport,
  });
  final bool dense, dropping, working, empty;
  final VoidCallback onTap;

  /// Long press or right click offers to open a .coursive package.
  final VoidCallback onImport;

  @override
  State<CanvasNewCanvasCard> createState() => _NewCanvasCardState();
}

class _NewCanvasCardState extends State<CanvasNewCanvasCard> {
  bool _hover = false, _down = false;

  Future<void> _more(BuildContext context, [Offset? at]) async {
    final box = context.findRenderObject() as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final origin = at ?? box.localToGlobal(box.size.center(Offset.zero));
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        origin & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem(
          value: 'import',
          child: Row(
            children: [
              const Icon(Icons.unarchive_outlined, size: 18),
              const SizedBox(width: Space.sm),
              Text(l10n.canvasImportBundle),
            ],
          ),
        ),
      ],
    );
    if (action == 'import') widget.onImport();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final drop = widget.dropping;
    final lit = _hover || drop;
    final bg = drop ? cs.primary : cs.primaryContainer;
    final fg = drop ? cs.onPrimary : cs.onPrimaryContainer;
    final dense = widget.dense;
    final markSize = dense ? 40.0 : 52.0;
    Widget mark(double t) => Transform.rotate(
      angle: t * math.pi / 4,
      child: CustomPaint(
        size: Size.square(markSize),
        painter: _BlobPainter(
          morphRadii(OrganicShape.cookie9, OrganicShape.clover4, t * 0.7),
          drop ? cs.onPrimary : cs.primary,
        ),
        child: SizedBox.square(
          dimension: markSize,
          child: Transform.rotate(
            angle: -t * math.pi / 4,
            child: widget.working
                ? Padding(
                    padding: EdgeInsets.all(markSize * 0.29),
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: drop ? cs.primary : cs.onPrimary,
                    ),
                  )
                : Icon(
                    drop ? Icons.file_download_rounded : Icons.add_rounded,
                    size: markSize * 0.54,
                    color: drop ? cs.primary : cs.onPrimary,
                  ),
          ),
        ),
      ),
    );
    Widget label() => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          drop ? l10n.canvasDropToStart : l10n.canvasStartNew,
          style: (dense ? tt.titleSmall : tt.titleMedium)?.copyWith(
            color: fg,
            fontWeight: FontWeight.w600,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 2),
        Text(
          widget.empty ? l10n.canvasFirstHint : l10n.canvasDropOrBlank,
          style: tt.bodySmall?.copyWith(color: fg.withValues(alpha: 0.78)),
          maxLines: dense ? 1 : 2,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedScale(
        scale: _down ? 0.96 : 1,
        duration: Motion.short4,
        curve: Motion.emphasized,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: lit ? 1 : 0),
          duration: Motion.long2,
          curve: Motion.emphasized,
          builder: (context, t, _) => Material(
            color: Color.lerp(cs.primaryContainer, bg, drop ? 1 : 0),
            borderRadius: BorderRadius.circular(
              (dense ? Corners.lg : Corners.lgIncreased) + t * 8,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: widget.working ? null : widget.onTap,
              onLongPress: widget.working ? null : () => _more(context),
              onSecondaryTapUp: widget.working
                  ? null
                  : (d) => _more(context, d.globalPosition),
              onTapDown: (_) => setState(() => _down = true),
              onTapCancel: () => setState(() => _down = false),
              onTapUp: (_) => setState(() => _down = false),
              child: Stack(
                children: [
                  // A large soft shape drifting in from the corner.
                  Positioned(
                    right: (dense ? -56 : -40) + t * 10,
                    top: (dense ? -52 : -36) + t * 8,
                    child: Transform.rotate(
                      angle: t * math.pi / 6,
                      child: CustomPaint(
                        size: const Size.square(140),
                        painter: _BlobPainter(
                          morphRadii(
                            OrganicShape.cookie9,
                            OrganicShape.softBurst,
                            t,
                          ),
                          (drop ? cs.onPrimary : cs.primary).withValues(
                            alpha: 0.12 + t * 0.06,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (dense)
                    Positioned.fill(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                        ),
                        child: Row(
                          children: [
                            mark(t),
                            const SizedBox(width: Space.md),
                            Expanded(child: label()),
                          ],
                        ),
                      ),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [mark(t), const Spacer(), label()],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BlobPainter extends CustomPainter {
  _BlobPainter(this.radii, this.color);
  final Float64List radii;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    shapePath(radii, Offset.zero & size),
    Paint()..color = color,
  );
  @override
  bool shouldRepaint(_BlobPainter o) =>
      o.color != color || !listEquals(o.radii, radii);
}
