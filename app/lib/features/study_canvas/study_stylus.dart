import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'study_document.dart';
import 'study_ink.dart';

mixin StudyStylus on InkInputBase {
  @override
  Future<void> startStylus() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    // Probe first: EventChannel reports a missing native plugin globally.
    try {
      await const MethodChannel('coursive/stylus').invokeMethod('status');
    } on MissingPluginException catch (_) {
      return;
    } on PlatformException catch (_) {
      return;
    }
    if (!mounted) return;
    stylusEvents = const EventChannel('coursive/stylus/events')
        .receiveBroadcastStream()
        .listen(_stylusEvent, onError: (_) {});
    unawaited(configureStylus());
  }

  @override
  Future<void> configureStylus() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await const MethodChannel('coursive/stylus')
          .invokeMethod('configure', {'prediction': predictionEnabled, 'buttons': penButtons});
    } on MissingPluginException catch (_) {
      // Older desktop/test shells still support ordinary pressure input.
    } on PlatformException catch (_) {
      // Pressure events still work without optional prediction and button support.
    }
  }

  @override
  void clearPrediction() {
    predictionExpiry?.cancel();
    predictionExpiry = null;
    if (predicted.isEmpty) return;
    predicted = [];
    canvasScope.scene.repaintInk();
  }

  void _stylusEvent(dynamic value) {
    if (!mounted || value is! Map) return;
    if (value['type'] == 'clear') {
      clearPrediction();
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == false ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    if (value['type'] == 'toggleEraser') {
      // A button pressed while drawing must not change a stroke's tool halfway.
      if (!penButtons || contacts.pointerIds.isNotEmpty || document == null) return;
      if (canvasScope.tools.activeTool == StudyTool.eraser) {
        canvasScope.tools.pickPen(canvasScope.tools.presetIndex);
      } else {
        canvasScope.tools.chooseTool(StudyTool.eraser);
      }
      if (!MediaQuery.disableAnimationsOf(context)) unawaited(HapticFeedback.selectionClick());
      return;
    }
    if (value['type'] != 'prediction' ||
        !predictionEnabled ||
        drawingPointer == null ||
        pendingShape != null ||
        inkGesture.hold.frozen ||
        inkGesture.points.isEmpty ||
        lastRealStylusTime != value['time'] ||
        !canvasScope.viewport.inking) {
      return;
    }
    final box = inputSurface.currentContext?.findRenderObject() as RenderBox?;
    final x = value['x'], y = value['y'], samples = value['points'];
    if (box == null || x is! num || y is! num || samples is! List) return;
    final actual = Offset(x.toDouble(), y.toDouble());
    if (!actual.isFinite || (actual - lastRealStylusPosition).distance > 3) return;
    var previous = Offset.zero;
    final preview = <InkPoint>[];
    for (final sample in samples.take(8)) {
      if (sample is! List || sample.length != 3 || sample.any((v) => v is! num || !v.isFinite)) {
        continue;
      }
      final p = Offset((sample[0] as num).toDouble(), (sample[1] as num).toDouble());
      if (!inkGesture.motion.accepts(p - actual, previous)) break;
      previous = p - actual;
      preview.add(
        InkPoint(
          canvasScope.viewport.toWorld(box.globalToLocal(p)),
          (sample[2] as num).toDouble().clamp(.05, 1),
        ),
      );
    }
    clearPrediction();
    if (preview.isEmpty) return;
    predicted = preview;
    acceptedPredictions++;
    canvasScope.scene.repaintInk();
    // A stopped pen cannot leave a predicted hook on screen indefinitely.
    predictionExpiry = Timer(const Duration(milliseconds: 24), () {
      lastRealStylusTime = null;
      if (mounted) clearPrediction();
    });
  }

  @override
  void realStylus(PointerEvent e) {
    clearPrediction();
    lastRealStylusTime = e.kind == PointerDeviceKind.stylus ? e.timeStamp.inMilliseconds : null;
    lastRealStylusPosition = e.position;
  }

  @override
  Future<void> stylusSettings() async {
    Map status = {};
    if (defaultTargetPlatform == TargetPlatform.android) {
      try {
        status = await const MethodChannel('coursive/stylus').invokeMapMethod('status') ?? {};
      } on MissingPluginException catch (_) {
        // The settings panel supports older shells without a status channel.
      } on PlatformException catch (_) {
        // The panel uses local settings when hardware status is unavailable.
      }
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) => AlertDialog(
          title: const Text('手写笔'),
          content: SizedBox(
            width: 330,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (defaultTargetPlatform == TargetPlatform.android) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('笔迹预测'),
                    subtitle: const Text('只改善笔尖预览，保存真实笔迹'),
                    value: predictionEnabled,
                    onChanged: (v) {
                      change(() => predictionEnabled = v);
                      clearPrediction();
                      unawaited(configureStylus());
                      unawaited(canvasScope.tools.saveBrushSettings());
                    },
                  ),
                  Text(
                    '预测引擎：${switch (status['backend']) {
                      'huawei' => '华为 Pencil Engine（无结果时回退 AndroidX）',
                      'androidx' => 'AndroidX',
                      _ => '未启用',
                    }}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  Text(
                    '本页接收 $acceptedPredictions 帧；引擎输出 ${status['previewFrames'] ?? 0} 帧（华为 ${status['vendorFrames'] ?? 0} / AndroidX ${status['fallbackFrames'] ?? 0}）；按钮 ${status['buttonEvents'] ?? 0} 次',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('笔按钮切换橡皮'),
                  subtitle: const Text('悬空按键切换；按住侧键落笔临时擦除。需要设备上报标准笔按钮事件。'),
                  value: penButtons,
                  onChanged: (v) {
                    change(() => penButtons = v);
                    unawaited(configureStylus());
                    unawaited(canvasScope.tools.saveBrushSettings());
                  },
                ),
                const Text('M-Pencil 双击和轻捏尚未验证；本设置不代表设备支持这些手势。', style: TextStyle(fontSize: 12)),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('完成'))],
        ),
      ),
    );
  }
}
