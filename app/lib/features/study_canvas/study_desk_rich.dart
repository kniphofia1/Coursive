import 'canvas_ports.dart';
import '../../core/api.dart';
import '../../core/models.dart' hide Source;
import '../../l10n/l10n.dart';
import '../../widgets/coursive_markdown.dart';
import '../../widgets/states.dart';
import '../courses/download_sheet.dart' show showDownloadSheet;
import '../player/playback_focus.dart';

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as file_path;

import 'study_canvas_local_video.dart';
import 'study_content.dart';
import 'study_document.dart';

bool _hasDeskRecording(Map data) {
  final lecture = Lecture(Map<String, dynamic>.from(data['lecture'] as Map? ?? {}));
  return lecture.hasStudyMaterial ||
      (data['assets'] as List? ?? const []).whereType<Map>().any(
        (a) => a['kind'] == 'video' || a['kind'] == 'transcript',
      );
}

mixin CanvasRichDeskPreview on DeskBase {
  @override
  Future<void> openDeskTime(String lecture, int? time, {bool waitForFocus = false}) async {
    final focus = PlaybackFocus.instance;
    final ticket = focus.request();
    try {
      final info = await widget.api.get('/api/lectures/${Uri.encodeComponent(lecture)}') as Map;
      if (!mounted || !focus.current(ticket)) return;
      if (!_hasDeskRecording(info)) {
        toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
        return;
      }
      while (waitForFocus && canvasScope.viewport.fly.isAnimating) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !focus.current(ticket)) return;
      }
      await canvasScope.reader.playReadingReference(lecture, time, ticket: ticket);
    } catch (_) {
      if (mounted && focus.current(ticket)) toast(l10n.studyVideoUnavailable, kind: ToastKind.warning);
    }
  }

  @override
  Widget deskSourceButtons(List<StudyAnchor> sources) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        for (final source in sources.where((a) => a.documentId.startsWith('desk-source/')))
          TextButton.icon(
            icon: const Icon(Icons.format_quote, size: 16),
            label: Text(source.quote.characters.take(28).toString()),
            onPressed: () => _readDeskSource(source),
          ),
      ],
    ),
  );

  @override
  Future<Map> deskSourceReceipt(StudyAnchor source) async {
    final task = source.documentId.substring('desk-source/'.length);
    return await widget.api.get(
      '$deskPath/drafts/${Uri.encodeComponent(task)}/sources/${Uri.encodeComponent(source.id)}',
    ) as Map;
  }

  Future<void> _readDeskSource(StudyAnchor source) async {
    try {
      final result = await deskSourceReceipt(source);
      if (!context.mounted) return;
      final anchor = StudyAnchor.fromJson(result['anchor'] as Map);
      if (result['kind'] == 'read_transcript') {
        await canvasScope.reader.playReadingReference(result['lecture_id'] as String, anchor.timeStartMs);
      } else if (result['kind'] == 'source_slice') {
        await canvasScope.evidence.focusSource(anchor);
      } else {
        await showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: Text('${result['path']} · ${anchor.start}–${anchor.end}'),
            content: SingleChildScrollView(child: SelectableText('${result['text']}')),
          ),
        );
      }
    } catch (error) {
      if (mounted) toast(errorText(error), kind: ToastKind.error);
    }
  }

  @override
  Future<void> previewRichDesk(Map draft) => showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text('${draft['title']}'),
      content: SizedBox(
        width: 600,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final op in (draft['operations'] as List).whereType<Map>())
              if (op['op'] == 'link_anchor' &&
                  op['source'] is Map && op['source']['card'] is String &&
                  op['target'] is Map && op['target']['card'] is String)
                ListTile(
                  leading: const Icon(Icons.link),
                  title: Text('${op['preview']}'),
                  subtitle: Text('${op['source']['card']} → ${op['target']['card']} · ${op['relation']}'),
                )
              else if (const {'add', 'add_widget_card', 'update', 'upsert_term_card', 'add_quiz_card', 'add_lecture_card', 'add_material_card'}.contains(op['op']))
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${op['title'] ?? document?.cardById(op['id'] as String)?.title ?? ''}', style: Theme.of(context).textTheme.titleMedium),
                      if (op['teaching_plan'] case final Map plan)
                        for (final key in ['bottleneck','interaction','visual_mapping','initial_example'])
                          if (plan[key] case final String value) Text(value),
                      if (op['op'] == 'add_material_card')
                        _previewDeskFile(draft['id'], op)
                      else if (op['op'] == 'add_lecture_card')
                        CanvasDeskLecturePreview(
                          api: widget.api,
                          lecture: op['lecture_id'],
                          open: () {
                            Navigator.pop(dialog);
                            canvasScope.reader.playReadingReference(op['lecture_id'], 0);
                          },
                        )
                      else if (op['format'] == 'markdown')
                        CoursiveMarkdown('${op['text'] ?? ''}', allowRemoteImages: false)
                      else
                        SelectableText('${op['text'] ?? ''}'),
                      if (op['verified'] is List)
                        deskSourceButtons([
                          for (final p in op['verified']) StudyAnchor.fromJson(p['anchor'] as Map),
                        ]),
                    ],
                  ),
                ),
          ],
        ),
      ),
    ),
  );
  Widget _previewDeskFile(String task, Map op) {
    final path = '$deskPath/drafts/$task/material/${Uri.encodeComponent(op['id'])}';
    final ext = file_path.extension(op['path'] as String).toLowerCase();
    final url = widget.api.uri(path, {'token': widget.api.token}).toString();
    if (const {'.pdf', '.markdown', '.md', '.html', '.svg'}.contains(ext)) {
      return FutureBuilder(
        future: widget.api.get(path),
        builder: (_, s) {
          if (s.hasError) return Text(errorText(s.error!));
          final value = s.data as Map?;
          if (value == null) return const LinearProgressIndicator();
          if (value['png'] is String) {
            return Image.memory(base64Decode(value['png'] as String), height: 240);
          }
          if (ext == '.html' || ext == '.svg') return SelectableText('${value['text'] ?? ''}');
          return CoursiveMarkdown('${value['text'] ?? ''}', allowRemoteImages: false);
        },
      );
    }
    if (const {'.jpg', '.jpeg', '.gif', '.png', '.webp'}.contains(ext)) {
      return Image.network(url, height: 180, cacheWidth: 640, errorBuilder: (_, e, _) => Text(errorText(e)));
    }
    return SizedBox(
      height: 220,
      child: CanvasLocalVideo(
        url: url,
        initialMs: 0,
        prepare: () async => true,
        linked: () async => null,
        rate: null,
        onRate: (_) {},
        focused: false,
        onReady: () {},
        api: widget.api,
        title: op['title'],
        onPosition: (_) {},
      ),
    );
  }
}

