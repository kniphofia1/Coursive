import '../../l10n/l10n.dart';

// Practice quizzes (docs/specs/0002-tutor-quiz-cards.md).

int _int(Object? v) => (v as num?)?.toInt() ?? 0;

class QuizOption {
  QuizOption(Map j)
    : text = '${j['text'] ?? ''}',
      rationale = '${j['rationale'] ?? ''}';
  final String text, rationale;
}

class QuizQuestion {
  QuizQuestion(Map j)
    : kind = j['kind'] as String? ?? 'single_choice',
      referencePoints = (j['reference_points'] as List? ?? const [])
          .cast<String>(),
      stem = '${j['stem'] ?? ''}',
      options = [
        for (final o in (j['options'] as List? ?? const []))
          QuizOption(o as Map),
      ],
      answer = _int(j['answer']),
      hint = '${j['hint'] ?? ''}',
      topic = '${j['topic'] ?? ''}',
      ref = '${j['ref'] ?? ''}';
  final String kind, stem, hint, topic, ref;
  final List<String> referencePoints;
  final List<QuizOption> options;
  final int answer;
}

class QuizScore {
  QuizScore(Map j)
    : correct = _int(j['correct']),
      total = _int(j['total']),
      answers = (j['answers'] as List?)?.map(_int).toList();
  final int correct, total;
  final List<int>? answers;
  String get label => '$correct/$total';
}

class Quiz {
  Quiz(Map<String, dynamic> j)
    : id = '${j['id'] ?? ''}',
      title = '${j['title'] ?? ''}',
      lectureId = '${j['lecture_id'] ?? ''}',
      lectureTitle = '${j['lecture_title'] ?? ''}',
      difficulty = '${j['difficulty'] ?? 'medium'}',
      source = '${j['source'] ?? ''}',
      count = _int(j['count']),
      attempts = _int(j['attempts']),
      questions = [
        for (final q in (j['questions'] as List? ?? const []))
          QuizQuestion(q as Map),
      ],
      best = j['best'] is Map ? QuizScore(j['best'] as Map) : null,
      last = j['last'] is Map ? QuizScore(j['last'] as Map) : null;
  final String id, title, lectureId, lectureTitle, difficulty, source;
  final int count, attempts;
  final List<QuizQuestion> questions;
  final QuizScore? best, last;

  String get meta => [
    if (lectureTitle.isNotEmpty) lectureTitle,
    l10n.quizCount(count),
    difficultyLabel(difficulty),
  ].join(' · ');
}

String difficultyLabel(String d) => switch (d) {
  'easy' => l10n.quizEasy,
  'hard' => l10n.quizHard,
  _ => l10n.quizMedium,
};
