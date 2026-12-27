import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

import '../../core/api.dart';
import '../../core/clipboard_files.dart';
import '../../core/platform_drop_target.dart';
import '../../core/chat_core.dart';
import '../../l10n/l10n.dart';
import 'attachment_preview.dart';
import '../../widgets/states.dart';

class AttachmentComposer extends StatefulWidget {
  const AttachmentComposer({
    super.key,
    required this.api,
    required this.thread,
    required this.core,
    required this.input,
    required this.child,
    this.canvas,
    this.space,
    this.place,
    this.clipboardFiles,
  });
  final Future<List<XFile>> Function()? clipboardFiles;
  final Api api;
  final ChatCoreController core;
  final String thread;
  final String? canvas, space;
  final TextEditingController input;
  final Widget child;
  final PlaceCards? place;
  @override
  State<AttachmentComposer> createState() => _Composer();
}

class _Composer extends State<AttachmentComposer> {
  final pending = <XFile, double?>{};
  ChatCoreController get core => widget.core;
  @override
  void initState() {
    super.initState();
    restore();
  }

  @override
  void didUpdateWidget(AttachmentComposer old) {
    super.didUpdateWidget(old);
    if (widget.thread != old.thread || widget.core != old.core) {
      pending.clear();
      restore();
    }
  }

  Future<void> restore() async {
    try {
      await core.bindFiles(widget.api, widget.thread);
      if (mounted && core.files.isNotEmpty) setState(() {});
    } catch (_) {
      notice(l10n.attMissing);
    }
  }

  void notice(String message) {
    if (mounted) showToast(context, message, kind: ToastKind.warning);
  }

  Future<void> save() async {
    setState(() {
      core.pendingFiles = pending.length;
    });
    try {
      await core.persistFiles(widget.api, widget.thread);
    } catch (_) {
      notice(l10n.attMissing);
    }
  }

  Future<bool> detach(Map f) async {
    final thread = widget.thread;
    final index = core.files.indexOf(f);
    if (index < 0) return false;
    setState(() => core.files.removeAt(index));
    try {
      await core.persistFiles(widget.api, thread);
      return true;
    } catch (_) {
      if (mounted && widget.thread == thread) setState(() => core.files.add(f));
      rethrow;
    }
  }

  Future<void> add(XFile f) async {
    if (!mounted) return;
    if (!pending.containsKey(f) && core.files.length + pending.length >= 12) {
      notice(l10n.attLimit);
      return;
    }
    final key = widget.thread;
    bool current() => mounted && key == widget.thread && pending.containsKey(f);
    setState(() {
      pending[f] = 0;
      core.pendingFiles = pending.length;
    });
    try {
      final length = await f.length();
      if (!current()) return;
      if (length > 300 << 20) {
        setState(() {
          pending.remove(f);
          core.pendingFiles = pending.length;
        });
        notice(l10n.attTooLarge);
        return;
      }
      if (length > 20 << 20) notice(l10n.attLocal);
      var sent = 0;
      final bytes = f.openRead().map((chunk) {
        sent += chunk.length;
        if (current() && length > 0) {
          setState(() => pending[f] = (sent / length).clamp(0, 1));
        }
        return chunk;
      });
      final ref = await widget.api.upload(
        '/api/attachments',
        {'name': f.name, 'canvas': ?widget.canvas},
        bytes,
        length,
      ) as Map;
      if (!current()) return;
      pending.remove(f);
      if (!core.files.any((e) => e['sha256'] == ref['sha256'])) {
        core.files.add(ref);
      }
      await save();
    } catch (_) {
      if (current()) setState(() => pending[f] = null);
    }
  }

  Future<void> choose() async {
    try {
      for (final f in await openFiles()) {
        await add(f);
      }
    } catch (_) {
      notice(l10n.attMissing);
    }
  }

