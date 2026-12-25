import 'dart:async';
import 'dart:io';

import 'package:coursive/features/library/canvas_folder_watch.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final retry in [false, true]) {
    test(
      retry
          ? 'retries a rejected symlink after replacement'
          : 'watches the library root',
      () async {
        final parent = await Directory.systemTemp.createTemp();
        addTearDown(() => parent.delete(recursive: true));
        final root = await Directory('${parent.path}/base').create();
        final changed = Completer<void>();
        final watcher = CanvasFolderWatch(() {
          if (!changed.isCompleted) changed.complete();
        });
        addTearDown(watcher.stop);
        final name = retry ? 'folder' : '.';
        final local = '${root.path}/$name';
        if (retry) {
          final link = await Link(local).create(parent.path);
          await watcher.watch(root.path, name, '');
          await link.delete();
          await Directory(local).create();
        }
        await watcher.watch(root.path, name, '');
        await File('$local/edit').writeAsString('note');
        await changed.future.timeout(const Duration(seconds: 6));
      },
      skip: retry && Platform.isWindows,
    );
  }
}
