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
      width: vertical ? 36 : 24,
      height: vertical ? 24 : 38,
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
              duration: const Duration(milliseconds: 150),
              offset: selected ? Offset.zero : const Offset(0, .035),
              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 1), child: child),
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
      message: '切换笔色 #${(color & 0xffffff).toRadixString(16)}',
      child: CanvasInkTool(
        inkKey: ValueKey('study-pen-color-$color'),
        onTap: () => quickPen(color: color),
        onLongPress: () => advancedPenSettings(tab: 1),
        child: Container(
          width: 16,
          height: 16,
          decoration: BoxDecoration(
            color: Color(color),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(
              color: color == 0xffffffff ? StudyChrome.of(context).line : Colors.transparent,
            ),
          ),
          child: selected
              ? Icon(
                  Icons.check,
                  size: 13,
                  color: Color(color).computeLuminance() > .55 ? Colors.black : Colors.white,
                )
              : null,
        ),
      ),
    ),
  );

  @override
  StudyEdgeDock penDock() => StudyEdgeDock(
    key: const ValueKey('dock-pens'),
    id: 'pens',
    dragIcon: Icons.draw_outlined,
    label: '笔盒',
    scale: 1.15,
    surfaceKey: canvasScope.bars.dockKey,
    placement: penPlacement,
    thickness: penPlacement.vertical ? 36 : 42,
    centerHandle: true,
    onChanged: (p) => canvasScope.edits.moveDock('pens', p),
    trailing: canvasScope.bars.buildAction(
      canvasScope.bars.dockSmall ? '展开笔盒' : '收起笔盒',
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
          '画笔与橡皮设置',
          Icons.palette_outlined,
          () => advancedPenSettings(eraser: activeTool == StudyTool.eraser),
          compact: true,
        ),
        for (var i = 0; i < presets.length; i++) _presetButton(i, vertical),
        _palettePen(
          vertical: vertical,
          label: '橡皮：再点设置',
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
          label: '套索',
          selected: activeTool == StudyTool.region,
          pick: () => chooseTool(StudyTool.region),
          child: CustomPaint(painter: _PalettePenPainter(0xff8f949c, 'lasso')),
        ),
        canvasScope.bars.divider(vertical, compact: true),
        if (activeTool == StudyTool.region) ...[
          canvasScope.bars.buildAction(
            '自由套索',
            Icons.gesture,
            () => update(() {
              canvasScope.edits.lassoRectangle = false;
              canvasScope.edits.captureLasso = false;
            }),
            selected: !canvasScope.edits.lassoRectangle && !canvasScope.edits.captureLasso,
            compact: true,
          ),
          canvasScope.bars.buildAction(
            '矩形框选',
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
          SizedBox(
            width: vertical ? 34 : 92,
            height: vertical ? 92 : 34,
            child: Wrap(
              direction: vertical ? Axis.vertical : Axis.horizontal,
              spacing: 3,
              runSpacing: 2,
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
      width: 36,
      height: vertical ? 30 : 34,
      child: Builder(
        builder: (anchor) => IconButton(
          tooltip: '笔宽 ${_widthLabel(width)}',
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
                Text(
                  _widthLabel(width),
                  style: TextStyle(fontSize: 9, height: 1.1, color: StudyChrome.of(context).inkSoft),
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
                        child: Material(
                          color: Theme.of(popup).colorScheme.surfaceContainerHigh,
                          elevation: 2,
                          borderRadius: BorderRadius.circular(16),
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
                              style: Theme.of(popup).textTheme.labelMedium,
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
              width = math.min(300.0, size.width - 24),
              height = math.min(
                eraser
                    ? 360.0
                    : brush.family == 'pencil'
                    ? 530.0
                    : 490.0,
                size.height - 48,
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
                      Text(label, style: const TextStyle(fontSize: 13)),
                      const Spacer(),
                      Text(
                        value.toStringAsFixed(label == '笔刷粗细' ? 1 : 2),
                        style: const TextStyle(fontSize: 12),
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
                child: Material(
                  key: const ValueKey('study-pen-popover'),
                  color: chrome.surface,
                  elevation: 8,
                  shadowColor: Colors.black26,
                  borderRadius: BorderRadius.circular(20),
                  clipBehavior: Clip.antiAlias,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                eraser ? '橡皮' : presets[presetIndex].displayName,
                                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                              ),
                            ),
                            if (!eraser)
                              IconButton(
                                tooltip: '收藏为新预设',
                                onPressed: presets.length >= 20
                                    ? null
                                    : () => change(() {
                                        presets.add(
                                          StudyPenPreset(
                                            '${brushNames[brush.family]} ${presets.length + 1}',
                                            penColor,
                                            penWidth,
                                            brush,
                                            shapeAssist: presets[presetIndex].shapeAssist,
                                          ),
                                        );
                                        presetIndex = presets.length - 1;
                                      }),
                                icon: const Icon(Icons.star_border, size: 21),
                              ),
                            IconButton(
                              tooltip: '关闭设置',
                              onPressed: () => Navigator.pop(popup),
                              icon: const Icon(Icons.close, size: 18),
                            ),
                          ],
                        ),
                        const Divider(height: 24),
                        if (eraser) ...[
                          Wrap(
                            spacing: 6,
                            children: [
                              for (final mode in const {
                                'partial': '局部',
                                'stroke': '整笔',
                                'lasso': '圈选',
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
                          const SizedBox(height: 18),
                          slider('橡皮半径', eraserSize, 3, 100, (v) => eraserSize = v),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('压感橡皮', style: TextStyle(fontSize: 13)),
                            value: canvasScope.input.pressureEraser,
                            onChanged: (v) => change(() => canvasScope.input.pressureEraser = v),
                          ),
                        ] else ...[
                          Text('实时笔迹预览', style: TextStyle(fontSize: 12, color: chrome.ink)),
                          SizedBox(
                            height: 42,
                            width: double.infinity,
                            child: CustomPaint(
                              painter: CanvasBrushPreview(penColor, penWidth, brush, chrome),
                            ),
                          ),
                          const SizedBox(height: 16),
                          SwitchListTile(
                            key: const ValueKey('study-shape-assist'),
                            contentPadding: EdgeInsets.zero,
                            title: const Text('一笔成形', style: TextStyle(fontSize: 13)),
                            subtitle: const Text('画完停住约 0.7 秒；支持箭头和多边形', style: TextStyle(fontSize: 11)),
                            value: presets[presetIndex].shapeAssist,
                            onChanged: (v) => change(() => presets[presetIndex].shapeAssist = v),
                          ),
                          TextButton.icon(
                            onPressed: () {
                              Navigator.pop(popup);
                              unawaited(canvasScope.input.stylusSettings());
                            },
                            icon: const Icon(Icons.settings_input_component, size: 16),
                            label: const Text('手写笔与预测'),
                          ),
                          slider(
                            '笔刷粗细',
                            penWidth,
                            .2,
                            brush.family == 'highlighter' ? 80 : 20,
                            (v) => penWidth = v,
                          ),
                          if (brush.family != 'ballpoint' && brush.family != 'highlighter')
                            slider('压感', brush.pressure, 0, 1, (v) => brush = brush.copyWith(pressure: v)),
                          if (brush.family == 'highlighter' || brush.family == 'pencil')
                            slider('不透明度', brush.opacity, .05, 1, (v) => brush = brush.copyWith(opacity: v)),
                          if (brush.family != 'highlighter' && brush.family != 'ballpoint') ...[
                            slider(l10n.penStart, brush.taperStart, 0, 1, (v) => brush = brush.copyWith(taperStart: v)),
                            slider(l10n.penEnd, brush.taperEnd, 0, 1, (v) => brush = brush.copyWith(taperEnd: v)),
                            slider(l10n.penVelocity, brush.velocityPressure, 0, 1, (v) => brush = brush.copyWith(velocityPressure: v)),
                          ],
                          slider('平滑程度', brush.smoothing, 0, 1, (v) => brush = brush.copyWith(smoothing: v)),
                        ],
                        TextButton(
                          onPressed: () {
                            advanced = true;
                            Navigator.pop(popup);
                          },
                          child: const Text('更多画笔设置'),
                        ),
                      ],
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
