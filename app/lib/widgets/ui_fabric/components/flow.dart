import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../theme/tokens.dart';
import '../fabric_context.dart';
import '../fabric_parser.dart';

typedef _Edge = (String, String, String);

final _markup = RegExp(r'[*_`$\\]');

/// Layered flow diagram. Nodes take the width of their label within limits,
/// edges are curves and labels sit on pills. Node order follows the layout,
/// not the source, so node labels stay out of selection.
class FabricFlow extends StatelessWidget {
  const FabricFlow(this.view, {super.key});
  final FabricBinding view;
  @override
  Widget build(BuildContext context) {
    final horizontal = view.block.value('dir').toUpperCase() == 'LR';
    final nodes = <String, String>{};
    final edges = <_Edge>[];
    final plain = <String>[];
    for (final line in view.block.items) {
      final m = fabricEdge.firstMatch(line);
      if (m == null) {
        plain.add(line);
        continue;
      }
      // `A[]` keeps the identifier or an earlier label.
      for (final i in [1, 3]) {
        final id = m[i]!;
        nodes.putIfAbsent(id, () => id);
        if ((m[i + 1] ?? '').trim().isNotEmpty) nodes[id] = m[i + 1]!;
      }
      edges.add((m[1]!, m[3]!, m[5] ?? ''));
    }
    if (nodes.isEmpty) return view.markdown(view.block.body);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final text = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 13,
      height: 1.35,
      fontWeight: FontWeight.w500,
    );
    // Layer the acyclic portion. Break a cycle at its first remaining node
    // without dropping its return edge or recursing through a user graph.
    final remaining = nodes.keys.toSet();
    final layers = <List<String>>[];
    while (remaining.isNotEmpty) {
      final incoming = {
        for (final e in edges)
          if (remaining.contains(e.$1)) e.$2,
      };
      final ready = remaining.difference(incoming);
      if (ready.isEmpty) ready.add(remaining.first);
      layers.add(ready.toList());
      remaining.removeAll(ready);
    }
    final measure = TextPainter(textDirection: TextDirection.ltr, maxLines: 3);
    final sizes = <String, Size>{};
    for (final (id, label) in nodes.entries.map((e) => (e.key, e.value))) {
      measure
        ..text = TextSpan(text: label.replaceAll(_markup, ''), style: text)
        ..layout(maxWidth: 160 - Space.md * 2);
      sizes[id] = Size(
        math.max(72, measure.width + Space.md * 2 + 2),
        math.max(40, measure.height + Space.sm * 2 + 2),
      );
    }
    measure.dispose();
    final labelled = edges.any((e) => e.$3.isNotEmpty);
    const gap = Space.lg;
    final step = labelled ? 64.0 : 44.0;
    final positions = <String, Rect>{};
    double across(List<String> layer) =>
        layer.fold<double>(0, (a, id) {
          final s = sizes[id]!;
          return a + (horizontal ? s.height : s.width);
        }) +
        gap * (layer.length - 1);
    final span = layers.map(across).fold<double>(0, math.max);
    var along = 0.0;
    for (final layer in layers) {
      final depth = layer
          .map((id) => horizontal ? sizes[id]!.width : sizes[id]!.height)
          .fold<double>(0, math.max);
      var at = (span - across(layer)) / 2;
      for (final id in layer) {
        final s = sizes[id]!;
        positions[id] = horizontal
            ? Rect.fromLTWH(
                along + (depth - s.width) / 2,
                at,
                s.width,
                s.height,
              )
            : Rect.fromLTWH(
                at,
                along + (depth - s.height) / 2,
                s.width,
                s.height,
              );
        at += (horizontal ? s.height : s.width) + gap;
      }
      along += depth + step;
    }
    final focus = view.read('node');
    Set<String> trace(bool forward) {
      final visited = <String>{?focus};
      final stack = visited.toList();
      while (stack.isNotEmpty) {
        final id = stack.removeLast();
        for (final (a, b, _) in edges) {
          final next = forward ? b : a;
          if (id == (forward ? a : b) && visited.add(next)) stack.add(next);
        }
      }
      return visited;
    }

