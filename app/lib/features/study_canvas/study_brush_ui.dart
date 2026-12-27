import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';

import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import 'study_pen_palette.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'study_document.dart';

class DrawingTools extends DrawingToolsBase with StudyPenPalette {
  DrawingTools(super.canvasScope);
  @override
  StudyTool activeTool = StudyTool.select;
  @override
  int penColor = 0xff25344a;
  @override
  double penWidth = 3;
  final _normalWidths = <double>[1, 3, 6];
  final _highlightWidths = <double>[12, 22, 32];
  @override
  List<double> get widthSlots => brush.family == 'highlighter' ? _highlightWidths : _normalWidths;
  @override
  StudyBrush brush = const StudyBrush();
  @override
  double eraserSize = 18;
  @override
  int presetIndex = 0;
  @override
  List<StudyPenPreset> presets = StudyPenPreset.defaults();
  @override
  String eraserMode = 'partial', paperStyle = 'ruled';
  @override
  int paperColor = 0xffffffff;
  @override
  StudyDockPlacement penPlacement = const StudyDockPlacement(StudyDockEdge.bottom);
  @override
  StudyDockPlacement aiPlacement = const StudyDockPlacement(StudyDockEdge.right, .34);
  @override
  final penItemKeys = <int, GlobalKey>{};
  @override
  final eraserKey = GlobalKey();

