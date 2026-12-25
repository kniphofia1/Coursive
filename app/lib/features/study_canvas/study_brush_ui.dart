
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
      if (mounted) toast('画笔偏好暂未保存；画布与笔迹仍可正常保存');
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
    final hex = TextEditingController(
      text: (penColor & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase(),
    );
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
          width: math.min(400, MediaQuery.sizeOf(context).width - 100),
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
                        '$title · ${value.toStringAsFixed(title == '笔刷粗细' ? 1 : 2)}',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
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
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Row(
                          children: [
                            const Text('笔盒', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                            const Spacer(),
                            TextButton.icon(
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
                              icon: const Icon(Icons.add, size: 16),
                              label: Text('收藏 ${presets.length}/20'),
                            ),
                            IconButton(
                              tooltip: '删除当前收藏',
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
                              icon: const Icon(Icons.delete_outline, size: 19),
                            ),
                          ],
                        ),
                      ),
                      const TabBar(
                        tabs: [
                          Tab(text: '笔刷'),
                          Tab(text: '颜色'),
                          Tab(text: '粗细'),
                          Tab(text: '橡皮'),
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
                                padding: const EdgeInsets.all(8),
                                child: Text(
                                  '实时笔迹预览',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: Theme.of(context).colorScheme.onSurfaceVariant,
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
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final entry in brushNames.entries)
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
                                  const SizedBox(height: 20),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: const Text('一笔成形'),
                                    subtitle: const Text('画完停住约 0.7 秒；继续按住可调整'),
                                    value: presets[presetIndex].shapeAssist,
                                    onChanged: (v) => change(() => presets[presetIndex].shapeAssist = v),
                                  ),
                                  slider(
                                    '不透明度',
                                    brush.opacity,
                                    .05,
                                    1,
                                    (v) => brush = brush.copyWith(opacity: v),
                                  ),
                                  slider(
                                    '压感响应',
                                    brush.pressure,
                                    0,
                                    1,
                                    (v) => brush = brush.copyWith(pressure: v),
                                  ),
                                  slider(
                                    '平滑程度',
                                    brush.smoothing,
                                    0,
                                    1,
                                    (v) => brush = brush.copyWith(smoothing: v),
                                  ),
                                  if (brush.family == 'highlighter')
                                    SegmentedButton<bool>(
                                      segments: const [
                                        ButtonSegment(value: false, label: Text('圆头')),
                                        ButtonSegment(value: true, label: Text('平头')),
                                      ],
                                      selected: {brush.squareTip},
                                      onSelectionChanged: (s) =>
                                          change(() => brush = brush.copyWith(squareTip: s.first)),
                                    ),
                                  const SizedBox(height: 12),
                                  Text(
                                    '圆珠笔与荧光笔保持均匀宽度；钢笔、铅笔与软笔响应压力。鼠标使用固定压力。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                children: [
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 12,
                                    children: [
                                      for (final color in penPalette)
                                        InkWell(
                                          onTap: () => change(() {
                                            penColor = color;
                                            hex.text = (color & 0xffffff)
                                                .toRadixString(16)
                                                .padLeft(6, '0')
                                                .toUpperCase();
                                          }),
                                          child: Container(
                                            width: 38,
                                            height: 38,
                                            decoration: BoxDecoration(
                                              color: Color(color),
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                width: penColor == color ? 3 : 1,
                                                color: penColor == color ? chrome.accent : chrome.line,
                                              ),
                                            ),
                                            child: penColor == color
                                                ? Icon(
                                                    Icons.check,
                                                    size: 18,
                                                    color: Color(color).computeLuminance() > .5
                                                        ? Colors.black
                                                        : Colors.white,
                                                  )
                                                : null,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 24),
                                  TextField(
                                    controller: hex,
                                    maxLength: 6,
                                    decoration: const InputDecoration(
                                      prefixText: '#',
                                      labelText: '自定义 HEX 颜色',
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
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final width in [1.0, 2.0, 3.0, 5.0, 8.0, 12.0, 20.0, 32.0])
                                        ChoiceChip(
                                          selected: (penWidth - width).abs() < .05,
                                          label: Text('${width.toInt()}'),
                                          onSelected: (_) => change(() => penWidth = width),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 24),
                                  slider('笔刷粗细', penWidth, .2, 80, (v) => penWidth = v),
                                  Text(
                                    '宽度使用画布坐标；缩放画布时已有笔迹保持比例。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            SingleChildScrollView(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SegmentedButton<String>(
                                    segments: const [
                                      ButtonSegment(value: 'partial', label: Text('局部擦除')),
                                      ButtonSegment(value: 'stroke', label: Text('整笔擦除')),
                                      ButtonSegment(value: 'lasso', label: Text('圈选整笔')),
                                    ],
                                    selected: {eraserMode},
                                    onSelectionChanged: (s) => change(() {
                                      eraserMode = s.first;
                                      activeTool = StudyTool.eraser;
                                    }),
                                  ),
                                  const SizedBox(height: 16),
                                  SwitchListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: const Text('压感橡皮'),
                                    subtitle: const Text('落笔时原地重压停留，临时擦除；画出笔迹后停留用于成形'),
                                    value: canvasScope.input.pressureEraser,
                                    onChanged: (v) => change(() => canvasScope.input.pressureEraser = v),
                                  ),
                                  if (canvasScope.input.pressureEraser)
                                    slider(
                                      '触发压力（越小越灵敏）',
                                      canvasScope.input.pressureThreshold,
                                      .55,
                                      .98,
                                      (v) => canvasScope.input.pressureThreshold = v,
                                    ),
                                  const SizedBox(height: 16),
                                  slider('橡皮半径', eraserSize, 3, 100, (v) => eraserSize = v),
                                  Text(
                                    '整笔模式会移除同一次落笔的全部分段；圈选模式在抬笔后擦除圈内笔画。锁定或隐藏图层保持不变。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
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
    Future.delayed(const Duration(milliseconds: 400), hex.dispose);
  }
}
