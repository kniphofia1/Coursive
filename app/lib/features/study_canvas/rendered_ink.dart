import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../widgets/ui_fabric/components/formula.dart';
import 'handwriting_fonts.dart';
import 'study_document.dart';
import 'study_ink_alignment.dart';
import 'study_shape.dart';

typedef InkLabel = ({Rect bounds, InkBeautifyGroup group});

/// Shared by the canvas, document readers and exporters after projection.
class RenderedInkLayer {
  final hidden = <String>{};
  final vectors = <StudyStroke>[];
  final labels = <InkLabel>[];
  RenderedInkLayer(Iterable<InkBeautifyGroup> groups, InkLookup lookup) {
    for (final g in groups) {
      final src = g.sourceStrokeIds.map(lookup).nonNulls.toList();
      if (src.length != g.sourceStrokeIds.length || g.original || g.item.kind == 'keep_raw') continue;
      if (g.mode == InkStyle.aligned) {
        final fitted = alignedInkSamples(src);
        if (fitted == null) continue;
        vectors.addAll(fitted);
      } else if (g.item.kind == 'shape') {
        final shape = fitShape(src, g.item);
        if (shape == null) continue;
        vectors.add(shape);
      } else {
        labels.add((bounds: InkBeautifyGroup.box(src), group: g));
      }
      hidden.addAll(g.sourceStrokeIds);
    }
  }

  static StudyStroke? fitShape(List<StudyStroke> src, InkBeautifyItem block) {
    final points = [
      for (final s in src)
        for (final p in s.points) p.p,
    ];
    if (points.length == 2) points.insert(1, Offset.lerp(points.first, points.last, .5)!);
    final shape = recognizeStudyShape(points);
    if (shape == null || shape.kind != block.shape && !(shape.kind == 'circle' && block.shape == 'ellipse')) {
      return null;
    }
    final samples = <InkPoint>[];
    for (final (i, p) in shape.points.indexed) {
      if (block.sketch && i > 0) {
        final a = shape.points[i - 1], v = p - a;
        // Jitter only interior points. Every corner and arrow tip is invariant.
        if (v.distance > 6) {
          samples.add(
            InkPoint(
              (a + p) / 2 +
                  Offset(-v.dy, v.dx) / v.distance * math.min(1.2, v.distance * .024) * math.sin(i * 5),
              1,
            ),
          );
        }
      }
      samples.add(InkPoint(p, 1));
    }
    return src.first.withPoints(samples);
  }

  Iterable<StudyStroke> strokes(Iterable<StudyStroke> raw) sync* {
    yield* raw.where((s) => !hidden.contains(s.id));
    yield* vectors;
  }

  Iterable<Widget> widgets({Offset origin = Offset.zero, bool Function(InkBeautifyGroup)? dark}) sync* {
    for (final label in labels) {
      yield Positioned.fromRect(
        rect: label.bounds.shift(-origin),
        child: IgnorePointer(child: InkBlockView(label.group, dark: dark?.call(label.group) ?? false)),
      );
    }
  }
}

class InkBlockView extends StatefulWidget {
  const InkBlockView(this.group, {super.key, this.dark = false, this.proof = true});
  final InkBeautifyGroup group;
  final bool dark, proof;
  @override
  State<InkBlockView> createState() => _InkBlockViewState();
}

class _InkBlockViewState extends State<InkBlockView> {
  final fonts = HandwritingFontManager.instance;
  void load() {
    final g = widget.group;
    if (g.mode == InkStyle.handwritten && g.item.kind == 'text' && !fonts.failed.contains(g.fontFamily)) {
      unawaited(fonts.ensure(g.fontFamily));
    }
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(InkBlockView old) {
    super.didUpdateWidget(old);
    if (old.group.fontFamily != widget.group.fontFamily || old.group.mode != widget.group.mode) load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: fonts,
    builder: (_, _) {
      final g = widget.group, b = g.item;
      final hand = g.mode == InkStyle.handwritten;
      final color = Color(widget.dark ? inkOnDark(b.color) : b.color);
      final style = TextStyle(
        fontFamily: hand ? fonts.family(g.fontFamily) : null,
        fontFamilyFallback: hand ? const ['Kaiti SC', 'KaiTi', 'STKaiti', 'serif'] : null,
        fontSize: 32,
        color: color,
        height: 1.1,
        decoration: TextDecoration.none,
        fontWeight: FontWeight.normal,
      );
      final uncertain = widget.proof && b.uncertainSpans.isNotEmpty;
      return ClipRect(
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: uncertain ? const Border(bottom: BorderSide(color: Color(0xffed9e28), width: 1.5)) : null,
          ),
          child: LayoutBuilder(
            builder: (_, constraints) {
              final rows = math.max(1, b.text.split('\n').length);
              final width = math.max(36.0, 36 * rows * constraints.maxWidth / constraints.maxHeight);
              final mathBlock = b.kind == 'math';
              final highlights = uncertain ? RegExp(b.uncertainSpans.map(RegExp.escape).join('|')) : null;
              final spans = <InlineSpan>[];
              if (highlights != null && !mathBlock) {
                b.text.splitMapJoin(
                  highlights,
                  onMatch: (m) {
                    spans.add(
                      TextSpan(
                        text: m[0],
                        style: const TextStyle(backgroundColor: Color(0x55ffbb33)),
                      ),
                    );
                    return '';
                  },
                  onNonMatch: (s) {
                    spans.add(TextSpan(text: s));
                    return '';
                  },
                );
              }
              return FittedBox(
                fit: BoxFit.contain,
                alignment: Alignment.centerLeft,
                child: mathBlock
                    ? FabricMath(b.text, style: style)
                    : ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: width),
                        child: Text.rich(
                          TextSpan(text: spans.isEmpty ? b.text : null, children: spans),
                          style: style,
                          textScaler: TextScaler.noScaling,
                        ),
                      ),
              );
            },
          ),
        ),
      );
    },
  );
}
