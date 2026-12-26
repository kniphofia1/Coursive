import 'dart:convert';
import 'dart:io';

import 'package:pasteboard/pasteboard.dart';
import 'package:flutter/services.dart';

/// Query format availability only, never clipboard contents, on focus. Hosts
/// without metadata support must still allow explicit image and file pastes.
abstract final class ClipboardAvailability {
  static bool available = true;
  static int _ticket = 0;
  static void copied() {
    _ticket++;
    available = true;
  }
  static Future<void> refresh() async {
    final ticket = ++_ticket;
    final channel = Platform.isAndroid ? 'coursive/android' :
        Platform.isWindows ? 'coursive/links' : 'coursive/clipboard';
    try {
      final result = await MethodChannel(channel).invokeMethod<bool>('hasClipboardContent');
      if (ticket == _ticket) available = result ?? true;
    } on MissingPluginException {
      if (ticket == _ticket) available = true;
    } on PlatformException {
      if (ticket == _ticket) available = true;
    }
  }
}

Future<Uint8List?> readClipboardBitmap() => Pasteboard.image;

/// Read Finder's file URLs only when the user invokes Paste. AppKit resolves
/// percent escapes and preserves multiple files and non-ASCII names.
Future<List<String>> readMacClipboardFiles() async {
  if (!Platform.isMacOS) return const [];
  final result = await Process.run('/usr/bin/osascript', [
    '-l',
    'JavaScript',
    '-e',
    r'''
      ObjC.import('AppKit');
      function run() {
        const items = $.NSPasteboard.generalPasteboard.pasteboardItems;
        const paths = [];
        for (let i = 0; i < items.count; i++) {
          const raw = ObjC.unwrap(items.objectAtIndex(i).stringForType('public.file-url'));
          if (typeof raw !== 'string') continue;
          const url = $.NSURL.URLWithString(raw);
          if (url.isFileURL) paths.push(ObjC.unwrap(url.path));
        }
        return JSON.stringify(paths);
      }
    ''',
  ]);
  if (result.exitCode != 0) {
    throw ProcessException(
      'osascript',
      const [],
      result.stderr.toString(),
      result.exitCode,
    );
  }
  return (jsonDecode(result.stdout as String) as List).cast<String>();
}
