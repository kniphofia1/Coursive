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
  });
  final Api api;
  final String path;
  final String? objectId;
  final Future<bool> Function()? prepare;
  final Future<void> Function() onReady;
  final bool compact;
  @override
  State<VideoRecovery> createState() => _VideoRecoveryState();
}

class _VideoRecoveryState extends State<VideoRecovery> {
  bool busy = false, cancelled = false;
  double? progress;
  String? job;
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
    final query = {'upload': '1', 'restore': '1', 'offset_ms': '0', 'object_id': ?widget.objectId};
    if (Platform.isAndroid) {
      final files = await AndroidBridge.pickCanvasMaterials(extensions, multiple: false);
      if (files.isEmpty) return false;
      try {
        if (!mounted) return false;
        await widget.api.upload(widget.path, query, files.first.openRead(), files.first.length ?? -1);
      } finally {
        await AndroidBridge.releaseCanvasMaterials(files);
      }
    } else {
      final file = await openFile(
        acceptedTypeGroups: [const XTypeGroup(label: 'Video', extensions: extensions)],
      );
      if (file == null || !mounted) return false;
      await widget.api.upload(widget.path, query, file.openRead(), await file.length());
    }
    return true;
  }

  Future<void> _run() async {
    if (busy) return;
    setState(() {
      busy = true;
      cancelled = false;
      progress = null;
    });
    try {
      if (widget.prepare != null && !await widget.prepare!() || !mounted) return;
      final api = widget.api;
      final start = await api.post(widget.path, {'action': 'restore', 'object_id': ?widget.objectId}) as Map;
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
            job = null;
            final pick = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(l10n.restoreVideo),
                content: Text('${status['message']}'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(l10n.commonCancel)),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(l10n.mediaFile)),
                ],
              ),
            );
            if (pick != true || !mounted || !await _upload()) return;
            break;
          }
          final data = status['progress'];
          if (data is Map && data['total'] is num && data['total'] > 0) {
            setState(() => progress = ((data['done'] as num) / (data['total'] as num)).clamp(0.0, 1.0));
          }
          await Future<void>.delayed(const Duration(milliseconds: 240));
        }
      }
      if (mounted && !cancelled) await widget.onReady();
    } catch (e) {
      if (mounted && !cancelled) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      job = null;
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!busy) {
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
        SizedBox.square(dimension: 17, child: CircularProgressIndicator(strokeWidth: 2, value: progress)),
        if (!widget.compact && progress != null)
          Text(' ${(progress! * 100).round()}%', style: const TextStyle(color: Colors.white)),
        IconButton(
          tooltip: l10n.commonCancel,
          onPressed: _cancel,
          icon: Icon(Icons.cancel_outlined, color: widget.compact ? null : Colors.white, size: 18),
        ),
      ],
    );
  }
}
