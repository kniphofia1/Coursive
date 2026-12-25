import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/space.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';

Future<bool> importMaterials(
  BuildContext context, {
  String? owner,
  Future<List<XFile>> Function()? pick,
}) async {
  final api = context.read<AppState>().api;
  var added = false;
  try {
    owner ??= await api.spaceIdFor();
    final files = await (pick?.call() ?? openFiles());
    for (final f in files) {
      if (f.name.contains('/') || f.name.contains('\\')) {
        throw FormatException(l10n.folderInvalidName);
      }
      final length = await f.length();
      await api.uploadCanvasFile(owner, f.name, f.openRead(), length);
      added = true;
    }
    if (added && context.mounted) {
      showToast(
        context,
        l10n.localVideosProgress(files.length, files.length),
        kind: ToastKind.success,
      );
    }
  } catch (e) {
    if (context.mounted) {
      showToast(
        context,
        e is FormatException ? l10n.folderInvalidName : l10n.spaceImportFailed,
        kind: e is FormatException ? ToastKind.warning : ToastKind.error,
      );
    }
  }
  return added;
}
