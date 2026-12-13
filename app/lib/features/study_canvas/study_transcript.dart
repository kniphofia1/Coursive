part of 'study_document.dart';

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
        cues.any(
          (c) =>
              c.start < 0 ||
              c.end <= c.start ||
              c.end > 604800000 ||
              c.text.trim().isEmpty ||
              c.text.length > 8192,
        )) {
      return null;
    }
    for (int i = 1; i < cues.length; i++) {
      if (cues[i].start < cues[i - 1].start) return null;
    }
    return StudyTranscript._('', lecture, List.unmodifiable(cues), null);
  }

  static StudyTranscript? read(dynamic raw) {
    if (raw == null) return null;
    if (raw is! Map ||
        raw['provider'] is! String ||
        raw['media_ref'] is! String ||
        raw['cues'] is! List ||
        (raw['cues'] as List).length > 10000) {
      throw FormatException(l10n.studySelectionChanged);
    }
    final provider = raw['provider'] as String, digest = raw['video_sha256'];
    final data = recording(raw['media_ref'], [
      for (final cue in raw['cues'])
        StudyCue(cue['start_ms'], cue['end_ms'], cue['text']),
    ]);
    if (data == null ||
        provider.isNotEmpty && !_source.hasMatch(provider) ||
        digest != null &&
            (provider.isEmpty ||
                digest is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(digest))) {
      throw FormatException(l10n.studySelectionChanged);
    }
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
