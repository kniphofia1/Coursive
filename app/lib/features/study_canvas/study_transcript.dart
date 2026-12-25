import 'dart:collection';
import 'dart:convert' show utf8;


import '../plugins/selection_context.dart';


class StudyCue {
  const StudyCue(this.start, this.end, this.text);
  final int start, end;
  final String text;

  Map<String, dynamic> json() => {
    'start_ms': start,
    'end_ms': end,
    'text': text,
  };

  SelectionContext? selection(
    String cardId,
    String mediaRef,
    int from,
    int to,
  ) {
    if (from < 0 || to <= from || to > text.length) return null;
    return SelectionContext.parse({
      'kind': 'subtitle',
      'media_ref': mediaRef,
      'card_id': cardId,
      'start_ms': start,
      'end_ms': end,
      'quote': text.substring(from, to),
      'sentence': text,
    });
  }

  bool matches(Map data) =>
      data['start_ms'] == start &&
      data['end_ms'] == end &&
      data['sentence'] == text &&
      data['quote'] is String &&
      text.contains(data['quote']);
}

class StudyTranscript {
  StudyTranscript._(this.provider, this.ref, this.cues, this.digest);
  final String provider, ref;
  final String? digest;
  final List<StudyCue> cues;
  static final _id = RegExp(r'^[A-Za-z0-9_.:-]{1,256}$');
  static final _source = RegExp(r'^[a-z][a-z0-9-]{1,31}/[a-z][a-z0-9-]{1,31}$');

  static StudyTranscript? recording(String? lecture, List<StudyCue> cues) {
    if (lecture == null ||
        !_id.hasMatch(lecture) ||
        cues.isEmpty ||
        cues.length > 10000) {
      return null;
    }
    var bytes = 0, previous = 0;
    for (final cue in cues) {
      if (cue.start < previous ||
          cue.end <= cue.start ||
          cue.end > 604800000 ||
          cue.text.length > 8192 ||
          cue.text.trim().isEmpty) {
        return null;
      }
      // Match pluginfabric.Transcript.Valid, including a separator per cue.
      bytes += utf8.encode(cue.text).length + 1;
      if (bytes > 780000) return null;
      previous = cue.start;
    }
    return StudyTranscript._('', lecture, List.unmodifiable(cues), null);
  }

  static StudyTranscript? read(dynamic raw) {
    if (raw is! Map) return null;
    final provider = raw['provider'], ref = raw['media_ref'];
    final digest = raw['video_sha256'], entries = raw['cues'];
    if (provider is! String ||
        ref is! String ||
        entries is! List ||
        entries.length > 10000 ||
        provider.isNotEmpty && !_source.hasMatch(provider) ||
        digest != null &&
            (provider.isEmpty ||
                digest is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest))) {
      return null;
    }
    final cues = <StudyCue>[];
    for (final entry in entries) {
      if (entry is! Map) return null;
      final start = entry['start_ms'],
          end = entry['end_ms'],
          text = entry['text'];
      if (start is! int || end is! int || text is! String) return null;
      cues.add(StudyCue(start, end, text));
    }
    final data = recording(ref, cues);
    if (data == null) return null;
    return StudyTranscript._(provider, data.ref, data.cues, digest);
  }

  Map<String, String> get media => {
    'provider': provider,
    'media_ref': ref,
    'video_sha256': ?digest,
  };
  Map<String, dynamic> json() => {
    ...media,
    'cues': [for (final cue in cues) cue.json()],
  };
  StudyCue? find(Map data) => data['media_ref'] == ref
      ? cues.where((c) => c.matches(data)).firstOrNull
      : null;
}
