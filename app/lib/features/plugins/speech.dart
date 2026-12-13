import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';

import '../../core/api.dart';

/// Host-only playback. An unavailable voice never triggers a remote provider.
class OfflineSpeech {
  OfflineSpeech(this.call, {this.play = _play, this.native});
  final ApiCall call;
  final Future<void> Function(Uint8List) play;
  final Future<bool> Function(Map<String, String>)? native;
  static const _channel = MethodChannel('coursive/speech');

  Future<bool> speak(Map input) async {
    final text = input['text'], language = input['language'] ?? '';
    if (text is! String ||
        text.trim().isEmpty ||
        text.runes.length > 500 ||
        text.contains('\x00') ||
        language is! String ||
        (language.isNotEmpty &&
            !RegExp(r'^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8}){0,2}$')
                .hasMatch(language))) {
      return false;
    }
    final request = {'text': text.trim(), 'language': language};
    try {
      if (native != null) return await native!(request);
      if (Platform.isAndroid || Platform.isIOS) {
        return await _channel
                .invokeMethod<bool>('speak', request)
                .timeout(const Duration(seconds: 65)) ??
            false;
      }
      final response = await call('POST', '/api/speech/speak', request);
      if (response is! Map ||
          response['status'] != 'ready' ||
          response['audio'] is! String) {
        return false;
      }
      final bytes = base64Decode(response['audio']);
      if (bytes.length < 12 || bytes.length > 4 << 20) return false;
      await play(bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _play(Uint8List audio) async {
    final player = Player();
    final done = Completer<void>();
    final events = player.stream.completed.listen((complete) {
      if (complete && !done.isCompleted) done.complete();
    });
    try {
      await player.open(await Media.memory(audio));
      await done.future.timeout(const Duration(seconds: 60));
    } finally {
      await events.cancel();
      await player.dispose();
    }
  }
}
