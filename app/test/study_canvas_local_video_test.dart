import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/features/study_canvas/study_canvas_local_video.dart';
import 'package:coursive/theme/prefs.dart';

import 'support/study_canvas.dart';

class _FailingPlayer extends FixturePlayer {
  double _rate = 1;

  @override
  double get rate => _rate;

  @override
  set rate(double value) => _rate = value;

  @override
  Future<void> close() async {}
}

void main() {
  testWidgets('failed local video offers the linked transcript', (t) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    var transcriptRequests = 0;

    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<UiPrefs>.value(value: prefs),
          Provider<CanvasVideoPlayerBuilder>.value(
            value: ({required api, required lectureId, required prefs}) =>
                _FailingPlayer(),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: CanvasLocalVideo(
              url: 'file:///deleted/video.mp4',
              initialMs: null,
              prepare: () async => true,
              linked: () async => null,
              rate: null,
              onRate: (_) {},
              focused: false,
              onReady: () {},
              api: FixtureApi({}),
              title: 'Fixture recording',
              onUnavailable: () => transcriptRequests++,
              onPosition: (_) {},
            ),
          ),
        ),
      ),
    );

    await t.pumpAndSettle();
    expect(find.text('视频暂不可用'), findsOneWidget);
    expect(find.text('字幕'), findsOneWidget);
    await t.tap(find.text('字幕'));
    expect(transcriptRequests, 1);
  });
}
