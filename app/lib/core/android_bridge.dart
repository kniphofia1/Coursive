import 'dart:io';

import 'package:flutter/services.dart';

/// The Android side of the app: MainActivity's "coursive/android" channel.
abstract final class AndroidBridge {
  static const _ch = MethodChannel('coursive/android');
  static Map<String, dynamic>? _info;
  static Future<T?> pdfNotes<T>(String op, String source, String output, {int? page, Map? edit, required int requestId}) =>
      _ch.invokeMethod<T>('pdfNotes', {'op': op, 'source': source, 'output': output, 'page': page, 'edit': edit, 'requestId':requestId});
  static Future<void> cancelPDFNotes(int requestId) => _ch.invokeMethod<void>('cancelPDFNotes', {'requestId':requestId});

  static Future<List<AndroidMaterial>> pickCanvasMaterials(List<String> extensions, {required bool multiple}) async {
    final rows = await _ch.invokeListMethod<dynamic>('pickCanvasMaterials', {'extensions': extensions, 'multiple': multiple});
    return [for (final row in rows ?? const []) AndroidMaterial(row['id'] as String, row['name'] as String, row['length'] as int?)];
  }

  static Future<void> releaseCanvasMaterials(Iterable<AndroidMaterial> files) =>
      _ch.invokeMethod<void>('releaseCanvasMaterials', {'ids': [for (final file in files) file.id]});

  /// nativeLibraryDir, filesDir, cacheDir, abi, sdk.
  static Future<Map<String, dynamic>> info() async =>
      _info ??= (await _ch.invokeMapMethod<String, dynamic>('info'))!;

  /// Copies an asset the APK carries (android/app/src/main/assets) to [dest].
  static Future<void> extractAsset(String name, String dest) =>
      _ch.invokeMethod('extractAsset', {'name': name, 'dest': dest});

  /// Opens a file in another app; false when none can show it.
  static Future<bool> openFile(String path) async =>
      await _ch.invokeMethod<bool>('openFile', {'path': path}) ?? false;

  /// Opens the system installer for a downloaded APK; false when the user
  /// has first to let Coursive install apps (the settings screen opens).
  static Future<bool> installPackage(String path) async =>
      await _ch.invokeMethod<bool>('installPackage', {'path': path}) ?? false;

  /// Offers a file to other apps (save to Files, send to a drive…).
  static Future<void> share(String path, {String? title}) =>
      _ch.invokeMethod('share', {'path': path, 'title': title});

  /// Asks where to save a copy of [path] with the system's document
  /// screen; false when cancelled.
  static Future<bool> saveAs(
    String path, {
    required String name,
    required String mime,
  }) async =>
      await _ch.invokeMethod<bool>('saveAs', {
        'path': path,
        'name': name,
        'mime': mime,
      }) ??
      false;

  /// The native picker stages one ZIP in the app cache. Its lifetime ends when
  /// the consumer finishes, including early returns and failed uploads.
  static Future<T?> withBackupFile<T>(Future<T?> Function(File) use) async {
    final path = await _ch.invokeMethod<String>('pickBackup');
    if (path == null) return null;
    final file = File(path);
    try {
      return await use(file);
    } finally {
      await file.delete().catchError((_) => file);
    }
  }

  static Future<String?> pickLegacyLibrary()=>_ch.invokeMethod<String>('pickLegacyLibrary');
  static Future<bool> releaseLegacyLibrary(String path) async =>
      await _ch.invokeMethod<bool>('releaseLegacyLibrary', {'path': path}) ?? false;

  static Future<bool> recoverLegacyImports() async =>
      await _ch.invokeMethod<bool>('recoverLegacyImports') ?? false;

  static Future<Map<String, dynamic>?> pickSyncFolder(String? configuredTree) =>
      _ch.invokeMapMethod<String, dynamic>('pickSyncFolder', {
        'configuredTree': configuredTree,
      });
  static Future<Map<String, dynamic>?> syncFolderBridge(String tree, {bool renew = false}) =>
      _ch.invokeMapMethod<String, dynamic>('syncFolderBridge', {'tree': tree, if (renew) 'renew': true});

  /// Keeps the app running in the background with a notification.
  static Future<void> keepAlive(bool on, {String? text}) =>
      _ch.invokeMethod('keepAlive', {'on': on, 'text': text});
}

class AndroidMaterial {
  const AndroidMaterial(this.id, this.name, this.length);
  final String id, name;
  final int? length;

  Stream<List<int>> openRead() async* {
    try {
      while (true) {
        final bytes = await AndroidBridge._ch.invokeMethod<Uint8List>('nextMaterialChunk', {'id': id});
        if (bytes == null) return;
        yield bytes;
      }
    } finally {
      await AndroidBridge.releaseCanvasMaterials([this]);
    }
  }
}
