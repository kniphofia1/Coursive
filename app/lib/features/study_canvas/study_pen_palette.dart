import '../../theme/tokens.dart';
import '../../theme/glass.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'canvas_toolbar_layout.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../l10n/l10n.dart';

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'study_document.dart';

const _quickColors = [
  0xff26354a,
  0xff6254d7,
  0xffe65365,
  0xff7d5f4c,
  0xff9a68ce,
  0xff2382ce,
  0xff2d8986,
  0xffffd34f,
  0xffea7b3c,
  0xffffffff,
];

mixin StudyPenPalette on DrawingToolsBase {
  int get _penRotation => switch (penPlacement.edge) {
    StudyDockEdge.left => 1,
    StudyDockEdge.right => 3,
    StudyDockEdge.top => 2,
    StudyDockEdge.bottom => 0,
  };

  Widget _palettePen({
    required Widget child,
    required String label,
    required VoidCallback pick,
    required bool selected,
    required bool vertical,
    Key? key,
    GlobalKey? anchor,
    VoidCallback? settings,
  }) => Tooltip(
    message: label,
    child: SizedBox(
      key: anchor,
      width: CanvasToolbarLayout.touch ? 44 : (vertical ? 36 : 24),
      height: CanvasToolbarLayout.touch ? 44 : (vertical ? 24 : 36),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: CanvasInkTool(
          inkKey: key,
          onTap: pick,
          onLongPress: settings,
          child: RotatedBox(
            quarterTurns: _penRotation,
            child: AnimatedSlide(
              duration: Motion.durationOf(context, Motion.short3),
              offset: selected ? Offset.zero : const Offset(0, .035),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );

  // The first pen contact can switch from selection to drawing between
  // workspace builds. Only the current preset, color and width can light up.
  Widget _penChoice(bool matches, Widget Function(bool) button) =>
      matches ? canvasScope.bars.toolbarChoice(() => canvasScope.viewport.inking, button) : button(false);

  Widget _presetButton(int i, bool vertical) => _penChoice(
    i == presetIndex,
    (selected) => _palettePen(
      vertical: vertical,
      label: l10n.penSelectHint(presets[i].displayName),
      key: i == 0 ? const ValueKey('study-tool-pen') : ValueKey('study-pen-$i'),
      anchor: penItemKeys.putIfAbsent(i, GlobalKey.new),
      selected: selected,
      pick: () {
        if (i == presetIndex && canvasScope.viewport.inking && !canvasScope.edits.wholeCardSelected) {
          penSettings();
        } else {
          pickPen(i);
        }
      },
      settings: () {
        pickPen(i);
        penSettings();
      },
      child: CustomPaint(painter: _PalettePenPainter(presets[i].color, presets[i].brush.family)),
    ),
  );

  Widget _colorButton(int color) => _penChoice(
    penColor == color,
    (selected) => Tooltip(
      message: l10n.canvasColorHint(canvasHex(color)),
      child: CanvasInkTool(
        inkKey: ValueKey('study-pen-color-$color'),
        onTap: () => quickPen(color: color),
        onLongPress: () => advancedPenSettings(tab: 1),
        child: SizedBox.square(
          dimension: CanvasToolbarLayout.touch ? 44 : Space.lg,
          child: Center(
            child: Container(
              width: CanvasToolbarLayout.touch ? Space.xl : Space.lg,
              height: CanvasToolbarLayout.touch ? Space.xl : Space.lg,
              decoration: BoxDecoration(
                color: Color(color),
                borderRadius: Corners.all(Corners.xs),
                border: Border.all(
                  color: color == 0xffffffff ? StudyChrome.of(context).line : Colors.transparent,
                ),
              ),
              child: selected
                  ? Icon(
                      Icons.check,
                      size: CanvasToolbarLayout.touch ? 16 : 12,
                      color: Color(color).computeLuminance() > .18 ? Colors.black : Colors.white,
                    )
                  : null,
            ),
          ),
        ),
      ),
    ),
  );

  // On phones, keep the current pen and selection modes within one swipe.
  bool get _compactDock =>
      CanvasToolbarLayout.touch &&
      (penPlacement.vertical ? canvasScope.viewport.size.height : canvasScope.bars.chromeWidth) < 680;

  // The zoom controls share the bottom edge. Stop the initial viewport
  // between tools so the fade never leaves a sliced swatch beside the handle.
  double? get _paletteLength {
    if (penPlacement.vertical) return null;
    final reserved = canvasScope.bars.showZoomControls &&
        !canvasScope.bars.zoomAbovePens &&
        penPlacement.edge == StudyDockEdge.bottom;
    if (!CanvasToolbarLayout.touch && !reserved) return null;
    final available = canvasScope.bars.chromeWidth - (reserved ? 224 : Space.xl);
    if (!CanvasToolbarLayout.touch) return available;
    final hit = CanvasToolbarLayout.hitSize;
    return math.max(hit, ((available - Space.sm) / hit).floor() * hit + Space.sm);
  }

  @override
  StudyEdgeDock penDock() => StudyEdgeDock(
    key: const ValueKey('dock-pens'),
    id: 'pens',
    dragIcon: Icons.draw_outlined,
    label: l10n.canvasPenBox,
    scale: CanvasToolbarLayout.touch ? 1 : 1.15,
    surfaceKey: canvasScope.bars.dockKey,
    placement: penPlacement,
    thickness: CanvasToolbarLayout.touch
        ? (penPlacement.vertical ? 44 : 52)
        : (penPlacement.vertical ? 36 : 44),
    maxLength: _paletteLength,
    centerHandle: true,
    onChanged: (p) => canvasScope.edits.moveDock('pens', p),
    trailing: canvasScope.bars.buildAction(
      canvasScope.bars.dockSmall ? l10n.canvasShowPens : l10n.canvasHidePens,
      canvasScope.bars.dockSmall ? Icons.draw_outlined : Icons.keyboard_arrow_down,
      () {
        update(() => canvasScope.bars.dockSmall = !canvasScope.bars.dockSmall);
        unawaited(canvasScope.drawer.saveLayout());
      },
      compact: true,
    ),
    children: (vertical) => [
      if (!canvasScope.bars.dockSmall) ...[
        canvasScope.bars.buildAction(
          l10n.canvasBrushSettings,
          Icons.palette_outlined,
          () => advancedPenSettings(eraser: activeTool == StudyTool.eraser),
          compact: true,
        ),
        if (_compactDock)
          _presetButton(presetIndex, vertical)
        else
          for (var i = 0; i < presets.length; i++) _presetButton(i, vertical),
        _palettePen(
          vertical: vertical,
          label: l10n.canvasEraserHint,
          key: const ValueKey('study-tool-eraser'),
          anchor: eraserKey,
          selected: activeTool == StudyTool.eraser,
          pick: () => chooseTool(StudyTool.eraser),
          settings: () => penSettings(eraser: true),
          child: CustomPaint(painter: _PalettePenPainter(0xffef8c95, 'eraser')),
        ),
        _palettePen(
          vertical: vertical,
          key: const ValueKey('study-tool-region'),
          label: l10n.canvasLasso,
          selected: activeTool == StudyTool.region,
          pick: () => chooseTool(StudyTool.region),
          child: CustomPaint(painter: _PalettePenPainter(0xff8f949c, 'lasso')),
        ),
        canvasScope.bars.divider(vertical, compact: true),
        if (activeTool == StudyTool.region) ...[
          canvasScope.bars.buildAction(
            l10n.canvasFreeLasso,
            Icons.gesture,
            () => update(() {
              canvasScope.edits.lassoRectangle = false;
              canvasScope.edits.captureLasso = false;
            }),
            selected: !canvasScope.edits.lassoRectangle && !canvasScope.edits.captureLasso,
            compact: true,
          ),
          canvasScope.bars.buildAction(
            l10n.canvasBoxLasso,
            Icons.crop_free,
            () => update(() {
              canvasScope.edits.lassoRectangle = true;
              canvasScope.edits.captureLasso = false;
            }),
            selected: canvasScope.edits.lassoRectangle && !canvasScope.edits.captureLasso,
            compact: true,
          ),
          if (!widget.standalone)
            canvasScope.bars.buildAction(
              l10n.studyCaptureLasso,
              Icons.screenshot,
              () => update(() {
                canvasScope.edits.lassoRectangle = true;
                canvasScope.edits.captureLasso = true;
              }),
              selected: canvasScope.edits.captureLasso,
              compact: true,
            ),
          canvasScope.bars.buildAction(
            l10n.studySelectionFilters,
            Icons.filter_alt_outlined,
            canvasScope.edits.editSelectionFilters,
            compact: true,
          ),
        ] else ...[
          if (_compactDock)
            for (var i = 0; i < presets.length; i++)
              if (i != presetIndex) _presetButton(i, vertical),
          if (CanvasToolbarLayout.touch)
            for (final color in _quickColors) _colorButton(color)
          else
            SizedBox(
              width: vertical ? 36 : 96,
              height: vertical ? 96 : 36,
              child: Wrap(
                direction: vertical ? Axis.vertical : Axis.horizontal,
                spacing: Space.xs,
                runSpacing: Space.xs,
                children: [for (final color in _quickColors) _colorButton(color)],
              ),
            ),
          for (var i = 0; i < widthSlots.length; i++)
            _penChoice(
              (penWidth - widthSlots[i]).abs() < .05,
              (selected) => _widthButton(i, vertical, selected),
            ),
        ],
      ],
    ],
  );

  String _widthLabel(double value) =>
      value == value.roundToDouble() ? value.toInt().toString() : value.toStringAsFixed(1);

  Widget _widthButton(int slot, bool vertical, bool selected) {
    final width = widthSlots[slot];
    return SizedBox(
      width: CanvasToolbarLayout.touch ? 44 : 36,
      height: CanvasToolbarLayout.touch ? 44 : Space.xxl,
      child: Builder(
        builder: (anchor) => IconButton(
          tooltip: l10n.canvasPenWidth(_widthLabel(width)),
          isSelected: selected,
          style: canvasToolFeedback(context)
              .copyWith(backgroundBuilder: artworkFeedback)
              .merge(
                IconButton.styleFrom(
                  minimumSize: const Size(24, 24),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
          onPressed: () => _editWidthSlot(anchor, slot),
          icon: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? StudyChrome.of(context).accent : StudyChrome.of(context).line,
                      width: 1.5,
                    ),
                  ),
                  child: Center(
                    child: Container(
                      width: (width * 1.3 + 3).clamp(4.0, 13.0),
                      height: (width * 1.3 + 3).clamp(4.0, 13.0),
                      decoration: BoxDecoration(shape: BoxShape.circle, color: StudyChrome.of(context).ink),
                    ),
                  ),
                ),
                const SizedBox(width: Space.xxs),
                Text(
                  _widthLabel(width),
                  style: fabricFigures(
                    Theme.of(context).textTheme.labelSmall!.copyWith(color: StudyChrome.of(context).inkSoft),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editWidthSlot(BuildContext anchor, int slot) async {
    final box = anchor.findRenderObject() as RenderBox;
    final rect = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
    final slots = widthSlots;
    final maxWidth = brush.family == 'highlighter' ? 80.0 : 20.0;
    quickPen(width: slots[slot]);
    await showDialog<void>(
      context: context,
      barrierColor: Colors.transparent,
      useSafeArea: false,
      builder: (popup) => StatefulBuilder(
        builder: (popup, refresh) {
          final size = MediaQuery.sizeOf(popup);
          final pad = MediaQuery.paddingOf(popup);
          final width = math.min(230.0, size.width - pad.horizontal - 16);
          final left = (rect.center.dx - width / 2).clamp(pad.left + 8, size.width - pad.right - width - 8);
          final top = (rect.top >= pad.top + 64 ? rect.top - 56 : rect.bottom + 8).clamp(
            pad.top,
            math.max(pad.top, size.height - pad.bottom - 48),
          );
          return Stack(
            children: [
              Positioned(
                left: left,
                top: top.toDouble(),
                width: width,
                height: 48,
                child: Material(
                  type: MaterialType.transparency,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      SizedBox(
                        height: 32,
                        width: double.infinity,
                        child: const GlassSurface(
                          depth: GlassDepth.float,
                          radius: Corners.full,
                          child: SizedBox.expand(),
                        ),
                      ),
                      Row(
                        children: [
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(popup).copyWith(
                                trackHeight: 2,
                                trackShape: const RoundedRectSliderTrackShape(),
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 4,
                                  elevation: 0,
                                  pressedElevation: 0,
                                ),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                              ),
                              child: Slider(
                                key: const ValueKey('study-width-slider'),
                                min: .2,
                                max: maxWidth,
                                value: slots[slot],
                                semanticFormatterCallback: _widthLabel,
                                onChanged: (value) {
                                  update(() => penWidth = slots[slot] = (value * 10).round() / 10);
                                  refresh(() {});
                                },
                                onChangeEnd: (_) => unawaited(saveBrushSettings()),
                              ),
                            ),
                          ),

                          SizedBox(
                            width: 36,
                            child: Text(
                              _widthLabel(slots[slot]),
                              style: fabricFigures(Theme.of(popup).textTheme.labelMedium!),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (mounted) await saveBrushSettings();
  }

  @override
  Future<void> penSettings({bool eraser = false}) async {
    final box =
        (eraser ? eraserKey : penItemKeys[presetIndex])?.currentContext?.findRenderObject() as RenderBox?;
    final dock = canvasScope.bars.dockKey.currentContext?.findRenderObject() as RenderBox?;
    final target = box ?? dock;
    final rect = target == null
        ? Rect.fromCenter(center: canvasScope.viewport.size.center(Offset.zero), width: 40, height: 40)
        : MatrixUtils.transformRect(target.getTransformTo(null), Offset.zero & target.size);
    var advanced = false;
    await showDialog<void>(
      context: context,
      useSafeArea: false,
      barrierColor: Colors.black.withValues(alpha: .015),
      builder: (popup) => StatefulBuilder(
        builder: (popup, refresh) {
          void change(VoidCallback action) {
            update(action);
            refresh(() {});
            unawaited(saveBrushSettings());
          }

          final chrome = StudyChrome.of(popup);
          final size = MediaQuery.sizeOf(popup),
              width = math.min(352.0, size.width - Space.xl),
              height = math.min(
                eraser
                    ? 360.0
                    : brush.family == 'pencil'
                    ? 696.0
                    : brush.family == 'ballpoint' || brush.family == 'highlighter'
                    ? 472.0
                    : 648.0,
                size.height - Space.xxxl,
              );
          final x =
              (penPlacement.edge == StudyDockEdge.left
                      ? rect.right + 12
                      : penPlacement.edge == StudyDockEdge.right
                      ? rect.left - width - 12
                      : rect.center.dx - width / 2)
                  .clamp(12.0, math.max(12.0, size.width - width - 12));
          final y = (penPlacement.edge == StudyDockEdge.top ? rect.bottom + 12 : rect.top - height - 12)
              .clamp(
                MediaQuery.paddingOf(popup).top + 12,
                math.max(MediaQuery.paddingOf(popup).top + 12, size.height - height - 12),
              );
          Widget slider(String label, double value, double min, double max, ValueChanged<double> update) =>
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(label, style: Theme.of(popup).textTheme.bodyMedium),
                      const Spacer(),
                      Text(
                        value.toStringAsFixed(label == l10n.canvasBrushWidth ? 1 : 2),
                        style: fabricFigures(Theme.of(popup).textTheme.labelMedium!),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(popup).copyWith(
                      trackHeight: 2,
                      trackShape: const RoundedRectSliderTrackShape(),
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                      activeTrackColor: chrome.accent,
                      inactiveTrackColor: chrome.surfaceStrong,
                      thumbColor: chrome.accent,
                    ),
                    child: Slider(
                      value: value.clamp(min, max),
                      min: min,
                      max: max,
                      onChanged: (v) => change(() => update(v)),
                    ),
                  ),
                ],
              );
          return Stack(
            children: [
              Positioned(
                left: x.toDouble(),
                top: y.toDouble(),
                width: width,
                height: height,
                child: Align(
                  alignment: penPlacement.edge == StudyDockEdge.top
                      ? Alignment.topCenter
                      : Alignment.bottomCenter,
                  child: GlassSurface(
                    key: const ValueKey('study-pen-popover'),
                    depth: GlassDepth.float,
                    radius: Corners.lgIncreased,
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  eraser ? l10n.canvasEraserTab : presets[presetIndex].displayName,
                                  style: Theme.of(popup).textTheme.titleMedium,
                                ),
                              ),
                              if (!eraser)
                                IconButton(
                                  tooltip: l10n.canvasFavorite,
                                  onPressed: presets.length >= 20
                                      ? null
                                      : () => change(() {
                                          presets.add(
                                            StudyPenPreset(
                                              '${localizedBrushNames[brush.family]} ${presets.length + 1}',
                                              penColor,
                                              penWidth,
                                              brush,
                                              shapeAssist: presets[presetIndex].shapeAssist,
                                            ),
                                          );
                                          presetIndex = presets.length - 1;
                                        }),
                                  icon: const Icon(Icons.star_border, size: 18),
                                ),
                              IconButton(
                                tooltip: l10n.canvasCloseSettings,
                                onPressed: () => Navigator.pop(popup),
                                icon: const Icon(Icons.close, size: 18),
                              ),
                            ],
                          ),
                          const Divider(height: Space.xl),
                          if (eraser) ...[
                            Wrap(
                              spacing: Space.sm,
                              children: [
                                for (final mode in {
                                  'partial': l10n.canvasErasePart,
                                  'stroke': l10n.canvasEraseStroke,
                                  'lasso': l10n.canvasEraseArea,
                                }.entries)
                                  ChoiceChip(
                                    label: Text(mode.value),
                                    selected: eraserMode == mode.key,
                                    onSelected: (_) => change(() {
                                      eraserMode = mode.key;
                                      activeTool = StudyTool.eraser;
                                    }),
                                  ),
                              ],
                            ),
                            const SizedBox(height: Space.lg),
                            slider(l10n.canvasEraseRadius, eraserSize, 3, 100, (v) => eraserSize = v),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                l10n.canvasErasePressure,
                                style: Theme.of(popup).textTheme.bodyMedium,
                              ),
                              value: canvasScope.input.pressureEraser,
                              onChanged: (v) => change(() => canvasScope.input.pressureEraser = v),
                            ),
                          ] else ...[
                            Text(
                              l10n.canvasPreviewInk,
                              style: Theme.of(popup).textTheme.bodySmall?.copyWith(color: chrome.ink),
                            ),
                            SizedBox(
                              height: 42,
                              width: double.infinity,
                              child: CustomPaint(
                                painter: CanvasBrushPreview(penColor, penWidth, brush, chrome),
                              ),
                            ),
                            const SizedBox(height: Space.lg),
                            SwitchListTile(
                              key: const ValueKey('study-shape-assist'),
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                l10n.canvasShapeAssist,
                                style: Theme.of(popup).textTheme.bodyMedium,
                              ),
                              subtitle: Text(
                                l10n.canvasShapeHint,
                                style: Theme.of(popup).textTheme.bodySmall,
                              ),
                              value: presets[presetIndex].shapeAssist,
                              onChanged: (v) => change(() => presets[presetIndex].shapeAssist = v),
                            ),
                            TextButton.icon(
                              onPressed: () {
                                Navigator.pop(popup);
                                unawaited(canvasScope.input.stylusSettings());
                              },
                              icon: const Icon(Icons.settings_input_component, size: 16),
                              label: Text(l10n.canvasStylusSettings),
                            ),
                            slider(
                              l10n.canvasBrushWidth,
                              penWidth,
                              .2,
                              brush.family == 'highlighter' ? 80 : 20,
                              (v) => penWidth = v,
                            ),
                            if (brush.family != 'ballpoint' && brush.family != 'highlighter')
                              slider(
                                l10n.canvasPressure,
                                brush.pressure,
                                0,
                                1,
                                (v) => brush = brush.copyWith(pressure: v),
                              ),
                            if (brush.family == 'highlighter' || brush.family == 'pencil')
                              slider(
                                l10n.canvasOpacity,
                                brush.opacity,
                                .05,
                                1,
                                (v) => brush = brush.copyWith(opacity: v),
                              ),
                            if (brush.family != 'highlighter' && brush.family != 'ballpoint') ...[
                              slider(
                                l10n.penStart,
                                brush.taperStart,
                                0,
                                1,
                                (v) => brush = brush.copyWith(taperStart: v),
                              ),
                              slider(
                                l10n.penEnd,
                                brush.taperEnd,
                                0,
                                1,
                                (v) => brush = brush.copyWith(taperEnd: v),
                              ),
                              slider(
                                l10n.penVelocity,
                                brush.velocityPressure,
                                0,
                                1,
                                (v) => brush = brush.copyWith(velocityPressure: v),
                              ),
                            ],
                            slider(
                              l10n.canvasSmoothing,
                              brush.smoothing,
                              0,
                              1,
                              (v) => brush = brush.copyWith(smoothing: v),
                            ),
                          ],
                          TextButton(
                            onPressed: () {
                              advanced = true;
                              Navigator.pop(popup);
                            },
                            child: Text(l10n.canvasBrushMore),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    if (advanced && mounted) await advancedPenSettings(eraser: eraser);
  }
}

/// Original vector artwork drawn for this app; no APK bitmaps or paths are used.
class _PalettePenPainter extends CustomPainter {
  _PalettePenPainter(this.color, this.family);
  final int color;
  final String family;
  @override
  void paint(Canvas c, Size s) {
    final tipY = switch (family) {
      'fountain' => 3.0,
      'pencil' => 5.0,
      'brush' => 7.0,
      'lasso' => 9.0,
      'highlighter' => 12.0,
      'eraser' => 18.0,
      _ => 13.0,
    };
    final scale = math.min(s.width / 32, s.height / 90);
    const artworkBaseY = 97.0;
    final height = 82 * scale;
    final scaleY = height / (artworkBaseY - tipY);
    final baseline = s.height - 4 * scale;
    c.save();
    c.translate((s.width - 32 * scale) / 2, baseline - artworkBaseY * scaleY);
    c.scale(scale, scaleY);
    final shade = Paint()
      ..shader = ui.Gradient.linear(
        const Offset(6, 0),
        const Offset(26, 0),
        [const Color(0xffb9bcc3), Colors.white, const Color(0xffd8dbe0), const Color(0xffa0a5af)],
        [0, .35, .75, 1],
      );
    final ink = Paint()..color = Color(color);
    final barrel = RRect.fromRectAndRadius(const Rect.fromLTWH(7, 39, 18, 58), const Radius.circular(5));
    if (family != 'pencil' && family != 'fountain') {
      c.drawRRect(barrel, shade);
    }
    if (family == 'eraser') {
      c.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(7, tipY, 18, 49 - tipY), const Radius.circular(7)),
        Paint()
          ..shader = ui.Gradient.linear(const Offset(7, 0), const Offset(25, 0), [
            const Color(0xfff4b3b7),
            const Color(0xffdf7e89),
          ]),
      );
      c.drawRect(const Rect.fromLTWH(7, 46, 18, 5), Paint()..color = const Color(0xffb4b6be));
    } else if (family == 'highlighter') {
      c.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(8, 24, 16, 20), const Radius.circular(5)),
        ink..color = Color(color).withValues(alpha: .7),
      );
      c.drawPath(
        Path()
          ..moveTo(10, 24)
          ..lineTo(11, 15)
          ..lineTo(21, tipY)
          ..lineTo(22, 24)
          ..close(),
        ink..color = Color(color),
      );
      c.drawRect(const Rect.fromLTWH(7, 65, 18, 10), ink);
    } else if (family == 'pencil') {
      // A faceted wooden pencil stays distinct even at the narrow dock size.
      c.drawRect(const Rect.fromLTWH(5, 37, 22, 60), Paint()..color = const Color(0xffe5aa31));
      c.drawRect(const Rect.fromLTWH(11, 37, 10, 60), Paint()..color = const Color(0xffffcf65));
      c.drawPath(
        Path()
          ..moveTo(16, tipY)
          ..lineTo(27, 39)
          ..lineTo(20, 35)
          ..lineTo(12, 40)
          ..lineTo(5, 39)
          ..close(),
        Paint()..color = const Color(0xffdcb897),
      );
      c.drawPath(
        Path()
          ..moveTo(16, tipY)
          ..lineTo(19, 19)
          ..lineTo(13, 19)
          ..close(),
        Paint()..color = const Color(0xff292d35),
      );
      c.drawRect(const Rect.fromLTWH(5, 72, 22, 9), ink);
    } else if (family == 'fountain') {
      c.drawRRect(barrel, ink);
      c.drawRRect(
        RRect.fromRectAndRadius(const Rect.fromLTWH(10, 50, 3, 40), const Radius.circular(1.5)),
        Paint()..color = Colors.white38,
      );
      final gold = Paint()
        ..shader = ui.Gradient.linear(
          const Offset(5, 0),
          const Offset(27, 0),
          [const Color(0xffb68230), const Color(0xffffe7a0), const Color(0xffc19543)],
          [0, .5, 1],
        );
      c.drawPath(
        Path()
          ..moveTo(16, tipY)
          ..lineTo(27, 28)
          ..lineTo(22, 47)
          ..lineTo(10, 47)
          ..lineTo(5, 28)
          ..close(),
        gold,
      );
      c.drawLine(
        const Offset(16, 5),
        const Offset(16, 35),
        Paint()
          ..color = const Color(0xff343942)
          ..strokeWidth = 1.8,
      );
      c.drawCircle(const Offset(16, 29), 2.7, Paint()..color = const Color(0xff343942));
      c.drawRect(const Rect.fromLTWH(7, 47, 18, 5), gold);
      c.drawRect(const Rect.fromLTWH(7, 84, 18, 3), gold);
    } else if (family == 'lasso') {
      c.drawPath(
        Path()
          ..moveTo(16, tipY)
          ..lineTo(23, 39)
          ..lineTo(9, 39)
          ..close(),
        Paint()..color = const Color(0xff454a53),
      );
      for (var y = 20.0; y < 40; y += 5) {
        c.drawLine(
          Offset(10, y + 4),
          Offset(22, y),
          Paint()
            ..color = Colors.white70
            ..strokeWidth = 2,
        );
      }
      c.drawOval(
        const Rect.fromLTWH(12, 54, 10, 15),
        Paint()
          ..color = const Color(0xff666b73)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    } else {
      c.drawPath(
        Path()
          ..moveTo(16, tipY)
          ..quadraticBezierTo(20, 28, 21, 43)
          ..lineTo(11, 43)
          ..quadraticBezierTo(12, 26, 16, tipY)
          ..close(),
        ink,
      );
      c.drawRect(const Rect.fromLTWH(7, 72, 18, 7), ink);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_PalettePenPainter old) => old.color != color || old.family != family;
}