class CanvasDeskLecturePreview extends StatefulWidget {
  const CanvasDeskLecturePreview({super.key, required this.api, required this.lecture, required this.open});
  final Api api;
  final String lecture;
  final VoidCallback open;
  @override
  State<CanvasDeskLecturePreview> createState() => _DeskLecturePreviewState();
}

class _DeskLecturePreviewState extends State<CanvasDeskLecturePreview> {
  late Future<dynamic> detail;
  StreamSubscription<Map<String, dynamic>>? events;
  void refresh() {
    detail = widget.api.get('/api/lectures/${Uri.encodeComponent(widget.lecture)}');
  }

  @override
  void initState() {
    super.initState();
    refresh();
    events = widget.api.sse('/api/events').where((e) => e['type'] == 'lecture_changed').listen((_) {
      if (mounted) setState(refresh);
    }, onError: (_) {});
  }

  @override
  void didUpdateWidget(CanvasDeskLecturePreview old) {
    super.didUpdateWidget(old);
    if (old.lecture != widget.lecture || old.api != widget.api) refresh();
  }

  @override
  void dispose() {
    events?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: detail,
    builder: (_, s) {
      if (s.hasError) return Text(errorText(s.error!));
      if (s.data == null) return const LinearProgressIndicator();
      final data = s.data as Map;
      final lecture = Lecture(Map<String, dynamic>.from(data['lecture'] as Map? ?? {}));
      final local = ((data['assets'] as List?) ?? []).whereType<Map>().any((a) => a['kind'] == 'video');
      final online = !lecture.courseId.startsWith('local-') && lecture.hasPlayback;
      final available = _hasDeskRecording(data);
      return Center(
        child: Wrap(
          alignment: WrapAlignment.center,
          children: [
            TextButton.icon(
              icon: Icon(available ? Icons.play_circle : Icons.videocam_off_outlined),
              label: Text(available ? l10n.bridgeRecordingOpen : l10n.recordingUnavailable),
              onPressed: available ? widget.open : null,
            ),
            if (online && !local)
              TextButton.icon(
                icon: const Icon(Icons.download_outlined),
                label: Text(l10n.recordingDownloadOffline),
                onPressed: () =>
                    showDownloadSheet(context, [widget.lecture], title: lecture.title, kinds: ['video']),
              ),
          ],
        ),
      );
    },
  );
}
