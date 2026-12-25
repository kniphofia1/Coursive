import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/atomic_output.dart';
import '../../core/android_bridge.dart';
import '../../core/mobile_platform.dart';
import '../../l10n/l10n.dart';
import '../../widgets/pickers.dart';

enum CanvasFormat {
  markdown('md', 'text/markdown'),
  pdf('pdf', 'application/pdf'),
  png('png', 'image/png'),
  bundle('coursive', 'application/zip');

  const CanvasFormat(this.suffix, this.mime);
  final String suffix, mime;
}

String exportTitle(String title) {
  var value = title
      .replaceAll(RegExp(r'[\x00-\x1f\\/:*?"<>|]'), '_')
      .trim()
      .characters
      .take(72)
      .toString()
      .replaceFirst(RegExp(r'[. ]+$'), '');
  if (value.isEmpty) value = 'Canvas';
  if (RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])($|\.)',
    caseSensitive: false,
  ).hasMatch(value)) {
    value = '_$value';
  }
  return value;
}

class ExportDestination {
  const ExportDestination();
  bool get android => defaultTargetPlatform == TargetPlatform.android;
  bool get mobile => android || MobilePlatform.embedded;

  Future<String?> save(
    BuildContext context,
    String title,
    CanvasFormat format,
    Future<void> Function(File) write,
  ) async {
    final stem = exportTitle(title);
    final name = '$stem.${format.suffix}';
    if (mobile) {
      return _share(
        name,
        format.mime,
        (dir) => write(File(p.join(dir.path, name))),
      );
    }
    final target = await pickSavePath(
      context,
      suggestedName: name,
      type: XTypeGroup(
        label: format.suffix.toUpperCase(),
        extensions: [format.suffix],
        mimeTypes: [format.mime],
        uniformTypeIdentifiers: format == CanvasFormat.bundle
            ? const ['app.coursive.canvas-bundle']
            : null,
      ),
      confirm: l10n.commonExport,
    );
    if (target == null) return null;
    await publishFile(File(target), write);
    return target;
  }

  Future<String?> markdown(
    BuildContext context,
    String title,
    Future<void> Function(Directory, String) write,
  ) async {
    final stem = exportTitle(title);
    if (mobile) {
      return _share('$stem.zip', 'application/zip', (dir) async {
        final folder = await Directory(p.join(dir.path, stem)).create();
        await write(folder, stem);
        await ZipFileEncoder().zipDirectory(
          folder,
          filename: p.join(dir.path, '$stem.zip'),
          followLinks: false,
        );
      });
    }
    final parent = await pickDirectory(context, confirm: l10n.commonExport);
    if (parent == null) return null;
    return writeDirectory(Directory(parent), stem, write);
  }

  Future<String> writeDirectory(
    Directory parent,
    String title,
    Future<void> Function(Directory, String) write,
  ) async {
    final stage = await parent.createTemp('.coursive-markdown-');
    var published = false;
    try {
      final stem = exportTitle(title);
      var destination = p.join(parent.path, stem);
      for (
        var n = 2;
        await FileSystemEntity.type(destination, followLinks: false) !=
            FileSystemEntityType.notFound;
        n++
      ) {
        destination = p.join(parent.path, '$stem ($n)');
      }
      await write(stage, stem);
      await stage.rename(destination);
      published = true;
      return p.join(destination, '$stem.md');
    } finally {
      if (!published) await stage.delete(recursive: true);
    }
  }

  Future<String?> _share(
    String name,
    String mime,
    Future<void> Function(Directory) write,
  ) async {
    final root = android
        ? Directory((await AndroidBridge.info())['cacheDir'] as String)
        : Directory.systemTemp;
    final stage = await root.createTemp('coursive-share-');
    try {
      await write(stage);
      final path = p.join(stage.path, name);
      final ok = android
          ? await AndroidBridge.saveAs(path, name: name, mime: mime)
          : await MobilePlatform.share(path);
      return ok ? name : null;
    } finally {
      await stage.delete(recursive: true);
    }
  }
}
