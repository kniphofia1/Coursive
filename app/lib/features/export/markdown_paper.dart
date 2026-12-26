import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../widgets/coursive_markdown.dart';
import '../study_canvas/study_card.dart';
import '../study_canvas/rendered_ink.dart';
import '../study_canvas/handwriting_fonts.dart';
import '../study_canvas/ink_beautify.dart';

typedef PaperTile = ({Rect region, Uint8List bytes});
typedef PaperLayout = ({double height, List<PaperTile> tiles});

class _PaperBoundary extends RenderRepaintBoundary {
  Future<ui.Image> tile(Rect bounds, double ratio) => (layer! as OffsetLayer).toImage(bounds, pixelRatio: ratio);
}

class _Capture extends SingleChildRenderObjectWidget {
  const _Capture({required super.key, required super.child});
  @override
  RenderObject createRenderObject(BuildContext context) => _PaperBoundary();
}

/// Lay out the complete unscaled document once. Rasterize bounded strips,
/// independent of the current scroll offset and the device screen resolution.
Future<PaperLayout> renderPaper(BuildContext context, StudyCard card) async {
  final key = GlobalKey();
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: -10000,
      top: 0,
      width: card.paperWidth,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _Capture(
            key: key,
            child: Material(
              color: const Color(0xfffbfcfe),
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: CoursiveMarkdown(
                  card.text,
                  allowRemoteImages: false,
                  onRef: (_) {},
                  style: const TextStyle(fontSize: 16, height: 1.55, color: Color(0xff172333)),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  Overlay.of(context).insert(entry);
  try {
    await WidgetsBinding.instance.endOfFrame;
    final boundary = key.currentContext!.findRenderObject()! as _PaperBoundary;
    final height = boundary.size.height, width = card.paperWidth;
    final tiles = <PaperTile>[];
    final ratio = math.min(3.0, 4096 / width);
    for (double y = 0; y < height; y += 768) {
      final region = Rect.fromLTWH(0, y, width, math.min(768, height - y));
      final image = await boundary.tile(region, ratio);
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        tiles.add((region: region, bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes)));
      } finally {
        image.dispose();
      }
    }
    return (height: height, tiles: tiles);
  } finally {
    entry.remove();
    entry.dispose();
  }
}

/// Shape the same glyphs and LaTeX as the live layer. Bound both pixel axes.
Future<PaperTile> captureInkLabel(BuildContext context, InkLabel label) async {
  final group = label.group, rect = label.bounds;
  if (group.mode == InkStyle.handwritten && group.item.kind == 'text') {
    await HandwritingFontManager.instance.ensure(group.fontFamily, remote: false);
  }
  if (!context.mounted) throw StateError('closed');
  final key = GlobalKey();
  final ratio = math.min(4096 / rect.longestSide, math.max(4.0, 120 / rect.shortestSide));
  final size = rect.size * ratio;
  final entry = OverlayEntry(
    builder: (_) => Positioned(
      left: -10000,
      top: 0,
      width: size.width,
      height: size.height,
      child: IgnorePointer(
        child: ExcludeSemantics(
          child: _Capture(
            key: key,
            child: Material(type: MaterialType.transparency, child: InkBlockView(group, proof: false)),
          ),
        ),
      ),
    ),
  );
  Overlay.of(context).insert(entry);
  try {
    await WidgetsBinding.instance.endOfFrame;
    final boundary = key.currentContext!.findRenderObject()! as _PaperBoundary;
    final image = await boundary.tile(Offset.zero & size, 1);
    try {
      final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return (region: rect, bytes: Uint8List.sublistView(data));
    } finally {
      image.dispose();
    }
  } finally {
    entry.remove();
    entry.dispose();
  }
}