  Future<void> paste() async {
    final thread = widget.thread;
    bool current() => mounted && thread == widget.thread;
    try {
      if (widget.clipboardFiles != null) {
        for (final f in await widget.clipboardFiles!()) {
          if (current()) await add(f);
        }
        return;
      }
      final paths = Platform.isMacOS
          ? await readMacClipboardFiles()
          : await Pasteboard.files();
      if (paths.isNotEmpty) {
        for (final path in paths) {
          if (current()) await add(XFile(path));
        }
        return;
      }
    } catch (_) {
      // Some clipboards expose images without any file URLs. Try the bitmap next.
    }
    try {
      final bytes = await readClipboardBitmap();
      if (bytes != null && bytes.isNotEmpty && current()) {
        await add(
          XFile.fromData(bytes, path: 'clipboard.png', mimeType: 'image/png'),
        );
        return;
      }
    } catch (_) {
      // A text-only clipboard may not have a supported bitmap representation.
    }
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (!current() || text == null) return;
    final v = widget.input.value;
    final range = v.selection.isValid
        ? v.selection
        : TextSelection.collapsed(offset: v.text.length);
    widget.input.value = v.replaced(range, text);
  }

  @override
  Widget build(BuildContext context) => PlatformDropTarget(
    onDragDone: (event) async {
      for (final f in event.files.whereType<DropItemFile>()) {
        await add(f);
      }
    },
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyV, meta: true): paste,
        const SingleActivator(LogicalKeyboardKey.keyV, control: true): paste,
      },
      child: _FileScope(state: this, child: widget.child),
    ),
  );
}

class _FileScope extends InheritedWidget {
  const _FileScope({required this.state, required super.child});
  final _Composer state;
  @override
  bool updateShouldNotify(_FileScope oldWidget) => true;
}

class AttachmentButton extends StatelessWidget {
  const AttachmentButton({super.key, this.style});
  final ButtonStyle? style;
  @override
  Widget build(BuildContext context) {
    final state = context
        .dependOnInheritedWidgetOfExactType<_FileScope>()
        ?.state;
    if (state == null) return const SizedBox.shrink();
    return IconButton(
      style: style ?? composerControl(),
      tooltip: l10n.attPick,
      onPressed: state.choose,
      icon: const Icon(Icons.attach_file_rounded),
    );
  }
}

/// One line of composer input and every control beside it share this
/// height, so a bottom-aligned row keeps each icon centred on the last line
/// of text whatever the density: a touch target where the platform pads
/// them, 40 otherwise.
double composerLine(BuildContext context) =>
    Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded
    ? kMinInteractiveDimension
    : 40;

/// A 40 dp circular composer control, its touch target padded to
/// [composerLine]; merged over [style].
ButtonStyle composerControl([ButtonStyle? style]) =>
    (style ?? const ButtonStyle()).merge(
      IconButton.styleFrom(
        fixedSize: const Size.square(40),
        minimumSize: Size.zero,
        padding: EdgeInsets.zero,
        iconSize: 22,
        visualDensity: VisualDensity.standard,
      ),
    );

/// Input padding that makes one line of [style] exactly [composerLine] tall.
EdgeInsets composerInputPadding(
  BuildContext context,
  TextStyle? style, {
  double horizontal = 0,
}) {
  final line = (style?.fontSize ?? 16) * (style?.height ?? 1.5);
  return EdgeInsets.symmetric(
    horizontal: horizontal,
    vertical: math.max(0, (composerLine(context) - line) / 2),
  );
}

class AttachmentTray extends StatelessWidget {
  const AttachmentTray({super.key});
  @override
  Widget build(BuildContext context) {
    final s = context.dependOnInheritedWidgetOfExactType<_FileScope>()?.state;
    if (s == null || s.core.files.isEmpty && s.pending.isEmpty) {
      return const SizedBox.shrink();
    }
    final w = s.widget;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 112),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              l10n.attSendHint,
              style: Theme.of(context).textTheme.labelSmall,
            ),
            AttachmentChips(
              w.api,
              s.core.files,
              space: w.space,
              canvas: w.canvas,
              place: w.place,
              remove: s.detach,
            ),
            for (final entry in s.pending.entries)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.key.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (entry.value == null)
                    TextButton(
                      onPressed: () => s.add(entry.key),
                      child: Text(l10n.commonRetry),
                    )
                  else
                    Expanded(
                      child: LinearProgressIndicator(value: entry.value),
                    ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () {
                      s.pending.remove(entry.key);
                      s.save();
                    },
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
