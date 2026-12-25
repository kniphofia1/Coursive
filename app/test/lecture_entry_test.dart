import 'dart:async';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/features/home/home_continue.dart';
import 'package:coursive/features/home/home_layout.dart';
import 'package:coursive/features/materials/unified_search.dart';
import 'package:coursive/features/player/player_page.dart';
import 'package:coursive/features/player/player_view.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/shell_fixture.dart' as shell;

class _Playing implements PlayerHandle {
  @override
  String get lectureId => 'lesson';
  @override
  int positionMs = 42000;
  @override
  void seekTo(int ms) => positionMs = ms;
}

const _lecture = {
  'id': 'lesson',
  'title': 'Current lesson',
  'canvasId': 'lesson-board',
  'spaceId': 'lesson-space',
};

void _recording(shell.ShellFixtureApi api) {
  api.responses.addAll({
    '/api/lectures/lesson': {
      'lecture': _lecture,
      'playback': {'position_ms': 42000},
    },
    '/api/lectures/lesson/media': {
      'transcript_only': true,
      'streams': [],
      'duration': 600,
    },
    for (final path in ['slides', 'transcript', 'courseware'])
      '/api/lectures/lesson/$path': [],
  });
}

Future<BuildContext> _search(WidgetTester t) async {
  final (api, _) = await shell.pump(
    t,
    Builder(
      builder: (context) =>
          UnifiedResults(api: context.read<AppState>().api, query: 'passage'),
    ),
    searchHits: [
      for (final ms in [12950, 0, -1800])
        {
          'kind': 'transcript',
          'lecture_id': 'lesson',
          'title': 'Passage $ms',
          'start_ms': ms,
        },
    ],
  );
  _recording(api);
  await t.pump(const Duration(milliseconds: 200));
  await t.pumpAndSettle();
  return t.element(find.byType(UnifiedResults));
}

Future<shell.ShellFixtureApi> _continueLesson(
  WidgetTester t, {
  required bool canvas,
}) async {
  final (api, _) = await shell.pump(
    t,
    Builder(
      builder: (context) {
        final api = context.read<AppState>().api as shell.ShellFixtureApi;
        api.responses.putIfAbsent('/api/recent', () => [_lecture]);
        return const HomeContinueTile(form: TileForm.small);
      },
    ),
  );
  _recording(api);
  await t.pumpAndSettle();
  final context = t.element(find.byType(HomeContinueTile));
  context.read<UiPrefs>().lectureCanvas = canvas;
  await t.tap(find.text('Current lesson'));
  await t.pumpAndSettle();
  return api;
}

void main() {
  for (final canvas in [true, false]) {
    testWidgets('continue respects lectureCanvas=$canvas and resumes', (
      t,
    ) async {
      await _continueLesson(t, canvas: canvas);
      final page = t.widget<PlayerPage>(find.byType(PlayerPage));
      expect(page.lectureId, 'lesson');
      expect(page.startMs, isNull);
      expect(page.startInCanvas, canvas);
      if (!canvas) {
        final view = t.widget<PlayerView>(find.byType(PlayerView));
        expect(view.ctl.positionMs, 42000);
      }
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    });
  }

  testWidgets('a delayed or failed save never overtakes the last position', (
    t,
  ) async {
    final api = await _continueLesson(t, canvas: false);
    final ctl = t.widget<PlayerView>(find.byType(PlayerView)).ctl;
    const path = '/api/lectures/lesson/playback';
    final first = Completer<Map>();
    api.responses[path] = first.future;
    final initial = ctl.save();
    ctl.position.value = const Duration(seconds: 51);
    final second = ctl.save();
    await t.pump();
    expect(api.playbackWrites, [42000]);
    final failure = Completer<Map>();
    api.responses[path] = failure.future;
    first.complete({'ok': true});
    await t.pump();
    expect(api.playbackWrites, [42000, 51000]);
    failure.completeError(StateError('offline'));
    await t.pump();
    await Future.wait([initial, second]);
    api.responses.remove(path);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(api.playbackWrites, [42000, 51000, 51000]);
  });

  for (final saving in [false, true]) {
    testWidgets(
      'returning from playback refreshes progress (already saving: $saving)',
      (t) async {
        final api = await _continueLesson(t, canvas: false);
        final save = Completer<Map>();
        api.responses['/api/lectures/lesson/playback'] = save.future;
        final player = t.widget<PlayerView>(find.byType(PlayerView)).ctl;
        final pending = saving ? player.save() : Future<void>.value();
        await t.pump();
        Navigator.of(t.element(find.byType(PlayerPage))).pop();
        await t.pumpAndSettle();
        expect(find.byType(PlayerPage), findsNothing);
        final bar = find.descendant(
          of: find.byType(HomeContinueTile),
          matching: find.byType(LinearProgressIndicator),
        );
        expect(t.widget<LinearProgressIndicator>(bar).value, 0);
        api.responses['/api/recent'] = [
          {..._lecture, 'position_ms': 42000, 'duration_s': 84},
        ];
        save.complete({'ok': true});
        await t.pump();
        await pending;
        await t.pumpAndSettle();
        expect(t.widget<LinearProgressIndicator>(bar).value, .5);
      },
    );
  }

  testWidgets('closing a second lecture restores the previous active player', (
    t,
  ) async {
    final api = await _continueLesson(t, canvas: false);
    final context = t.element(find.byType(PlayerPage));
    final hub = context.read<PlayerHub>();
    final first = hub.value!;
    api.responses['/api/lectures/second'] = {
      'lecture': {'id': 'second', 'title': 'Another lesson'},
    };
    api.responses['/api/lectures/second/media'] =
        api.responses['/api/lectures/lesson/media'];
    seekOrOpen(context, 'second', 9);
    await t.pumpAndSettle();
    expect(hub.value?.lectureId, 'second');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(hub.value, same(first));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(hub.value, isNull);
  });

  testWidgets('search opens the cited millisecond without a player', (t) async {
    await _search(t);
    await t.tap(find.text('Passage 12950'));
    await t.pumpAndSettle();
    final page = t.widget<PlayerPage>(find.byType(PlayerPage));
    expect(page.lectureId, 'lesson');
    expect(page.openCitedSource, isTrue);
    expect(page.startMs, 12950);
    expect(t.widget<PlayerView>(find.byType(PlayerView)).ctl.positionMs, 12950);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets('search seeks the active player and legacy links use seconds', (
    t,
  ) async {
    final context = await _search(t);
    final player = _Playing();
    context.read<PlayerHub>().value = player;
    for (final ms in [12950, 0, -1800]) {
      player.positionMs = 42000;
      await t.tap(find.text('Passage $ms'));
      expect(player.positionMs, ms < 0 ? 0 : ms);
    }
    seekOrOpen(context, 'lesson', 13);
    expect(player.positionMs, 13000);
    await t.pumpAndSettle();
    expect(find.byType(PlayerPage), findsNothing);
  });
}
