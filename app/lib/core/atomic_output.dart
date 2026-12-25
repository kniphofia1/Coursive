import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _MoveNative = Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32);
typedef _Move = int Function(Pointer<Utf16>, Pointer<Utf16>, int);

/// Stages next to the destination so the completed file is always on the
/// same filesystem. An interrupted replacement leaves the last export intact.
Future<void> publishFile(
  File target,
  Future<void> Function(File file) write,
) async {
  final stage = await target.parent.createTemp('.coursive-write-');
  try {
    final file = File(p.join(stage.path, p.basename(target.path)));
    await write(file);
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
    if (!Platform.isWindows) {
      await file.rename(target.path);
      return;
    }
    final kernel = DynamicLibrary.open('kernel32.dll');
    final move = kernel.lookupFunction<_MoveNative, _Move>('MoveFileExW');
    using((arena) {
      final from = file.absolute.path.toNativeUtf16(allocator: arena);
      final to = target.absolute.path.toNativeUtf16(allocator: arena);
      // MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH
      if (move(from, to, 0x1 | 0x8) == 0) {
        final code = kernel.lookupFunction<Uint32 Function(), int Function()>(
          'GetLastError',
        )();
        throw FileSystemException(
          'MoveFileExW',
          target.path,
          OSError('', code),
        );
      }
    });
  } finally {
    await stage.delete(recursive: true);
  }
}
