import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;

/// Only the most recent resolved folder may publish file events.
class CanvasFolderWatch {
  CanvasFolderWatch(this.onChanged);
  final void Function() onChanged;
  StreamSubscription<FileSystemEvent>? _files;
  String? _watched;
  int _watchGeneration = 0;

  void stop() {
    _watchGeneration++;
    _watched = null;
    _files?.cancel();
    _files = null;
  }

  Future<void> watch(String? root, String libraryDir, String dir) async {
    if (root == null || libraryDir.isEmpty) {
      stop();
      return;
    }
    final requested = path.joinAll([
      root,
      ...path.posix.split(libraryDir),
      ...path.posix.split(dir),
    ]);
    if (_watched == requested) return;
    stop();
    final generation = _watchGeneration;
    _watched = requested;
    try {
      final base = await Directory(root).resolveSymbolicLinks();
      final local = path.normalize(
        path.join(base, path.relative(requested, from: root)),
      );
      final directory = Directory(local);
      if ((!path.equals(base, local) && !path.isWithin(base, local)) ||
          !path.equals(await directory.resolveSymbolicLinks(), local)) {
        if (generation == _watchGeneration) stop();
        return;
      }
      if (generation != _watchGeneration) return;
      _files = directory.watch().listen(
        (_) {
          if (generation == _watchGeneration) onChanged();
        },
        onError: (_) {
          if (generation == _watchGeneration) stop();
        },
        cancelOnError: true,
      );
    } on FileSystemException {
      if (generation == _watchGeneration) stop();
    } on UnsupportedError {
      if (generation == _watchGeneration) stop();
    }
  }
}
