import '../../core/markdown_time.dart';
import '../../core/study_reference.dart';
import 'study_document.dart';

class LectureMatch {
  const LectureMatch(this.lectureId, [this.candidates = const []]);
  final String? lectureId;
  final List<String> candidates;
  bool get ambiguous => candidates.length > 1;
  factory LectureMatch.from(Set<String> ids) => ids.length == 1
      ? LectureMatch(ids.single)
      : LectureMatch(null, ids.toList());
}

/// A snapshot of visible cards and one-hop edges for one document revision.
class DocumentLectureLinks {
  DocumentLectureLinks(
    StudyDocument document,
    this.lesson, {
    this.verified = const {},
  }) {
    for (final card in document.cards) {
      if (!card.onCanvas || !document.visible(card.layer)) continue;
      cards[card.id] = card;
      final id = recordingId(card);
      if (id.isNotEmpty) recordings.putIfAbsent(id, () => []).add(card);
    }
    for (final edge in document.connections) {
      if (!cards.containsKey(edge.from) || !cards.containsKey(edge.to)) {
        continue;
      }
      (neighbors[edge.from] ??= {}).add(edge.to);
      (neighbors[edge.to] ??= {}).add(edge.from);
    }
  }

  final String lesson;
  final Map<String, String> verified;
  static bool receipt(StudyAnchor a) =>
      a.kind == 'video' && a.documentId.startsWith('desk-source/');
  static String receiptKey(StudyAnchor a) =>
      '${a.documentId}/${a.id}/${a.fingerprint}';
  static bool covers(StudyAnchor a, int ms) =>
      (a.kind == 'video' ||
          a.kind == 'transcript' ||
          a.timeStartMs > 0 ||
          a.timeEndMs > 0) &&
      ms >= a.timeStartMs &&
      (ms == a.timeStartMs || ms <= a.timeEndMs);
  final cards = <String, StudyCard>{};
  final recordings = <String, List<StudyCard>>{};
  final neighbors = <String, Set<String>>{};
  final _starts = <StudyCard, Map<String, List<int>>>{};

  final _stamps = <StudyCard, List<MarkdownTime>>{};
  final _related = <String, List<StudyCard>>{};

  List<MarkdownTime> _references(StudyCard card) =>
      _stamps.putIfAbsent(card, () {
        final refs = <MarkdownTime>[];
        for (final text
            in card.blocks.isNotEmpty ? card.blocks.map((b) => b.text) : [card.text]) {
          final header = card.blocks.isNotEmpty ? 0 : coursiveMarkdownBodyStart(text);
          prepareMarkdown(
            text.substring(header),
            onTime: (stamp) {
              refs.add((
                offset: header + stamp.offset,
                raw: stamp.raw,
                label: stamp.label,
                ref: stamp.ref,
              ));
              return null;
            },
          );
        }
        return refs;
      });

  String recordingId(StudyCard c) => switch (c.type) {
    'lecture' => lesson,
    'video'
        when c.generation == 'desk-lecture' && c.documentId.trim().isNotEmpty =>
      c.documentId.trim(),
    'video' => c.sourceLectureId.trim(),
    _ => '',
  };

  String _sourceLecture(StudyAnchor a) =>
      receipt(a) ? verified[receiptKey(a)] ?? '' : a.sourceLectureId;

  LectureMatch resolve(StudyCard card, [TimeRef? stamp, int? offset]) {
    if (stamp != null && stamp.lectureId.isNotEmpty) {
      return LectureMatch(stamp.lectureId);
    }
    final provenance = <String>{};
    if (stamp != null) {
      // A verified literal quote identifies its entire passage, including
      // timestamps outside the anchor's video interval. Use the time window
      // for provenance only when no exact passage owns this timestamp.
      final exact = <String>{
        for (final a in card.sources)
          if (offset != null &&
              _sourceLecture(a).isNotEmpty &&
              a.objectId == card.id &&
              a.start >= 0 &&
              a.start <= offset &&
              offset < a.end &&
              a.end <= card.text.length &&
              a.quote.isNotEmpty &&
              card.text.substring(a.start, a.end) == a.quote)
            _sourceLecture(a),
      };
      if (exact.isNotEmpty) return LectureMatch.from(exact);
      final ms = stamp.startMs ?? stamp.seconds * 1000;
      for (final a in card.sources) {
        if (!covers(a, ms)) continue;
        var id = _sourceLecture(a);
        if (id.isEmpty && !receipt(a) && cards[a.objectId] != null) {
          id = recordingId(cards[a.objectId]!);
        }
        if (id.isNotEmpty) provenance.add(id);
      }
    }
    if (provenance.isNotEmpty) return LectureMatch.from(provenance);
    if (card.sourceLectureId.trim().isNotEmpty) {
      return LectureMatch(card.sourceLectureId.trim());
    }
    if (lesson.isNotEmpty) return LectureMatch(lesson);
    final direct = <String>{};
    var touchesDocument = false;
    for (final other in neighbors[card.id] ?? const <String>{}) {
      final peer = cards[other]!;
      final id = recordingId(peer);
      if (id.isNotEmpty) direct.add(id);
      touchesDocument |= peer.markdownReader || peer.blocks.isNotEmpty;
    }
    if (direct.isNotEmpty) return LectureMatch.from(direct);
    if (recordings.length == 1 &&
        !touchesDocument &&
        _references(card).every(
          (r) =>
              r.ref.lectureId.isEmpty ||
              r.ref.lectureId == recordings.keys.single,
        ) &&
        card.sources.every((a) {
          final id = _sourceLecture(a);
          return id.isEmpty || id == recordings.keys.single;
        })) {
      return LectureMatch(recordings.keys.single);
    }
    return LectureMatch(
      null,
      recordings.length > 1 ? recordings.keys.toList() : const [],
    );
  }

  Map<String, List<int>> _times(StudyCard card) =>
      _starts.putIfAbsent(card, () {
        final byLecture = <String, List<int>>{};
        for (final stamp in _references(card)) {
          final id = resolve(
            card,
            stamp.ref,
            card.blocks.isNotEmpty ? null : stamp.offset,
          ).lectureId;
          if (id != null) (byLecture[id] ??= []).add(stamp.ref.seconds);
        }
        for (final list in byLecture.values) {
          list.sort();
        }
        return byLecture;
      });

  /// Exclusive end of a point timestamp. Ranges include their last second.
  int endExclusive(StudyCard card, TimeRef ref, String id) {
    if (ref.endMs != null) return ref.endMs! ~/ 1000 + 1;
    final starts = _times(card)[id] ?? const [];
    var lo = 0, hi = starts.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (starts[mid] <= ref.seconds) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final limit = ref.seconds + 60;
    return lo < starts.length && starts[lo] < limit ? starts[lo] : limit;
  }

  List<StudyCard> relatedDocuments(String lecture) => _related.putIfAbsent(
    lecture,
    () => [
      for (final card in cards.values)
        if ((card.markdownReader || card.blocks.isNotEmpty) &&
            (_references(card).isEmpty
                ? resolve(card).lectureId == lecture
                : _times(card).containsKey(lecture)))
          card,
    ],
  );
}
