import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';

class ShelfFileFan extends StatefulWidget {
  const ShelfFileFan({
    super.key,
    required this.label,
    required this.files,
    required this.onOpen,
    required this.drag,
  });
  final String label;
  final List<Map> files;
  final VoidCallback onOpen;
  final Widget Function(Map file, Widget child) drag;

  @override
  State<ShelfFileFan> createState() => ShelfFileFanState();
}

class ShelfFileFanState extends State<ShelfFileFan> {
  bool _open = false;
  int? _lift;

  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final shown = widget.files.take(5).toList();
    final mid = (shown.length - 1) / 2;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      label:
          '${widget.label} ${l10n.studyShelfFilesCount(widget.files.length)}',
      child: MouseRegion(
        onEnter: (_) => setState(() => _open = true),
        onExit: (_) => setState(() {
          _open = false;
          _lift = null;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          child: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) => Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      for (final (i, f) in shown.indexed)
                        AnimatedContainer(
                          duration: reduce ? Duration.zero : Motion.medium1,
                          curve: Motion.emphasized,
                          transformAlignment: Alignment.bottomCenter,
                          transform: Matrix4.identity()
                            ..translateByDouble(
                              (i - mid) * (_open ? box.maxWidth / 7 : 3),
                              _lift == i ? -16 : (_open ? -4 : -i * 1.5),
                              0,
                              1,
                            )
                            ..rotateZ((i - mid) * (_open ? .2 : .06)),
                          child: MouseRegion(
                            onEnter: (_) => setState(() => _lift = i),
                            child: widget.drag(f, ShelfFileTile(file: f)),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: Space.sm),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: tt.labelLarge,
              ),
              Text(
                l10n.studyShelfFilesCount(widget.files.length),
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One file as a small sheet of paper with a folded corner and its type.
class ShelfFileTile extends StatelessWidget {
  const ShelfFileTile({super.key, required this.file});
  final Map file;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final type = '${file['file_type']}'.toLowerCase();
    final (fill, ink) = switch (type) {
      'pdf' => (cs.tertiaryContainer, cs.onTertiaryContainer),
      'png' ||
      'jpg' ||
      'jpeg' ||
      'gif' ||
      'webp' => (cs.secondaryContainer, cs.onSecondaryContainer),
      'mp4' ||
      'mov' ||
      'm4v' ||
      'webm' ||
      'mkv' => (cs.primaryContainer, cs.onPrimaryContainer),
      _ => (cs.surfaceContainerHighest, cs.onSurfaceVariant),
    };
    final dark = cs.brightness == Brightness.dark;
    return SizedBox(
      width: 64,
      height: 84,
      child: CustomPaint(
        painter: _Sheet(
          paper: dark ? cs.surfaceContainerHighest : cs.surfaceContainerLowest,
          edge: cs.onSurface.withValues(alpha: dark ? .16 : .1),
          fold: fill,
          dark: dark,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 22, 7, 7),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  '${file['name']}',
                  maxLines: 3,
                  overflow: TextOverflow.fade,
                  style: tt.labelSmall?.copyWith(
                    fontSize: 9,
                    height: 1.25,
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: fill,
                  shape: const StadiumBorder(),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  child: Text(
                    type.isEmpty ? '?' : type.toUpperCase(),
                    style: tt.labelSmall?.copyWith(
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: ink,
                      letterSpacing: .4,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Sheet extends CustomPainter {
  _Sheet({
    required this.paper,
    required this.edge,
    required this.fold,
    required this.dark,
  });
  final Color paper, edge, fold;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const corner = 14.0, r = 6.0;
    final w = size.width, h = size.height;
    final body = Path()
      ..moveTo(r, 0)
      ..lineTo(w - corner, 0)
      ..lineTo(w, corner)
      ..lineTo(w, h - r)
      ..quadraticBezierTo(w, h, w - r, h)
      ..lineTo(r, h)
      ..quadraticBezierTo(0, h, 0, h - r)
      ..lineTo(0, r)
      ..quadraticBezierTo(0, 0, r, 0)
      ..close();
    if (!dark) {
      canvas.drawShadow(body, Colors.black, 2, false);
    }
    canvas.drawPath(body, Paint()..color = paper);
    canvas.drawPath(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .8
        ..color = edge,
    );
    final flap = Path()
      ..moveTo(w - corner, 0)
      ..lineTo(w - corner, corner - 3)
      ..quadraticBezierTo(w - corner, corner, w - corner + 3, corner)
      ..lineTo(w, corner)
      ..close();
    canvas.drawPath(flap, Paint()..color = fold);
  }

  @override
  bool shouldRepaint(_Sheet o) =>
      o.paper != paper || o.edge != edge || o.fold != fold || o.dark != dark;
}
