import 'canvas_ports.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';


mixin StudyViewport on ViewportBase {
  String get _viewportKey => 'study.viewport.v1:${canvasScope.edits.canvasId}';

  @override
  Future<(Offset, double)?> savedViewport() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_viewportKey);
      if (raw == null) return null;
      final v = jsonDecode(raw);
      if (v case {'x': num x, 'y': num y, 'z': num z} when x.isFinite && y.isFinite && z >= .05 && z <= 8) {
        return (Offset(x.toDouble(), y.toDouble()), z.toDouble());
      }
    } catch (_) {
      // A damaged preference only loses the remembered view.
    }
    return null;
  }

  @override
  void scheduleViewportSave() {
    viewportTimer?.cancel();
    viewportTimer = Timer(const Duration(milliseconds: 800), () {
      saveViewport();
      if (mounted && canvasScope.repository.externalAttached) {
        unawaited(canvasScope.repository.touchExternalDesk());
      }
    });
  }

  @override
  void saveViewport() {
    viewportTimer?.cancel();
    final d = document;
    if (d == null) return;
    // A soft keyboard's temporary lift is not part of the view.
    final camera = d.camera + Offset(0, d.keyboardLift);
    final value = jsonEncode({'x': camera.dx, 'y': camera.dy, 'z': d.zoom});
    final key = _viewportKey;
    unawaited(SharedPreferences.getInstance().then((p) => p.setString(key, value)));
  }
}
