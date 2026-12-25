import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../core/open_path.dart';
import '../../widgets/states.dart';
import '../../l10n/l10n.dart';

Future<void> confirmDeleteFiles(
  BuildContext context, {
  required String what,
  required Future<int> Function() run,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.delete_forever_outlined),
      title: Text(l10n.downloadsDeleteFilesTitle),
      content: Text(l10n.downloadsDeleteFilesBody(what)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.commonDelete),
        ),
      ],
    ),
  );
  if (ok != true) return;
  try {
    final freed = await run();
    if (context.mounted) {
      showToast(
        context,
        l10n.downloadsDeletedFreed(fmtBytes(freed)),
        kind: ToastKind.success,
      );
    }
  } catch (e) {
    if (context.mounted) {
      showToast(context, errorText(e), kind: ToastKind.error);
    }
  }
}

Future<void> revealLecture(BuildContext context, String lectureId) async {
  try {
    final r = await context.read<AppState>().api.get(
      '/api/lectures/$lectureId',
    ) as Map;
    final dir = (r['lecture'] as Map)['dir']?.toString() ?? '';
    final root = r['library_root']?.toString() ?? '';
    final ok = dir.isNotEmpty && await openPath(p.join(root, dir));
    if (!ok && context.mounted) {
      showToast(context, l10n.commonCannotOpenFolder, kind: ToastKind.error);
    }
  } catch (e) {
    if (context.mounted) {
      showToast(context, errorText(e), kind: ToastKind.error);
    }
  }
}
