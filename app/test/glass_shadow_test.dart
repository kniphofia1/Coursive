import 'dart:ui' as ui;

import 'package:coursive/theme/glass.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

List<ui.Image> trackImages() {
  final previous = ui.Image.onCreate;
  final images = <ui.Image>[];
  ui.Image.onCreate = (image) {
    previous?.call(image);
    images.add(image);
  };
  addTearDown(() => ui.Image.onCreate = previous);
  return images;
}

Widget pane({
  Size size = const Size(160.25, 44),
  double ratio = 2.5,
  double radius = 12,
  bool dark = false,
  bool backdrop = false,
  bool glass = true,
  GlassDepth depth = GlassDepth.bar,
  Widget? child,
}) => MediaQuery(
  data: MediaQueryData(devicePixelRatio: ratio),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: Theme(
      data: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [GlassStyle(enabled: glass)],
      ),
      child: Center(
        child: GlassBackdropScope(
          enabled: backdrop,
          child: GlassSurface(
            radius: radius,
            depth: depth,
            child: SizedBox.fromSize(size: size, child: child),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('only the shadow is cached, with full padding and a live child', (t) async {
    final images = trackImages();
    final count = ValueNotifier(0);
    addTearDown(count.dispose);
    Widget control() => pane(
      child: ValueListenableBuilder(
        valueListenable: count,
        builder: (_, value, _) =>
            TextButton(onPressed: () => count.value++, child: Text('Tap $value')),
      ),
    );
    await t.pumpWidget(control());
    final first = images.single;
    expect(first.width, ((160.25 + 128) * 2.5).ceil());
    expect(first.height, (44 + 128) * 2.5);
    await t.tap(find.byType(TextButton));
    await t.pumpAndSettle();
    await t.pumpWidget(control());
    expect(find.text('Tap 1'), findsOneWidget);
    expect(
      t.getSemantics(find.byType(TextButton)).getSemanticsData().hasAction(ui.SemanticsAction.tap),
      isTrue,
    );
    expect(images.single, same(first));
    expect(first.debugDisposed, isFalse);
    await t.pumpWidget(const SizedBox());
    expect(first.debugDisposed, isTrue);
  });

  testWidgets('changing shape, tone, elevation, size or DPR replaces the texture', (t) async {
    final images = trackImages();
    await t.pumpWidget(pane());
    for (final next in [
      pane(radius: 22),
      pane(radius: 22, dark: true),
      pane(radius: 22, dark: true, depth: GlassDepth.float),
      pane(radius: 22, dark: true, depth: GlassDepth.float, ratio: 2),
      pane(radius: 22, dark: true, depth: GlassDepth.float, ratio: 2, size: const Size(220, 48)),
    ]) {
      final old = images.last;
      await t.pumpWidget(next);
      expect(old.debugDisposed, isTrue);
      expect(images.where((item) => !item.debugDisposed), hasLength(1));
    }
    expect(images.last.width, (220 + 128) * 2);
    await t.pumpWidget(pane(backdrop: true));
    expect(images.every((item) => item.debugDisposed), isTrue);
  });

  testWidgets('large panes use vector shadows once the shared allocation is full', (t) async {
    final images = trackImages();
    Widget large() => pane(size: const Size(500, 500));
    await t.pumpWidget(Stack(alignment: Alignment.topLeft, children: [large(), large()]));
    expect(images, hasLength(1));
    await t.pumpWidget(const SizedBox());
    expect(images.single.debugDisposed, isTrue);
    await t.pumpWidget(large());
    expect(images, hasLength(2));
    await t.pumpWidget(pane(ratio: 16));
    expect(images.last.debugDisposed, isTrue);
    expect(images, hasLength(2));
  });

  testWidgets('the cached shadow matches both blurs and the outer cutout', (t) async {
    final key = GlobalKey();
    Future<List<int>> sample({required bool cached}) async {
      // An opaque pane keeps the same tint in both scopes and isolates the shadow.
      await t.pumpWidget(
        Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 320,
              height: 200,
              child: ColoredBox(
                color: Colors.white,
                child: pane(
                  size: const Size(160, 44),
                  depth: GlassDepth.float,
                  glass: false,
                  backdrop: !cached,
                  dark: true,
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2.5);
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          return bytes!.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      }))!;
    }

    final direct = await sample(cached: false);
    final cached = await sample(cached: true);
    int worst = 0;
    for (var i = 0; i < direct.length; i++) {
      final delta = (direct[i] - cached[i]).abs();
      if (delta > worst) worst = delta;
    }
    expect(worst, lessThanOrEqualTo(3));
  });

  testWidgets('other platforms keep direct shadow painting', (t) async {
    final images = trackImages();
    await t.pumpWidget(pane());
    expect(images, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
