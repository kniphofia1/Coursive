import 'package:coursive/core/home_snapshot.dart';
import 'package:coursive/core/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('startup cache whitelists display values and isolates library and environment', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    HomeSnapshot open([String environment = 'test']) =>
        HomeSnapshot(prefs, environment: environment);
    final cache = open()..activate('a');
    await cache.save(
      packs: [
        Course({
          'id': '1',
          'title': 'Physics',
          'url': 'SECRET',
          'pinned': true,
        }),
      ],
      rows: [
        {
          'id': 'c1',
          'title': 'Notes',
          'pinned': true,
          'token': 'SECRET',
          'paths': ['SECRET'],
        },
      ],
      tab: 'materials',
    );
    expect(prefs.getString('dashboard.library.a'), isNot(contains('SECRET')));
    expect(open().courses.single.pinned, isTrue);
    expect(open().page, 'materials');
    expect(open().canvases.single['title'], 'Notes');
    expect(open('another').valid, isFalse);
    cache.activate('b');
    expect(cache.courses, isEmpty);
    expect(cache.canvases, isEmpty);
    await cache.save(
      rows: [
        {'id': '2', 'title': 'Other'},
      ],
    );
    expect(open().canvases.single['title'], 'Other');
    for (final invalid in [
      '{',
      '{"version":99}',
      '{"library":"b","version":1,"page":"home","courses":[],"canvases":[{"id":"x","title":1}]}',
      prefs.getString('dashboard.library.a')!,
    ]) {
      await prefs.setString('dashboard.library.b', invalid);
      expect(open().valid, isFalse);
      expect(open().canvases, isEmpty);
    }
  });
}
