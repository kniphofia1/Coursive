import 'package:coursive/core/deep_links.dart';
import 'package:coursive/core/reference_navigation.dart';
import 'package:coursive/core/shell_navigation.dart';
import 'package:coursive/core/study_reference.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  test('study references distinguish a time from a lecture destination', () {
    final examples = {
      'coursive://lecture/L': isA<LectureRef>(),
      'coursive-app://lecture/L?t=bad': isA<LectureRef>(),
      'coursive://lecture/L?t=': isA<LectureRef>(),
      'coursive://lecture/L?t=99999999999999999999': isA<LectureRef>(),
      'coursive://seek?t=bad': isNull,
      'coursive://seek?t=0': isA<TimeRef>()
          .having((r) => r.lectureId, 'lecture', '')
          .having((r) => r.seconds, 'seconds', 0),
      'coursive-app://lecture/L?t=-1': isA<TimeRef>()
          .having((r) => r.lectureId, 'lecture', 'L')
          .having((r) => r.seconds, 'seconds', -1),
      'coursive://lecture?t=50': isNull,
      'https://example.com/lecture/L?t=50': isNull,
    };
    for (final MapEntry(key: url, value: expected) in examples.entries) {
      expect(CoursiveRef.parse(url), expected, reason: url);
    }
  });

  test('study references preserve excerpt units and encoded canvas IDs', () {
    final excerpt = CoursiveRef.parse(
      'coursive://lecture/L?t=2&start_ms=2345&end_ms=2550&v=1&q=50%25%2B+CPU',
    ) as TimeRef;
    expect((excerpt.seconds, excerpt.startMs, excerpt.endMs), (2, 2345, 2550));
    expect(excerpt.quote, '50%+ CPU');
    final unverified =
        CoursiveRef.parse('coursive://seek?t=2&q=legacy') as TimeRef;
    expect(unverified.quote, isNull);

    final ink = CoursiveRef.parse(
      'coursive-app://notebook/%E7%AC%94%E8%AE%B0/card%201?ink=1',
    ) as CanvasRef;
    expect(
      (ink.canvasId, ink.targetId, ink.notebook),
      ('笔记', 'ink/card 1', true),
    );
    expect(CoursiveRef.fromUri(ink.external), isA<CanvasRef>());
    expect((CoursiveRef.parse('coursive-app://canvas/L/a%2Fb') as CanvasRef).cardId, 'a/b');
  });

  testWidgets('system links queue and dispatch with their playback policy', (
    t,
  ) async {
    const links = MethodChannel('coursive/links');
    const window = MethodChannel('window_manager');
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      links,
      (_) async => [
        'coursive-app://lecture/L?t=0&v=1&q=excerpt',
        'coursive-app://seek?t=12',
        'coursive-app://file/other.md',
        'coursive-app://notebook/desk/card?ink=1',
        'coursive-app://note/reading',
        'coursive://lecture/L?t=30',
        'coursive://canvas/desk/card%201?page=6&t=90',
        'coursive://canvas/desk/line?ink=1',
        'coursive://file/private.md',
        'coursive://user@canvas/desk/card',
        'coursive://canvas:1234/desk/card',
        'https://canvas/desk/card',
      ],
    );
    messenger.setMockMethodCallHandler(
      window,
      (call) async => call.method == 'isMinimized' ? false : null,
    );
    addTearDown(() {
      links.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(links, null);
      messenger.setMockMethodCallHandler(window, null);
    });
    final opened = <CoursiveRef>[];
    void open(
      BuildContext context,
      CoursiveRef ref, {
      String lectureId = '',
      ValueChanged<TimeRef>? onSeek,
      void Function(String, int)? onPlay,
    }) {
      expect(Navigator.of(context), rootNavigatorKey.currentState);
      opened.add(ref);
    }

    await DeepLinks.start();
    await t.pumpWidget(
      MaterialApp(
        navigatorKey: rootNavigatorKey,
        builder: (_, child) =>
            Provider<OpenReference>.value(value: open, child: child!),
        home: const SizedBox(),
      ),
    );
    expect(opened, isEmpty);
    DeepLinks.ready();
    await t.pump();
    expect(opened, hasLength(6));
    final time = opened[0] as TimeRef;
    expect((time.lectureId, time.seconds, time.quote), ('L', 0, null));
    expect((opened[1] as LibraryRef).uri.pathSegments.single, 'other.md');
    expect((opened[2] as CanvasRef).targetId, 'ink/card');
    expect((opened[3] as NoteRef).noteId, 'reading');
    final copied = opened[4] as CanvasRef;
    expect((copied.canvasId, copied.targetId, copied.page, copied.seconds),
        ('desk', 'card 1', 6, 90));
    expect((opened[5] as CanvasRef).targetId, 'ink/line');
  });
}
