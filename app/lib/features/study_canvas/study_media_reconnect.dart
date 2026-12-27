import '../../core/api.dart' show errorText;
import 'dart:io';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/android_bridge.dart';
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import 'canvas_ports.dart';
import 'study_document.dart';

class MediaReconnect {
  MediaReconnect(this.owner, this.card);
  final CanvasScope owner;
  final StudyCard card;
  String get path => '${owner.widget.api.canvasPath(owner.widget.canvasId)}/media-binding';
  bool get current => owner.mounted && owner.document?.cardById(card.id) == card;

  Future<Map> _request(
    String action, {
    String? file,
    String? srt,
    int offset = 0,
    bool batch = false,
  }) async => await owner.widget.api.post(path, {
    'action': action,
    if (!batch) 'object_id': card.id,
    'path': ?file,
    'srt': ?srt,
    'offset_ms': offset,
  }, const Duration(minutes: 10)) as Map;

  Future<Map> resolve() async {
    if (!await owner.mount.flush() || !current) throw FormatException(l10n.studySelectionChanged);
    return _request('resolve');
  }

  Future<void> read(int ms) async {
    if (!current) return;
    final timeline = card.transcript;
    if (timeline == null) {
      await choose();
      return;
    }
    await showDialog<void>(context: owner.context, builder: (_) => TranscriptMoment(timeline, ms));
  }

  Future<void> choose() async {
    if (!current) return;
    int offset = 0;
    final choice = await showDialog<String>(
      context: owner.context,
      builder: (ctx) => SimpleDialog(
        title: Text(l10n.mediaReconnect),
        children: [
          if (card.mediaRef?.sha256.isNotEmpty == true) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: TextField(
                decoration: InputDecoration(labelText: l10n.mediaOffset, hintText: '0'),
                keyboardType: const TextInputType.numberWithOptions(signed: true),
                onChanged: (s) => offset = int.tryParse(s.trim()) ?? 0,
              ),
            ),
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'match'), child: Text(l10n.mediaFile)),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'folder'),
              child: Text(Platform.isAndroid ? l10n.mediaPickMany : l10n.mediaFolder),
            ),
          ],
          if (card.transcript != null)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'read'), child: Text(l10n.mediaRead)),
          if (card.mediaRef?.kind == 'provider')
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'provider'),
              child: Text(l10n.mediaCaptions),
            ),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'srt'), child: Text(l10n.mediaSrt)),
          if (card.mediaRef?.sha256.isNotEmpty == true)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, 'forget'), child: Text(l10n.mediaDetach)),
        ],
      ),
    );
    if (choice == null || !current) return;
    try {
      if (choice == 'read') {
        await read(owner.media.localVideoTimes[card.id] ?? 0);
        return;
      }
      if (!await owner.mount.flush() || !current) return;
      if (choice == 'forget') {
        await _request('forget');
        if (current) {
          owner.update(() => owner.media.activeLocalVideo = null);
          owner.toast(l10n.mediaForgot);
        }
        return;
      }
      if (choice == 'srt' || choice == 'provider') {
        final d = owner.document!, edit = d.edit;
        String? srt;
        if (choice == 'srt') {
          if (Platform.isAndroid) {
            final files = await AndroidBridge.pickCanvasMaterials(['srt'], multiple: false);
            if (files.isEmpty) return;
            final buffer = <int>[];
            await for (final part in files.single.openRead()) {
              if (buffer.length + part.length > 2 << 20) throw FormatException(l10n.studySelectionImageLimit);
              buffer.addAll(part);
            }
            srt = utf8.decode(buffer);
          } else {
            final file = await openFile(
              acceptedTypeGroups: [
                const XTypeGroup(label: 'SRT', extensions: ['srt']),
              ],
            );
            if (file == null) return;
            if (await file.length() > 2 << 20) throw FormatException(l10n.studySelectionImageLimit);
            srt = await file.readAsString();
          }
          if (srt.trim().isEmpty) throw FormatException(l10n.studySelectionEmpty);
        }
        final track = StudyTranscript.read(await _request('subtitles', srt: srt));
        if (!current || track == null || !d.editable(card.layer) || d.edit != edit) {
          throw FormatException(l10n.studySelectionChanged);
        }
        d.checkpoint();
        card.transcript = track;
        d.changed();
        await owner.mount.flush();
        await read(owner.media.localVideoTimes[card.id] ?? 0);
        return;
      }
      int count = 0;
      final batch = choice == 'folder';
      if (Platform.isAndroid) {
        final files = await AndroidBridge.pickCanvasMaterials([
          'mp4',
          'mov',
          'mkv',
          'webm',
          'm4v',
        ], multiple: batch);
        if (files.isEmpty) return;
        try {
          for (final f in files) {
            if (!current) return;
            final result = await owner.widget.api.upload(
              path,
              {'upload': '1', if (!batch) 'object_id': card.id, 'offset_ms': '$offset'},
              f.openRead(),
              f.length ?? -1,
            );
            count += result['matched'] as int;
          }
        } finally {
          await AndroidBridge.releaseCanvasMaterials(files);
        }
      } else {
        final picked = batch ? await getDirectoryPath() : (await openFile())?.path;
        if (picked == null || !current) return;
        final result = await _request('match', file: picked, offset: offset, batch: batch);
        count = result['matched'] as int;
      }
      if (!current) return;
      if (count > 0) owner.update(() => owner.media.activeLocalVideo = null);
      owner.toast(count == 0 ? l10n.mediaNoMatch : '${l10n.mediaConnected} ($count)');
    } catch (e) {
      if (current) owner.toast(errorText(e));
    }
  }
}

int transcriptIndex(StudyTranscript timeline, int ms) {
  final at = timeline.cues.lastIndexWhere((c) => c.start <= ms);
  return at < 0 ? 0 : at;
}

class TranscriptMoment extends StatefulWidget {
  const TranscriptMoment(this.timeline, this.ms, {super.key});
  final StudyTranscript timeline;
  final int ms;
  @override
  State<TranscriptMoment> createState() => _TranscriptMomentState();
}

class _TranscriptMomentState extends State<TranscriptMoment> {
  late int selected = transcriptIndex(widget.timeline, widget.ms);
  late final controller = ScrollController(initialScrollOffset: (selected - 1).clamp(0, selected) * 80.0);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.mediaRead),
    content: SizedBox(
      width: 560,
      height: 420,
      child: ListView.builder(
        controller: controller,
        itemCount: widget.timeline.cues.length,
        itemExtent: 80,
        itemBuilder: (context, i) {
          final cue = widget.timeline.cues[i];
          return ListTile(
            selected: i == selected,
            selectedTileColor: Theme.of(context).colorScheme.primaryContainer,
            leading: Text(fmtClock(cue.start)),
            title: Text(cue.text, maxLines: 3, overflow: TextOverflow.ellipsis),
            onTap: () => setState(() => selected = i),
            onLongPress: () => showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(content: SingleChildScrollView(child: SelectableText(cue.text))),
            ),
          );
        },
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonClose))],
  );
}
