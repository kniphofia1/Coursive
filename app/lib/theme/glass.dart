import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'tokens.dart';

/// The app's glass material: translucent, frosted chrome that floats over
/// content (the phone dock, canvas toolbars, the canvas composer). Pages,
/// cards and lists stay tonal Material 3 surfaces; glass is only for what
/// floats above them, so it reads as a layer rather than a texture.
///
/// Design notes, not code, from FlClash's surface guidance
/// (https://github.com/chen08209/FlClash, .agents/surfaces.md, read
/// 2026-11-03): surfaces separate by a step in lightness rather than a
/// border, glass replaces fills only on floating chrome, the tint comes
/// from the scheme's container surface in dark mode and from white in
/// light mode, and the shadow is drawn outside the pane so it never shows
/// through. The frost, rim and sheen here are drawn independently.
@immutable
class GlassStyle extends ThemeExtension<GlassStyle> {
  const GlassStyle({this.enabled = true});

  /// False under 液态玻璃 off or high contrast: panes become opaque tonal
  /// surfaces with the same shape and rim.
  final bool enabled;

  static GlassStyle of(BuildContext context) =>
      Theme.of(context).extension<GlassStyle>() ?? const GlassStyle();

  @override
  GlassStyle copyWith({bool? enabled}) =>
      GlassStyle(enabled: enabled ?? this.enabled);

  @override
  GlassStyle lerp(GlassStyle? other, double t) =>
      t < .5 ? this : (other ?? this);
}

/// High-frequency pen input can retain the pane tint and rim without sampling
/// the canvas underneath every floating control on every frame.
class GlassBackdropScope extends InheritedWidget {
  const GlassBackdropScope({
    super.key,
    required this.enabled,
    required super.child,
  });
  final bool enabled;
  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<GlassBackdropScope>()
          ?.enabled ??
      true;
  @override
  bool updateShouldNotify(GlassBackdropScope old) => old.enabled != enabled;
}

/// How much a pane lifts off what is under it.
enum GlassDepth {
  /// Toolbars and docks: thin frost, light tint.
  bar,

  /// Message bubbles and panels holding text: denser tint for reading.
  panel,

  /// Menus and the composer: the densest, nearly opaque.
  float,
}

/// A frosted pane in the shape of [radius] (a continuous superellipse).
/// Inside a [BackdropGroup] the panes share one backdrop capture.
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.radius = Corners.xl,
    this.depth = GlassDepth.bar,
    this.padding = EdgeInsets.zero,
    this.tint,
    this.shadow = true,
    this.selected = false,
  });

  final Widget child;
  final double radius;
  final GlassDepth depth;
  final EdgeInsetsGeometry padding;

  /// Replaces the neutral tint, e.g. with primary container for the user's
  /// own messages.
  final Color? tint;
  final bool shadow;

  /// Draws the rim in the primary colour (a drop target accepting, a pane in focus).
  final bool selected;

  /// The fill the pane paints over its frost; tests compose it over the
  /// backdrop to measure contrast.
  static Color fillOf(
    BuildContext context, {
    GlassDepth depth = GlassDepth.bar,
    Color? tint,
  }) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final on = GlassStyle.of(context).enabled;
    final base =
        tint ??
        (dark
            ? Color.lerp(cs.surfaceContainerHigh, cs.surfaceBright, .35)!
            : cs.surfaceContainerLowest);
    if (!on) return Color.alphaBlend(base, cs.surface);
    final alpha = switch (depth) {
      GlassDepth.bar => dark ? .58 : .62,
      GlassDepth.panel => dark ? .74 : .78,
      GlassDepth.float => dark ? .86 : .88,
    };
    return base.withValues(alpha: alpha);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final on = GlassStyle.of(context).enabled;
    final shape = RoundedSuperellipseBorder(
      borderRadius: BorderRadius.circular(radius),
    );
    Widget pane = CustomPaint(
      foregroundPainter: _Rim(
        shape: shape,
        dark: dark,
        accent: selected ? cs.primary : null,
      ),
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: shape,
          color: fillOf(context, depth: depth, tint: tint),
        ),
        // Ink paints on the pane, above the frost, not on the page below.
        child: Material(
          type: MaterialType.transparency,
          shape: shape,
          clipBehavior: Clip.antiAlias,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
    final backdrop = GlassBackdropScope.of(context);
    if (on && backdrop) {
      final sigma = switch (depth) {
        GlassDepth.bar => 16.0,
        GlassDepth.panel => 22.0,
        GlassDepth.float => 28.0,
      };
      pane = ClipPath(
        clipper: ShapeBorderClipper(shape: shape),
        child: BackdropFilter.grouped(
          filter: ui.ImageFilter.compose(
            outer: _saturate(dark ? 1.5 : 1.8),
            inner: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
          ),
          child: pane,
        ),
      );
    }
    if (!shadow) return pane;
    return DecoratedBox(
      decoration: _OuterShadow(
        cache: defaultTargetPlatform == TargetPlatform.android && !backdrop,
        shape: shape,
        dark: dark,
        deep: depth != GlassDepth.bar,
      ),
      child: pane,
    );
  }
}

