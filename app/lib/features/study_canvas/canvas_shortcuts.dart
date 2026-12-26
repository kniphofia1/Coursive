import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'canvas_actions.dart';
import 'canvas_commands.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_widget_card.dart';

bool canvasShortcut(
  CanvasScope scope,
  LogicalKeyboardKey key, {
  bool early = false,
}) {
  final e = scope.edits;
  if (scope.input.contacts.active ||
      e.textCard != null ||
      scope.reader.focusedMaterial != null) {
    return false;
  }
  final focus = FocusManager.instance.primaryFocus?.context;
  if (focus != null &&
      (focus.widget is EditableText ||
          focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
    return false;
  }
  final pressed = LogicalKeyboardKey.collapseSynonyms({
    ...HardwareKeyboard.instance.logicalKeysPressed,
    // ignore: deprecated_member_use
    ...RawKeyboard.instance.keysPressed,
  });
  final meta = pressed.contains(LogicalKeyboardKey.meta),
      ctrl = pressed.contains(LogicalKeyboardKey.control),
      shift = pressed.contains(LogicalKeyboardKey.shift),
      alt = pressed.contains(LogicalKeyboardKey.alt);
  if (alt && key == LogicalKeyboardKey.arrowLeft ||
      meta && key == LogicalKeyboardKey.bracketLeft) {
    return scope.evidence.goBack();
  }
  if (alt || ctrl && meta) return false;
  final modified = meta || ctrl;
  if (early && !modified) return false;
  if (modified &&
      (e.detail.objectId != null || widgetSessionActive(scope)) &&
      [
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyV,
      ].contains(key)) {
    return false;
  }
  if (modified &&
      (!shift && key == LogicalKeyboardKey.keyK ||
          shift && key == LogicalKeyboardKey.keyP)) {
    unawaited(openCanvasCommands(scope, canvasActions));
    return true;
  }
  String? id;
  if (modified) {
    if (key == LogicalKeyboardKey.keyZ) id = shift ? 'redo' : 'undo';
    if (!shift) {
      id ??= {
        LogicalKeyboardKey.keyC: 'copy',
        LogicalKeyboardKey.keyX: 'cut',
        LogicalKeyboardKey.keyV: 'paste',
        LogicalKeyboardKey.keyF: 'find',
      }[key];
    }
  } else if (shift) {
    id = {
      LogicalKeyboardKey.digit1: 'fit',
      LogicalKeyboardKey.digit2: 'focus',
    }[key];
  } else {
    id = {
      LogicalKeyboardKey.keyV: 'select',
      LogicalKeyboardKey.keyH: 'pan',
      LogicalKeyboardKey.keyD: 'pen',
      LogicalKeyboardKey.keyE: 'eraser',
      LogicalKeyboardKey.keyF: 'focus',
      LogicalKeyboardKey.digit0: 'actual',
      LogicalKeyboardKey.numpad0: 'actual',
      LogicalKeyboardKey.bracketLeft: 'previous',
      LogicalKeyboardKey.bracketRight: 'next',
    }[key];
    if (e.selectionReady &&
        scope.tools.activeTool == StudyTool.region &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      id = 'ask';
    }
  }
  if ([
    LogicalKeyboardKey.equal,
    LogicalKeyboardKey.add,
    LogicalKeyboardKey.numpadAdd,
  ].contains(key)) {
    id = 'zoom-in';
  }
  if ([
    LogicalKeyboardKey.minus,
    LogicalKeyboardKey.numpadSubtract,
  ].contains(key)) {
    id = 'zoom-out';
  }
  if (id == null) return false;
  // A direct paste may be newer than the most recent focus event.
  final r = canvasActions(scope, clipboard: id == 'paste' ? true : null);
  if (r['canvas/$id']?.enabled != true) return false;
  scope.document!.endNudge();
  unawaited(r.execute('canvas/$id'));
  return true;
}
