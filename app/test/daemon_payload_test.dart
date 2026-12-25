import 'package:coursive/core/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unexpected source fields leave valid sign-in entries intact', () {
    final plugin = SourcePlugin({
      'sources': [
        0,
        {
          'id': 'fixture',
          'fields': [
            false,
            {'key': 'login'},
          ],
          'auth': {'state': 'needs_input', 'account': true},
          'capabilities': 'unexpected',
        },
      ],
      'hosts': {},
    });
    final source = plugin.sources.single;
    expect(plugin.hosts, isEmpty);
    expect(source.id, 'fixture');
    expect(source.account, isEmpty);
    expect(source.fields.single.key, 'login');
    expect(source.state, 'needs_input');
    expect(source.capabilities, isEmpty);
    expect(Source({'auth': []}).signedIn, isFalse);
  });

  test(
    'partial lecture metadata preserves playable streams and usable rows',
    () {
      final media = LectureMedia({
        'streams': [
          null,
          {'url': '/fixture'},
        ],
        'headers': false,
        'courseware': [
          {'name': 'a'},
          'unexpected',
        ],
      });
      expect(media.streams.single.url, '/fixture');
      expect(media.headers, isEmpty);
      expect(media.courseware.single['name'], 'a');
      expect(
        CoursewareFile({'parse': false, 'bytes': double.infinity}).bytes,
        0,
      );
      expect(CoursewareFile({'parse': false}).parsed, isFalse);
      expect(
        Course({
          'teachers': [
            {'realname': 'A'},
            false,
          ],
        }).teachers,
        ['A'],
      );
      expect(Lecture({'assets': false}).assets, isEmpty);
    },
  );
}