/// Saturation as a colour matrix (luminance weights from Rec. 709).
ui.ColorFilter _saturate(double s) {
  const r = .2126, g = .7152, b = .0722;
  final i = 1 - s;
  return ui.ColorFilter.matrix(<double>[
    r * i + s, g * i, b * i, 0, 0, //
    r * i, g * i + s, b * i, 0, 0,
    r * i, g * i, b * i + s, 0, 0,
    0, 0, 0, 1, 0,
  ]);
}

/// A light catching the upper edge, fading along the sides, and a hairline
/// that keeps the pane's edge on light content.
class _Rim extends CustomPainter {
  _Rim({required this.shape, required this.dark, this.accent});
  final ShapeBorder shape;
  final bool dark;
  final Color? accent;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final path = shape.getInnerPath(rect.deflate(.5));
    canvas.drawPath(
      shape.getOuterPath(rect),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .6
        ..color = Colors.black.withValues(alpha: dark ? .5 : .07),
    );
    if (accent != null) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = accent!,
      );
      return;
    }
    final light = Colors.white.withValues(alpha: dark ? .2 : .85);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            light,
            light.withValues(alpha: 0),
            Colors.white.withValues(alpha: dark ? .05 : .3),
          ],
          stops: const [0, .55, 1],
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(_Rim o) =>
      o.dark != dark || o.accent != accent || o.shape != shape;
}

/// The pane's shadow, clipped to outside the pane so the glass stays clear.
class _OuterShadow extends Decoration {
  const _OuterShadow({
    required this.shape,
    required this.dark,
    required this.deep,
    required this.cache,
  });
  static const margin = 64.0;
  final bool cache;
  final ShapeBorder shape;
  final bool dark, deep;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ShadowPainter(this);

  @override
  bool operator ==(Object other) =>
      other is _OuterShadow &&
      shape == other.shape &&
      dark == other.dark &&
      deep == other.deep &&
      cache == other.cache;

  @override
  int get hashCode => Object.hash(shape, dark, deep, cache);

  void paint(Canvas canvas, Offset offset, Size size) {
    final rect = Offset.zero & size;
    final outline = shape.getOuterPath(rect);
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.clipPath(
      Path.combine(
        PathOperation.difference,
        Path()..addRect(rect.inflate(margin)),
        outline,
      ),
    );
    final a = dark ? .42 : .1;
    canvas.drawPath(
      outline.shift(Offset(0, deep ? 10 : 6)),
      Paint()
        ..color = Colors.black.withValues(alpha: a)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, deep ? 18 : 12),
    );
    canvas.drawPath(
      outline.shift(const Offset(0, 1)),
      Paint()
        ..color = Colors.black.withValues(alpha: a * .6)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
    );
    canvas.restore();
  }
}

// BoxPainter owns only the shadow. The rim, tint and controls stay live.
// DecoratedBox disposes its painter on a style change or detach.
class _ShadowPainter extends BoxPainter {
  _ShadowPainter(this.shadow);
  final _OuterShadow shadow;
  // Shared by all panes. Fall back to vectors instead of downsampling.
  static const _limit = 4 * 1024 * 1024;
  static int _pixels = 0;
  ui.Image? _image;
  (Size, double)? _key;

  void _release() {
    final image = _image;
    if (image == null) return;
    _pixels -= image.width * image.height;
    image.dispose();
    _image = null;
    _key = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  ui.Image? _texture(Size size, double ratio) {
    if (!shadow.cache) return null;
    if (_key == (size, ratio)) return _image;
    _release();
    const margin = _OuterShadow.margin;
    final bounds = (Offset.zero & size).inflate(margin);
    if (size.isEmpty ||
        !ratio.isFinite ||
        ratio <= 0 ||
        bounds.longestSide * ratio > 4096) {
      return null;
    }
    final width = (bounds.width * ratio).ceil();
    final height = (bounds.height * ratio).ceil();
    if (_pixels + width * height > _limit) return null;

    final recorder = ui.PictureRecorder();
    final target = Canvas(recorder)..scale(ratio);
    shadow.paint(target, const Offset(margin, margin), size);
    final picture = recorder.endRecording();
    try {
      _image = picture.toImageSync(width, height);
      _pixels += width * height;
      _key = (size, ratio);
      return _image;
    } finally {
      picture.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    final ratio = configuration.devicePixelRatio ?? 1;
    final image = _texture(size, ratio);
    if (image == null) {
      shadow.paint(canvas, offset, size);
      return;
    }
    const margin = _OuterShadow.margin;
    canvas.save();
    canvas.translate(offset.dx - margin, offset.dy - margin);
    canvas.scale(1 / ratio);
    canvas.drawImage(
      image,
      Offset.zero,
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
  }
}
