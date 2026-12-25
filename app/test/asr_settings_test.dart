import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/settings/asr_model_mark.dart';
import 'package:coursive/features/settings/asr_settings.dart';
import 'package:provider/provider.dart';

Map<String, dynamic> channel(String id, String name, {String? model}) => {
  'id': id,
  'name': name,
  'note': '$name 说明',
  'local': model != null,
  'model': ?model,
  'enabled': true,
  'state': 'ready',
  'busy': 0,
  'slots': 1,
  'used_secs': 0,
  'quota_secs': model != null ? 0 : 21600,
  'ok': 0,
  'fail': 0,
};

class _Api extends Api {
  _Api(this.channels) : super('http://localhost', 'test');
  final List<Map<String, dynamic>> channels;
  List<Map<String, dynamic>> events = [];
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async => {'channels': channels, 'events': events};
}

class _App extends AppState {
  _App(this._api) : super(DaemonService());
  final Api _api;
  @override
  Api get api => _api;
}

Future<void> _open(WidgetTester tester, List<Map<String, dynamic>> channels, {_Api? api}) async {
  tester.view.physicalSize = const Size(900, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppState>.value(
      value: _App(api ?? _Api(channels)),
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: AsrSettings(server: {}, put: (_, _) async {}),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the local channel wears its model maker\'s mark, not a 本', (tester) async {
    await _open(tester, [channel('local', '本地 · Qwen3-ASR 0.6B', model: 'qwen3-asr-0.6b'), channel('bcut', '必剪')]);
    final marks = tester.widgetList<AsrMarkImage>(find.byType(AsrMarkImage)).map((m) => m.mark.asset);
    expect(marks, everyElement('assets/providers/qwen-color.svg'));
    expect(marks, hasLength(2), reason: 'the 本地识别 card and the channel badge');
    expect(find.text('本'), findsNothing);
    expect(find.image(const AssetImage('assets/brands/bcut.png')), findsOneWidget);
    // Strategy chips stay one line: the model name lives in the tooltip.
    expect(find.widgetWithText(ChoiceChip, '优先本地'), findsOneWidget);
    expect(find.byTooltip('本地 · Qwen3-ASR 0.6B'), findsOneWidget);
  });

  testWidgets('an unknown local model falls back to its own initial', (tester) async {
    await _open(tester, [channel('local', '本地 · Zeta', model: 'zeta')]);
    expect(find.byType(AsrMarkImage), findsNothing);
    expect(find.text('Z'), findsOneWidget);
    expect(find.text('本'), findsNothing);
  });

  testWidgets('a poll with unchanged status leaves the group alone', (tester) async {
    final api = _Api([channel('local', '本地 · Qwen3-ASR 0.6B', model: 'qwen3-asr-0.6b')]);
    await _open(tester, api.channels, api: api);
    var rebuilds = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is AsrSettings) rebuilds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(rebuilds, 0, reason: 'the same channels and events rebuilt the group');

    api.events = [
      {'at': 1, 'channel': 'local', 'chunk': 1, 'ok': true, 'secs': 60, 'took': 2},
    ];
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(rebuilds, 1);
    expect(find.byIcon(Icons.history_rounded), findsOneWidget, reason: 'the recent events log');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('recent recognition events render as a folded log', (tester) async {
    final api = _Api([channel('local', '本地 · Qwen3-ASR 0.6B', model: 'qwen3-asr-0.6b'), channel('bcut', '必剪')])
      ..events = [
        {'at': 1797400000, 'channel': '必剪', 'chunk': '2/5', 'secs': 1200.0, 'took': 31.4, 'ok': true},
        {'at': 1797400100, 'channel': '剪映', 'chunk': '3/5', 'secs': 1200.0, 'took': 2.0, 'ok': false, 'error': 'HTTP 429 too many requests'},
      ];
    await _open(tester, api.channels, api: api);
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.history_rounded), findsOneWidget);
    await tester.tap(find.byIcon(Icons.history_rounded));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('HTTP 429 too many requests'), findsOneWidget);
  });

  testWidgets('the event log survives returning to a scrolled settings pane', (tester) async {
    final api = _Api([channel('bcut', '必剪')])
      ..events = [
        {'at': 1797400000, 'channel': '必剪', 'chunk': '1/3', 'secs': 1200, 'took': 12.5, 'ok': true},
      ];
    final shown = ValueNotifier(true);
    tester.view.physicalSize = const Size(900, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppState>.value(
        value: _App(api),
        child: MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: shown,
              // Like the settings pane: a scroll view keyed per category.
              builder: (_, on, _) => on
                  ? ListView(
                      key: const PageStorageKey('settings-transfer'),
                      children: [AsrSettings(server: {}, put: (_, _) async {}), const SizedBox(height: 1200)],
                    )
                  : const SizedBox(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    shown.value = false;
    await tester.pumpAndSettle();
    shown.value = true;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
  });
}
