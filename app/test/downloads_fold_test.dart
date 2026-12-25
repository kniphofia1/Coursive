import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/downloads/local_downloads.dart';
import 'package:coursive/widgets/fold_chevron.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _LocalApi extends Api {
  _LocalApi() : super('', '');

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async => [
    if (path == '/api/local')
      for (final c in ['A', 'B', 'C'])
        for (final n in [1, 2])
          {
            'lecture_id': '$c$n',
            'course_id': c,
            'course_title': 'Course $c',
            'lecture': 'Lecture $c$n',
            'kind': 'video',
            'bytes': 1 << 20,
            'files': 1,
          },
  ];
}

class _App extends AppState {
  _App() : super(DaemonService());
  final client = _LocalApi();
  @override
  Api get api => client;
}

void main() {
  testWidgets('each course on disk folds and unfolds its lectures', (t) async {
    t.view.physicalSize = const Size(1000, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: _App(),
        child: const MaterialApp(
          home: Scaffold(
            body: DownloadLocalView(
              header: SliverToBoxAdapter(),
              pad: 16,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    // Three courses start folded so the list reads as an overview.
    expect(find.text('Course A'), findsOneWidget);
    expect(find.text('Lecture A1'), findsNothing);
    expect(
      t.widgetList<FoldChevron>(find.byType(FoldChevron)).map((c) => c.open),
      [false, false, false],
    );
    await t.tap(find.byKey(const ValueKey('downloads-course-A')));
    await t.pumpAndSettle();
    expect(find.text('Lecture A1'), findsOneWidget);
    expect(find.text('Lecture B1'), findsNothing);
    await t.tap(find.byKey(const ValueKey('downloads-course-A')));
    await t.pumpAndSettle();
    expect(find.text('Lecture A1'), findsNothing);
  });
}
