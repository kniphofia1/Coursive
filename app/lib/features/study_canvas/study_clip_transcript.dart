import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../l10n/l10n.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'study_document.dart';

mixin StudyClipTranscription on MediaBase {
  @override
  Future<void> transcribeClip(StudyDocument doc, StudyCard card) async {
    final video = localVideoKeys[card.id]?.currentState;
    final lecture = card.type == 'lecture';
    final from = lecture
        ? widget.ctl.position.value.inMilliseconds
        : video?.positionMs ?? localVideoTimes[card.id] ?? 0;
    final duration = lecture
        ? widget.ctl.duration.inMilliseconds
        : video?.session?.duration.inMilliseconds ?? 0;
    final to = duration > 0 ? math.min(duration, from + 30000) : from + 30000;
    if (from >= to) {
      toast(l10n.studyClipNoSpeech);
      return;
    }
    if (!await canvasScope.mount.flush() ||
        !context.mounted ||
        document != doc ||
        !doc.cards.contains(card)) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _ClipTranscriptDialog(
        api: widget.api,
        canvas: widget.apiWorkspace,
        card: card.id,
        from: from,
        to: to,
      ),
    );
  }
}

class _ClipTranscriptDialog extends StatefulWidget {
  const _ClipTranscriptDialog({
    required this.api,
    required this.canvas,
    required this.card,
    required this.from,
    required this.to,
  });
  final Api api;
  final String canvas, card;
  final int from, to;

  @override
  State<_ClipTranscriptDialog> createState() => _ClipTranscriptDialogState();
}

class _ClipTranscriptDialogState extends State<_ClipTranscriptDialog> {
  late final result = _read();

  Future<String> _read() async {
    final api = widget.api, canvas = widget.canvas;
    final task = await api.prepareStudyMedia(canvas, {
      'object_id': widget.card,
      'from_ms': widget.from,
      'to_ms': widget.to,
      'transcribe': true,
      'frame': false,
    });
    final id = task['id'] as String;
    var running = true;
    try {
      while (mounted) {
        final current = await api.studyMediaTask(canvas, id);
        if (current['state'] != 'running') {
          running = false;
          if (current['state'] != 'done') {
            throw FormatException(current['message'] as String? ?? l10n.studyVideoUnavailable);
          }
          final text = (current['result']?['text'] as String? ?? '').trim();
          return text.isEmpty ? l10n.studyClipNoSpeech : text;
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      return '';
    } finally {
      if (running) await api.cancelStudyMedia(canvas, id);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.studyTranscribeClip),
    content: FutureBuilder<String>(
      future: result,
      builder: (_, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        return SingleChildScrollView(child: SelectableText(snapshot.hasError ? errorText(snapshot.error!) : snapshot.data!));
      },
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose))],
  );
}
