import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'desktop_window.dart';
import 'deep_link_gate.dart';

import 'shell_navigation.dart';
import '../features/player/player_page.dart';
import 'reference_navigation.dart';
import 'study_reference.dart';

/// Receives copied canvas addresses and historical `coursive-app://` links
/// (the Linux runner and the Android activity, over the `coursive/links`
/// channel), for example a timestamp clicked in an exported Obsidian note.
/// Links wait until the main screen is up, then open.
class DeepLinks {
  static const _channel = MethodChannel('coursive/links');
  static final _pending = <Uri>[];

  static Future<void> start([List<String> arguments = const []]) async {
    if (Platform.isWindows) arguments.forEach(_receive);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open' && call.arguments is String) _receive(call.arguments as String);
    });
    try {
      final initial = await _channel.invokeListMethod<String>('initial') ?? const <String>[];
      initial.forEach(_receive);
    } on MissingPluginException {
      // No native side on this platform yet.
    }
  }

  /// Called once the signed-in shell is showing.
  static void pause() => DeepLinkGate.pause();

  static void ready() {
    if (DeepLinkGate.ready) return;
    DeepLinkGate.ready = true;
    _flush();
  }

  static void _receive(String raw) {
    if (raw.length > 16384) return;
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.hasPort || uri.userInfo.isNotEmpty) return;
    // Only public canvas addresses can enter through the internal scheme.
    // Other targets, including material files, remain in-app references.
    if (uri.scheme != 'coursive-app' &&
        !(uri.scheme == 'coursive' && uri.host == 'canvas')) {
      return;
    }
    _pending.add(uri);
    _flush();
  }

  static void _flush() {
    final context = rootNavigatorKey.currentContext;
    if (!DeepLinkGate.ready || context == null) return;
    final links = List.of(_pending);
    _pending.clear();
    for (final uri in links) {
      if (!const {'canvas', 'notebook', 'note', 'lecture','material','space','slide','courseware','file'}.contains(uri.host)) {
        continue;
      }
      final ref = const {'slide','courseware','file'}.contains(uri.host)
          ? LibraryRef(uri)
          : CoursiveRef.fromUri(uri);
      if (ref is TimeRef) {
        // A system lecture link seeks playback even if it carries an excerpt.
        openRef(context, TimeRef(ref.lectureId, ref.seconds));
      } else if (ref is LectureRef) {
        Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
          builder: (_) => PlayerPage(lectureId: ref.lectureId, startInCanvas: true),
        ));
      } else if (ref != null) {
        openRef(context, ref);
      }
    }
    if (links.isNotEmpty) DesktopWindow.focus();
  }
}