  @override
  Future<void> loadBrushSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted) return;
      final kinds = prefs.getStringList('study.selection.kinds');
      if (kinds != null) {
        canvasScope.edits.selectionKinds
          ..clear()
          ..addAll(StudySelectionKind.values.where((k) => kinds.contains(k.name)));
      }
      final raw = prefs.getString('study.brush-presets.v1');
      if (!mounted || raw == null || raw.length > 32000) return;
      final data = jsonDecode(raw) as Map;
      final values = [for (final p in (data['presets'] as List).take(20)) StudyPenPreset.fromJson(p as Map)];
      if (values.isEmpty) return;
      if (data['calligraphy'] != true) {
        for (final pen in StudyPenPreset.calligraphy()) {
          if (values.length < 20 && !values.any((p) => p.name == pen.name)) values.add(pen);
        }
      }
      for (final pen in values) {
        if (pen.name == '铅笔' &&
            pen.brush.family == 'pencil' &&
            pen.color == 0xff4d5969 &&
            pen.width == 4 &&
            pen.brush.opacity == .72) {
          pen.brush = pen.brush.copyWith(opacity: .9);
        }
        if (brushNames.values.contains(pen.name)) {
          pen.name = brushNames[pen.brush.family]!;
        }
      }
      update(() {
        void restoreWidths(String key, List<double> slots, double maximum) {
          final widths = data[key];
          if (widths is List && widths.length == slots.length) {
            for (var i = 0; i < slots.length; i++) {
              final value = widths[i];
              if (value is num && value.isFinite) {
                slots[i] = value.toDouble().clamp(.2, maximum);
              }
            }
          }
        }

        restoreWidths('quick_widths', _normalWidths, 20);
        restoreWidths('highlight_widths', _highlightWidths, 80);
        presets = values;
        presetIndex = ((data['selected'] as num? ?? 0).toInt()).clamp(0, values.length - 1);
        eraserSize = ((data['eraser_size'] as num? ?? 18).toDouble()).clamp(3, 100);
        canvasScope.input.pressureEraser = data['pressure_eraser'] != false;
        canvasScope.input.predictionEnabled = data['prediction'] != false;
        canvasScope.input.penButtons = data['pen_buttons'] != false;
        canvasScope.input.pressureThreshold = ((data['pressure_threshold'] as num? ?? .8).toDouble()).clamp(
          .55,
          .98,
        );
        eraserMode = const {'partial', 'stroke', 'lasso'}.contains(data['eraser_mode'])
            ? '${data['eraser_mode']}'
            : 'partial';
        final pen = presets[presetIndex];
        brush = pen.brush;
        if (canvasScope.viewport.inking) activeTool = canvasScope.viewport.brushTool;
        penColor = pen.color;
        penWidth = pen.width;
      });
      unawaited(canvasScope.input.configureStylus());
    } catch (_) {
      /* Invalid optional preferences do not prevent opening the canvas. */
    }
  }

  @override
  Future<void> saveBrushSettings() async {
    final p = presets[presetIndex];
    if (brushNames.values.contains(p.name)) {
      p.name = brushNames[brush.family]!;
    }
    p
      ..color = penColor
      ..width = penWidth
      ..brush = brush;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'study.brush-presets.v1',
        jsonEncode({
          'calligraphy': true,
          'presets': presets.map((p) => p.json()).toList(),
          'selected': presetIndex,
          'quick_widths': _normalWidths,
          'highlight_widths': _highlightWidths,
          'eraser_size': eraserSize,
          'eraser_mode': eraserMode,
          'pressure_eraser': canvasScope.input.pressureEraser,
          'prediction': canvasScope.input.predictionEnabled,
          'pen_buttons': canvasScope.input.penButtons,
          'pressure_threshold': canvasScope.input.pressureThreshold,
        }),
      );
    } catch (_) {
      if (mounted) toast(l10n.canvasPenSaveFailed);
    }
  }

  @override
  void pickPen(int index) {
    update(() {
      if (canvasScope.edits.wholeCardSelected) {
        canvasScope.edits.selection.clear();
        canvasScope.edits.detail.clear();
        canvasScope.edits.selectionBounds = null;
        canvasScope.edits.regionSelection = null;
        canvasScope.scene.invalidateScene();
      }
      canvasScope.edits.selectionReady = false;
      canvasScope.input.eraserCursor = null;
      canvasScope.input.cursor.value++;
      presetIndex = index;
      final p = presets[index];
      penColor = p.color;
      penWidth = p.width;
      brush = p.brush;
      activeTool = canvasScope.viewport.brushTool;
    });
    unawaited(saveBrushSettings());
  }

  @override
  void chooseTool(StudyTool tool) {
    canvasScope.input.contacts.toolSelected();
    if (canvasScope.edits.editingConnectionId != null) canvasScope.edits.dismissConnection();
    if (tool != activeTool) canvasScope.edits.links.clear();
    if (activeTool == tool &&
        (tool == StudyTool.pen || tool == StudyTool.highlighter || tool == StudyTool.eraser)) {
      if (canvasScope.viewport.inking && canvasScope.edits.wholeCardSelected) {
        pickPen(presetIndex);
        return;
      }
      penSettings(eraser: tool == StudyTool.eraser);
      return;
    }
    canvasScope.input.eraserCursor = null;
    if (canvasScope.edits.selectionReady && tool == StudyTool.select) {
      // Keep the entity IDs for the grips. The crop belonged to the lasso.
      canvasScope.edits.regionSelection = null;
      canvasScope.edits.selectionPolygon = [];
      canvasScope.edits.detail.objectId = null;
      canvasScope.edits.detail.region = null;
      canvasScope.edits.selectionBounds = canvasScope.edits.boundsOfSelection();
    }
    canvasScope.edits.selectionReady = false;
    canvasScope.input.cursor.value++;
    if (tool == StudyTool.pen || tool == StudyTool.highlighter) {
      final index = presets.indexWhere(
        (p) => (p.brush.family == 'highlighter') == (tool == StudyTool.highlighter),
      );
      if (index >= 0) {
        pickPen(index);
        return;
      }
    }
    update(() => activeTool = tool);
  }

  @override
  void quickPen({int? color, double? width}) {
    // Color and width controls resume the selected pen, including after erasing.
    pickPen(presetIndex);
    update(() {
      if (color != null) penColor = color;
      if (width != null) penWidth = width;
    });
    unawaited(saveBrushSettings());
  }

  @override
  Future<void> advancedPenSettings({bool eraser = false, int tab = 0}) async {
    final hex = TextEditingController(text: canvasHex(penColor));
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .08),
      builder: (context) => Dialog(
        alignment: penPlacement.alignment,
        insetPadding: EdgeInsets.only(
          left: penPlacement.edge == StudyDockEdge.left ? 76 : 12,
          right: penPlacement.edge == StudyDockEdge.right ? 76 : 12,
          top: penPlacement.edge == StudyDockEdge.top ? 76 : 24,
          bottom: penPlacement.edge == StudyDockEdge.bottom ? 76 : 24,
        ),
        child: SizedBox(
          width: 400,
          child: StatefulBuilder(
            builder: (context, refresh) {
              void change(VoidCallback f) {
                update(f);
                refresh(() {});
                unawaited(saveBrushSettings());
              }

              Widget slider(String title, double value, double min, double max, ValueChanged<double> set) =>
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$title · ${value.toStringAsFixed(title == l10n.canvasBrushWidth ? 1 : 2)}',
                        style: fabricFigures(Theme.of(context).textTheme.labelMedium!),
                      ),
                      Slider(
                        value: value.clamp(min, max),
                        min: min,
                        max: max,
                        onChanged: (v) => change(() => set(v)),
                      ),
                    ],
                  );
              return SizedBox(
                height: math.min(620, MediaQuery.sizeOf(context).height - 48),
                child: DefaultTabController(
                  length: 4,
                  initialIndex: eraser ? 3 : tab,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: Space.md),
                        child: Row(
                          children: [
                            Text(l10n.canvasPenBox, style: Theme.of(context).textTheme.titleLarge),
                            const Spacer(),
                            TextButton.icon(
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
                              icon: const Icon(Icons.add, size: 16),
                              label: Text(l10n.canvasPresetCount(presets.length)),
                            ),
                            IconButton(
                              tooltip: l10n.canvasPresetRemove,
                              onPressed: presets.length <= 1
                                  ? null
                                  : () => change(() {
                                      presets.removeAt(presetIndex);
                                      presetIndex = 0;
                                      final p = presets.first;
                                      penColor = p.color;
                                      penWidth = p.width;
                                      brush = p.brush;
                                    }),
                              icon: const Icon(Icons.delete_outline, size: 18),
                            ),
                          ],
                        ),
                      ),
                      TabBar(
                        labelPadding: const EdgeInsets.symmetric(horizontal: Space.xs),
                        tabs: [
                          Tab(text: l10n.canvasBrushTab),
                          Tab(text: l10n.canvasColorTab),
                          Tab(text: l10n.canvasWidthTab),
                          Tab(text: l10n.canvasEraserTab),
                        ],
                      ),
                      SizedBox(
                        height: 100,
                        child: CustomPaint(
                          painter: CanvasBrushPreview(penColor, penWidth, brush, chrome),
                          child: Center(
                            child: Align(
                              alignment: Alignment.bottomRight,
                              child: Padding(
                                padding: const EdgeInsets.all(Space.sm),
                                child: Material(
                                  color: Theme.of(context).colorScheme.surface,
                                  shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.sm)),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: Space.sm,
                                      vertical: Space.xxs,
                                    ),
                                    child: Text(
                                      l10n.canvasPreviewInk,
                                      style: Theme.of(context).textTheme.labelSmall
                                          ?.copyWith(color: Theme.of(context).colorScheme.onSurface),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        child: TabBarView(
                          children: [
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.sm,
                                    children: [
                                      for (final entry in localizedBrushNames.entries)
                                        ChoiceChip(
                                          selected: brush.family == entry.key,
                                          label: Text(entry.value),
                                          onSelected: (_) => change(() {
                                            brush = brush.copyWith(
                                              family: entry.key,
                                              opacity: entry.key == 'highlighter' ? 0.35 : 1,
                                            );
                                            activeTool = entry.key == 'highlighter'
                                                ? StudyTool.highlighter
                                                : StudyTool.pen;
                                          }),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: Space.lg),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(l10n.canvasShapeAssist),
                                    subtitle: Text(l10n.canvasShapeAdjustHint),
                                    value: presets[presetIndex].shapeAssist,
                                    onChanged: (v) => change(() => presets[presetIndex].shapeAssist = v),
                                  ),
                                  slider(
                                    l10n.canvasOpacity,
                                    brush.opacity,
                                    .05,
                                    1,
                                    (v) => brush = brush.copyWith(opacity: v),
                                  ),
                                  slider(
                                    l10n.canvasPressureResponse,
                                    brush.pressure,
                                    0,
                                    1,
                                    (v) => brush = brush.copyWith(pressure: v),
                                  ),
                                  slider(
                                    l10n.canvasSmoothing,
                                    brush.smoothing,
                                    0,
                                    1,
                                    (v) => brush = brush.copyWith(smoothing: v),
                                  ),
                                  if (brush.family == 'highlighter')
                                    SegmentedButton<bool>(
                                      segments: [
                                        ButtonSegment(value: false, label: Text(l10n.canvasNibRound)),
                                        ButtonSegment(value: true, label: Text(l10n.canvasNibFlat)),
                                      ],
                                      selected: {brush.squareTip},
                                      onSelectionChanged: (s) =>
                                          change(() => brush = brush.copyWith(squareTip: s.first)),
                                    ),
                                  const SizedBox(height: Space.md),
                                  Text(
                                    l10n.canvasBrushHint,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                children: [
                                  CanvasSwatches(
                                    selected: penColor,
                                    onPick: (color) => change(() {
                                      penColor = color;
                                      hex.text = canvasHex(color);
                                    }),
                                  ),
                                  const SizedBox(height: Space.xl),
                                  TextField(
                                    controller: hex,
                                    maxLength: 6,
                                    decoration: InputDecoration(
                                      prefixText: '#',
                                      labelText: l10n.canvasCustomHex,
                                      suffixIcon: Padding(
                                        padding: const EdgeInsets.all(Space.md),
                                        child: DecoratedBox(
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: Color(penColor),
                                            border: Border.all(
                                              color: Theme.of(context).colorScheme.outlineVariant,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    onChanged: (v) {
                                      if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(v)) {
                                        change(() => penColor = 0xff000000 | int.parse(v, radix: 16));
                                      }
                                    },
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.sm,
                                    children: [
                                      for (final width in [1.0, 2.0, 3.0, 5.0, 8.0, 12.0, 20.0, 32.0])
                                        ChoiceChip(
                                          selected: (penWidth - width).abs() < .05,
                                          label: Text('${width.toInt()}'),
                                          onSelected: (_) => change(() => penWidth = width),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: Space.xl),
                                  slider(l10n.canvasBrushWidth, penWidth, .2, 80, (v) => penWidth = v),
                                  Text(
                                    l10n.canvasWidthHint,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(Space.lg),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SegmentedButton<String>(
                                    segments: [
                                      ButtonSegment(value: 'partial', label: Text(l10n.canvasErasePartLabel)),
                                      ButtonSegment(
                                        value: 'stroke',
                                        label: Text(l10n.canvasEraseStrokeLabel),
                                      ),
                                      ButtonSegment(value: 'lasso', label: Text(l10n.canvasEraseAreaLabel)),
                                    ],
                                    selected: {eraserMode},
                                    onSelectionChanged: (s) => change(() {
                                      eraserMode = s.first;
                                      activeTool = StudyTool.eraser;
                                    }),
                                  ),
                                  const SizedBox(height: Space.lg),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(l10n.canvasErasePressure),
                                    subtitle: Text(l10n.canvasPressureEraserHint),
                                    value: canvasScope.input.pressureEraser,
                                    onChanged: (v) => change(() => canvasScope.input.pressureEraser = v),
                                  ),
                                  if (canvasScope.input.pressureEraser)
                                    slider(
                                      l10n.canvasPressureThreshold,
                                      canvasScope.input.pressureThreshold,
                                      .55,
                                      .98,
                                      (v) => canvasScope.input.pressureThreshold = v,
                                    ),
                                  const SizedBox(height: Space.lg),
                                  slider(l10n.canvasEraseRadius, eraserSize, 3, 100, (v) => eraserSize = v),
                                  Text(
                                    l10n.canvasEraserModesHint,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    Future.delayed(Motion.medium4, hex.dispose);
  }
}
