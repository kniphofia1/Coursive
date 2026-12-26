import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/study_canvas/drawer_topics.dart';
import 'package:coursive/features/study_canvas/study_content.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('typed addresses survive both schemes, region bounds and passage edits', () {
    for (final data in [
      {
        'kind': 'image',
        'region': [.1, .2, .3, .4],
      },
      {
        'kind': 'pdf',
        'page': 6,
        'region': [.1, .2, .3, .4],
      },
      {'kind': 'media', 'from_ms': 43, 'to_ms': 1720},
      {
        'kind': 'ink',
        'stroke_ids': ['s', 't'],
      },
      {'kind': 'text', 'start': 1, 'end': 3, 'quote': '🌱'},
    ]) {
      final p = Locator.read({...data, 'card': 'card', 'canvas_id': 'nb:课程'})!;
      final ref = CanvasRef.at('here', p);
      for (final scheme in ['coursive', 'coursive-app']) {
        final next = CoursiveRef.fromUri(ref.link.replace(scheme: scheme)) as CanvasRef;
        expect(next.locator!.json(), p.json());
      }
    }
    final t = Locator.read({'kind': 'text', 'card': 'b', 'quote': 'abc', 'start': 0, 'end': 3})!;
    final edge = AnchorLink('id', Locator.cardRef('a'), t, AnchorRelation.compare, 'join');
    final link = StudyConnection.fromJson(StudyConnection('id', 'a', 'b', '', anchorLink: edge).json());
    expect(link.anchorLink!.target.relocate('🌱abc')!.start, 2);
    expect(t.relocate('xabc abc'), isNull);
    expect(
      Locator.read({
        'kind': 'image',
        'card': 'a',
        'region': [0, .9, 1, .3],
      }),
      isNull,
    );
  });
  test('new selection starts a new discussion and offline archive keeps the turns', () {
    final chips = [
      {'object_id': 'a', 'quote': 'X'},
    ];
    final turns = [
      <String, dynamic>{
        'id': 'a',
        'topicId': 'a',
        'chips': chips,
        'state': 'done',
        'question': 'why?',
        'answer': 'one',
      },
    ];
    expect(topicFor(turns, [], null, 'again', 'b'), 'a');
    expect(
      topicFor(
        turns,
        [
          {'object_id': 'a', 'quote': 'Y'},
        ],
        null,
        'why',
        'b',
      ),
      'b',
    );
    expect(topicFor(turns, [], null, '换个话题', 'b'), 'b');
    turns.add({'id': 'b', 'topicId': 'a', 'state': 'done', 'question': 'and?', 'answer': 'two'});
    expect(topicTurns(turns), hasLength(2));
    expect(archiveMarkdown(turns), contains('one\n\n</details>'));
  });
}