    final active = {...trace(true), ...trace(false)};
    // Return edges loop outside the graph on the trailing side.
    final loops = edges.any((e) {
      final a = positions[e.$1]!, b = positions[e.$2]!;
      return horizontal ? b.left < a.right : b.top < a.bottom;
    });
    final outer = positions.values.reduce((a, b) => a.expandToInclude(b));
    final bounds = Rect.fromLTRB(
      outer.left - (loops && horizontal ? Space.lg : Space.xs),
      outer.top - (loops && !horizontal ? Space.lg : Space.xs),
      outer.right +
          (loops
              ? (horizontal
                    ? Space.lg
                    : labelled
                    ? 160
                    : Space.xxl)
              : Space.xs),
      outer.bottom +
          (loops
              ? (horizontal
                    ? labelled
                          ? Space.huge
                          : Space.xxl
                    : Space.lg)
              : Space.xs),
    );
    final shift = -bounds.topLeft;
    final placed = {
      for (final e in positions.entries) e.key: e.value.shift(shift),
    };
    final graph = CustomPaint(
      painter: _Edges(
        edges,
        placed,
        horizontal,
        active,
        focus != null,
        cs,
        theme.textTheme.labelSmall!,
      ),
      child: SizedBox(
        width: bounds.width,
        height: bounds.height,
        child: Stack(
          children: [
            for (final id in nodes.keys)
              Positioned.fromRect(
                rect: placed[id]!,
                child: Material(
                  // Edges end at the border, so a translucent node keeps
                  // the host's tone on paper, glass and page alike.
                  color: active.contains(id)
                      ? cs.primaryContainer
                      : cs.onSurface.withValues(
                          alpha: theme.brightness == Brightness.dark ? .1 : .05,
                        ),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: Corners.all(Corners.md),
                    side: BorderSide(
                      color: active.contains(id)
                          ? cs.primary
                          : cs.outlineVariant,
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => view.set('node', focus == id ? '' : id),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                        ),
                        child: view.markdown(
                          nodes[id]!,
                          selectable: false,
                          style: text.copyWith(
                            color: active.contains(id)
                                ? cs.onPrimaryContainer
                                : cs.onSurface,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, size) => bounds.width <= size.maxWidth
              ? Center(child: graph)
              : FittedBox(fit: BoxFit.scaleDown, child: graph),
        ),
        for (final line in plain) view.markdown(line),
      ],
    );
  }
}

class _Edges extends CustomPainter {
  _Edges(
    this.edges,
    this.nodes,
    this.horizontal,
    this.active,
    this.focused,
    this.colors,
    this.labelStyle,
  );
  final TextStyle labelStyle;
  final List<_Edge> edges;
  final Map<String, Rect> nodes;
  final bool horizontal, focused;
  final Set<String> active;
  final ColorScheme colors;
  bool _forward(_Edge e) {
    final a = nodes[e.$1]!, b = nodes[e.$2]!;
    return horizontal ? b.left >= a.right : b.top >= a.bottom;
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Edges sharing a side spread along it, ordered by where they lead, so
    // neither the curves nor their labels sit on top of each other.
    final outs = <String, List<int>>{}, ins = <String, List<int>>{};
    for (final (i, e) in edges.indexed) {
      if (!_forward(e)) continue;
      outs.putIfAbsent(e.$1, () => []).add(i);
      ins.putIfAbsent(e.$2, () => []).add(i);
    }
    double cross(Rect r) => horizontal ? r.center.dy : r.center.dx;
    for (final list in outs.values) {
      list.sort(
        (x, y) =>
            cross(nodes[edges[x].$2]!).compareTo(cross(nodes[edges[y].$2]!)),
      );
    }
    for (final list in ins.values) {
      list.sort(
        (x, y) =>
            cross(nodes[edges[x].$1]!).compareTo(cross(nodes[edges[y].$1]!)),
      );
    }
    Offset port(List<int>? list, int i, Rect r) {
      final n = list?.length ?? 0;
      if (n < 2) return Offset.zero;
      final side = horizontal ? r.height : r.width;
      final spread = math.min(side * .6, (n - 1) * Space.xl);
      final at = -spread / 2 + spread * list!.indexOf(i) / (n - 1);
      return horizontal ? Offset(0, at) : Offset(at, 0);
    }

    final outer = nodes.values.reduce((a, b) => a.expandToInclude(b));
    for (final (i, (from, to, label)) in edges.indexed) {
      final a = nodes[from]!, b = nodes[to]!;
      final forward = _forward(edges[i]);
      final Offset start, end, c1, c2;
      if (forward) {
        start =
            (horizontal ? a.centerRight : a.bottomCenter) +
            port(outs[from], i, a);
        end = (horizontal ? b.centerLeft : b.topCenter) + port(ins[to], i, b);
        final pull = (horizontal ? end.dx - start.dx : end.dy - start.dy) / 2;
        c1 = start + (horizontal ? Offset(pull, 0) : Offset(0, pull));
        c2 = end - (horizontal ? Offset(pull, 0) : Offset(0, pull));
      } else {
        // Leave each layer through the gap beside it. The entire return
        // segment, including its label, clears even the deepest sibling.
        start = horizontal ? a.centerRight : a.bottomCenter;
        end = horizontal ? b.centerLeft : b.topCenter;
        final far = horizontal
            ? (outer.bottom + size.height) / 2
            : (outer.right + size.width) / 2;
        c1 = horizontal
            ? Offset(a.right + Space.md, far)
            : Offset(far, a.bottom + Space.md);
        c2 = horizontal
            ? Offset(b.left - Space.md, far)
            : Offset(far, b.top - Space.md);
      }
      final lit = active.contains(from) && active.contains(to);
      final color = lit
          ? colors.primary
          : focused
          ? colors.outlineVariant
          : colors.outline;
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = lit ? 2 : 1.5
        ..strokeCap = StrokeCap.round
        ..color = color;
      // Stop the line at the arrow's base so the tip stays sharp.
      final approach = horizontal
          ? Offset(c2.dx, end.dy)
          : Offset(end.dx, c2.dy);
      final theta = (end - (forward ? c2 : approach)).direction;
      final tip = end - Offset.fromDirection(theta, 1);
      final base = tip - Offset.fromDirection(theta, 7);
      final path = Path()..moveTo(start.dx, start.dy);
      if (forward) {
        path.cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, base.dx, base.dy);
      } else {
        path
          ..lineTo(horizontal ? c1.dx : start.dx, horizontal ? start.dy : c1.dy)
          ..lineTo(c1.dx, c1.dy)
          ..lineTo(c2.dx, c2.dy)
          ..lineTo(approach.dx, approach.dy)
          ..lineTo(base.dx, base.dy);
      }
      canvas.drawPath(path, paint);
      canvas.drawPath(
        Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(
            (base + Offset.fromDirection(theta + math.pi / 2, 4)).dx,
            (base + Offset.fromDirection(theta + math.pi / 2, 4)).dy,
          )
          ..lineTo(
            (base + Offset.fromDirection(theta - math.pi / 2, 4)).dx,
            (base + Offset.fromDirection(theta - math.pi / 2, 4)).dy,
          )
          ..close(),
        Paint()..color = color,
      );
      if (label.isEmpty) continue;
      final mid = forward ? (start + c1 * 3 + c2 * 3 + end) / 8 : (c1 + c2) / 2;
      final text = TextPainter(
        text: TextSpan(
          text: label,
          style: labelStyle.copyWith(
            color: lit ? colors.onSecondaryContainer : colors.onSurfaceVariant,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 2,
        ellipsis: '…',
      )..layout(maxWidth: horizontal ? 96 : 128);
      final pill = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: mid,
          width: text.width + Space.sm * 2,
          height: text.height + Space.xs * 2,
        ),
        const Radius.circular(Corners.full),
      );
      canvas.drawRRect(
        pill,
        Paint()
          ..color = lit
              ? colors.secondaryContainer
              : colors.surfaceContainerHighest,
      );
      canvas.drawRRect(
        pill,
        Paint()
          ..style = PaintingStyle.stroke
          ..color = colors.outlineVariant,
      );
      text.paint(canvas, mid - text.size.center(Offset.zero));
      text.dispose();
    }
  }

  @override
  bool shouldRepaint(_Edges old) =>
      horizontal != old.horizontal ||
      focused != old.focused ||
      colors != old.colors ||
      labelStyle != old.labelStyle ||
      !listEquals(edges, old.edges) ||
      !mapEquals(nodes, old.nodes) ||
      !setEquals(active, old.active);
}
