import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/android_bridge.dart';
import '../../core/api.dart';
import '../../l10n/l10n.dart';

/// One recovery action for the recording placeholder and the canvas header.
class VideoRecovery extends StatefulWidget {
  const VideoRecovery({
    super.key,
    required this.api,
    required this.path,
    required this.onReady,
    this.objectId,
    this.prepare,
    this.compact = false,
    this.onNotice,
  });
  final Api api;
  final String path;
  final String? objectId;
  final Future<bool> Function()? prepare;
  final Future<void> Function() onReady;
  final bool compact;
  final ValueChanged<String>? onNotice;
  @override
  State<VideoRecovery> createState() => _VideoRecoveryState();
}

class _VideoRecoveryState extends State<VideoRecovery> {
  bool busy = false, cancelled = false;
  double? progress;
  String? job;
  String? failure;

  Future<void> _cancel() async {
    cancelled = true;
    if (job case final path?) {
      try {
        await widget.api.delete(path);
      } catch (_) {
        /* Completion may have raced cancellation. */
      }
    }
  }

  Future<bool> _upload() async {
    const extensions = ['mp4', 'm4v', 'mov', 'mkv', 'webm'];
    final query = {
      'upload': '1',
      'restore': '1',
      'offset_ms': '0',
      'object_id': ?widget.objectId,
    };
    if (Platform.isAndroid) {
      final files = await AndroidBridge.pickCanvasMaterials(
        extensions,
        multiple: false,
      );
      if (files.isEmpty) return false;
      try {
        if (!mounted) return false;
        await widget.api.upload(
          widget.path,
          query,
          files.first.openRead(),
          files.first.length ?? -1,
        );
      } finally {
        await AndroidBridge.releaseCanvasMaterials(files);
      }
    } else {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(label: 'Video', extensions: extensions),
        ],
      );
      if (file == null || !mounted) return false;
      await widget.api.upload(
        widget.path,
        query,
        file.openRead(),
        await file.length(),
      );
    }
    return true;
  }

  void _failed(String message) {
    failure = message;
    if (widget.compact) widget.onNotice?.call(message);
  }

  Future<void> _run({bool local = false}) async {
    if (busy) return;
    setState(() {
      busy = true;
      cancelled = false;
      progress = null;
    });
    try {
      if (widget.prepare != null && !await widget.prepare!()) return;
      if (!mounted || cancelled) return;
      if (local) {
        if (await _upload() && mounted) {
          failure = null;
          await widget.onReady();
        }
        return;
      }
      final api = widget.api;
      final start = await api.post(widget.path, {
        'action': 'restore',
        'object_id': ?widget.objectId,
      }) as Map;
      if (start['id'] case final String id) {
        job = '/api/video-recovery/$id';
        if (cancelled) {
          await _cancel();
          return;
        }
        while (mounted && !cancelled) {
          final status = await api.get(job!) as Map;
          if (!mounted || cancelled) return;
          if (status['state'] == 'done') break;
          if (status['state'] == 'cancelled') return;
          if (status['state'] == 'failed') {
            _failed('${status['message']}');
            return;
          }
          final data = status['progress'];
          if (data is Map && data['total'] is num && data['total'] > 0) {
            setState(
              () => progress = ((data['done'] as num) / (data['total'] as num))
                  .clamp(0.0, 1.0),
            );
          }
          await Future<void>.delayed(const Duration(milliseconds: 240));
        }
      }
      if (mounted && !cancelled) await widget.onReady();
    } catch (e) {
      if (mounted && !cancelled) {
        _failed(errorText(e));
      }
    } finally {
      job = null;
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      Semantics(container: true, explicitChildNodes: true, child: _controls());

  // Keep the failure and file picker in the original surface. Dismissing a
  // modal while restoring the player can reparent the native semantics tree.
  Widget _fallback(String message) {
    final choose = FilledButton.tonalIcon(
      onPressed: () => _run(local: true),
      icon: const Icon(Icons.video_file_outlined, size: 18),
      label: Text(l10n.mediaFile),
    );
    final dismiss = IconButton(
      tooltip: l10n.commonCancel,
      onPressed: () => setState(() => failure = null),
      icon: Icon(Icons.close, color: widget.compact ? null : Colors.white),
    );
    if (widget.compact) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Tooltip(message: message, child: choose),
          dismiss,
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(alignment: WrapAlignment.center, children: [choose, dismiss]),
        ],
      ),
    );
  }

  Widget _controls() {
    if (!busy) {
      if (failure case final message?) return _fallback(message);
      if (widget.compact) {
        return IconButton(
          tooltip: l10n.restoreVideo,
          onPressed: _run,
          icon: const Icon(Icons.download_rounded, size: 18),
        );
      }
      return FilledButton.icon(
        onPressed: _run,
        icon: const Icon(Icons.download_rounded),
        label: Text(l10n.restoreVideo),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 17,
          child: CircularProgressIndicator(strokeWidth: 2, value: progress),
        ),
        if (!widget.compact && progress != null)
          Text(
            ' ${(progress! * 100).round()}%',
            style: const TextStyle(color: Colors.white),
          ),
        if (failure == null)
          IconButton(
            tooltip: l10n.commonCancel,
            onPressed: _cancel,
            icon: Icon(
              Icons.cancel_outlined,
              color: widget.compact ? null : Colors.white,
              size: 18,
            ),
          ),
      ],
    );
  }
}
