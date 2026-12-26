import 'dart:io';
import 'dart:convert';

import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/ui_slots.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/plugins/declarative_renderer.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart';

const sentence = 'Turn the page.';
const track = {
  'provider': 'demo/source',
  'media_ref': 'video.1',
  'cues': [
    {'text': sentence, 'start_ms': 258000, 'end_ms': 260000},
  ],
};

class _Api extends fixture.FixtureApi {
  _Api() : super(sheet().json()) {
    responses['${canvasPath('fixture')}/document'] = doc;
    responses['/api/sources/links'] = [
      {'id': 'demo/source', 'title': 'Demo'},
    ];
  }
  @override
  Future<dynamic> put(String path, Object body) =>
      saveStudyCanvas('fixture', (body as Map).cast());
  Map? data;
  bool pending = false, aborted = false;
  @override
  Future<dynamic> importLink(Map data, Future<void> abort) async {
    this.data = data;
    if (pending) {
      await abort;
      aborted = true;
    }
    return {'title': 'Reading', 'transcript': track};
  }
}

class _StreamPlayer extends LecturePlayer {
  _StreamPlayer({
    required super.api,
    required super.lectureId,
    required super.prefs,
  });
  int? start;
  bool closed = false;
  @override
  Future<void> playFrom(int ms, {int? ticket}) async {
    start = ms;
    position.value = Duration(milliseconds: ms);
  }

  @override
  Future<void> close() async {
    closed = true;
    await super.close();
  }
}

class _Player extends fixture.FixturePlayer {
  Duration length = Duration.zero;
  @override
  Duration get duration => length;
  @override
  String? get error => null;
  int plays = 0;
  @override
  Future<void> playFrom(int ms, {int? ticket}) async {
    plays++;
    seekTo(ms);
    await super.playFrom(ms, ticket: ticket);
  }
}

Future<void> submit(WidgetTester t) async {
  await t.tap(find.byKey(const ValueKey('study-insert')));
  await t.pumpAndSettle();
  expect(find.text('Demo'), findsOneWidget);
  await t.tap(find.byKey(const ValueKey('study-import-link')));
  await t.pumpAndSettle();
  await t.enterText(
    find.byKey(const ValueKey('link-input')),
    'https://media.example/demo',
  );
  await t.tap(find.byKey(const ValueKey('link-submit')));
  await t.pump();
}

Map<String, dynamic> noteDocument({
  required bool blocks,
  required Object? transcript,
}) {
  final d = sheet()
    ..cards.add(
      StudyCard(
        id: 'clip',
        type: 'note',
        layer: 'main',
        rect: const Rect.fromLTWH(380, 300, 520, 380),
        blocks: [
          if (blocks) StudyBlock(type: 'paragraph', text: 'Quoted excerpt'),
        ],
      ),
    );
  final doc = d.json();
  if (transcript != null) doc['objects'].single['transcript'] = transcript;
  return doc;
}

void main() {
  testWidgets(
    'paste offers media import without sending the URL until confirmation',
    (t) async {
      final api = _Api();
      await fixture.open(t, api);
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData'
            ? {'text': 'https://media.example/demo'}
            : null,
      );
      final mod = Platform.isMacOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await t.sendKeyDownEvent(mod);
      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      await t.sendKeyUpEvent(mod);
      await t.pumpAndSettle();
      expect(
        t
            .widget<TextField>(find.byKey(const ValueKey('link-input')))
            .controller!
            .text,
        'https://media.example/demo',
      );
      expect(api.data, isNull);
      await t.tap(find.byKey(const ValueKey('link-submit')));
      await t.pumpAndSettle();
      expect(api.data?['url'], 'https://media.example/demo');
      await fixture.close(t);
    },
  );

  test(
    'the transcript budget counts UTF-8 bytes and one separator per cue',
    () {
      final cues = List.generate(
        100,
        (i) => StudyCue(i, i + 1, '字' * 2599 + 'ab'),
      );
      expect(StudyTranscript.recording('fixture', cues), isNotNull);
      final raw = {
        ...track,
        'cues': [for (final c in cues) c.json()],
      };
      expect(StudyTranscript.read(raw), isNotNull);
      (raw['cues'] as List).last['text'] += 'x';
      expect(StudyTranscript.read(raw), isNull);
      for (final bad in [
        1,
        {},
        {...track, 'video_sha256': 123},
        {
          ...track,
          'cues': [null],
        },
        {
          ...track,
          'cues': [
            {'start_ms': -1, 'end_ms': 2, 'text': 'a'},
          ],
        },
      ]) {
        expect(StudyTranscript.read(bad), isNull);
      }
    },
  );

  final recording = {...track, 'provider': '', 'media_ref': 'fixture'};
  for (final (name, blocks, raw, playable) in [
    ('blocks only', true, null, false),
    ('transcript only', false, recording, true),
    ('blocks and transcript', true, recording, true),
    (
      'blocks and a damaged transcript',
      true,
      {
        ...recording,
        'cues': [
          {'start_ms': 'bad', 'end_ms': 4, 'text': 42},
        ],
      },
      false,
    ),
  ]) {
    testWidgets('a saved canvas opens a note with $name', (t) async {
      final api = fixture.FixtureApi(
        noteDocument(blocks: blocks, transcript: raw),
      );
      final state = await fixture.open(t, api);
      final d = state.currentState!.document!;
      expect(d.cards.single.transcript != null, playable);
      expect(
        find.text('Quoted excerpt'),
        blocks ? findsOneWidget : findsNothing,
      );
      expect(find.text(sentence), playable ? findsOneWidget : findsNothing);
      expect(
        find.byKey(const ValueKey('replay/clip/258000')),
        playable ? findsOneWidget : findsNothing,
      );
      expect(
        (d.json()['objects'].single as Map).containsKey('transcript'),
        playable,
      );
      expect(t.takeException(), isNull);
      await fixture.close(t);
    });
  }

  testWidgets(
    'a long cue stops at media duration and closing never pauses the borrowed session',
    (t) async {
      final player = _Player()..length = const Duration(milliseconds: 259000);
      await fixture.open(
        t,
        fixture.FixtureApi(noteDocument(blocks: true, transcript: recording)),
        player: player,
      );
      await t.tap(find.byKey(const ValueKey('replay/clip/258000')));
      await t.pumpAndSettle();
      player.seekTo(258999);
      await t.pump();
      expect(player.pausedAfterCitation, isFalse);
      player.seekTo(259000);
      await t.pumpAndSettle();
      expect(player.pausedAfterCitation, isTrue);
      player.pausedAfterCitation = false;
      await t.tap(find.byKey(const ValueKey('replay-cue')));
      await t.pumpAndSettle();
      expect(player.plays, 2);
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(player.pausedAfterCitation, isFalse);
      player.seekTo(259000);
      await t.pumpAndSettle();
      expect(player.pausedAfterCitation, isFalse);
      await fixture.close(t);
    },
  );

  testWidgets(
    'imported replay opens the daemon stream and closes its own session',
    (t) async {
      final lecture = _Player();
      SharedPreferences.setMockInitialValues({});
      final preferences = await UiPrefs.load();
      late _StreamPlayer stream;
      final key = await fixture.open(
        t,
        _Api(),
        player: lecture,
        wrap: (app) => Provider<CanvasVideoPlayerBuilder>.value(
          value: ({required api, required lectureId, required prefs}) =>
              stream = _StreamPlayer(
                api: api,
                lectureId: lectureId,
                prefs: prefs,
              ),
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: preferences),
              ChangeNotifierProvider(create: (_) => AppState(DaemonService())),
              ChangeNotifierProvider(
                create: (c) => ScheduleStore(c.read<AppState>()),
              ),
            ],
            child: app,
          ),
        ),
      );
      await submit(t);
      await t.pumpAndSettle();
      final id = key.currentState!.document!.cards.single.id;
      await t.tap(find.byKey(ValueKey('replay/$id/258000')));
      await t.pumpAndSettle();
      final uri = Uri.parse(stream.sources.single.uri);
      expect(uri.host, '127.0.0.1');
      expect(uri.path, '/api/sources/links/stream');
      expect(uri.queryParameters, {
        'media_ref': 'video.1',
        'provider': 'demo/source',
        'token': 'fixture',
      });
      expect(stream.start, 258000);
      expect(lecture.plays, 0);
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      expect(stream.closed, isTrue);
      expect(lecture.pausedAfterCitation, isFalse);
      await fixture.close(t);
    },
  );

  testWidgets(
    'a review shortcut triggers its visible action and yields to text entry',
    (t) async {
      final calls = <String>[];
      Widget page(String face) => MaterialApp(
        home: Scaffold(
          body: DeclarativeRenderer(
            document: const {
              'schemaVersion': 1,
              'shortcuts': {'F': 'flip', '1': 'not-present'},
              'body': {
                'type': 'column',
                'children': [
                  {
                    'type': 'card',
                    'flipKey': {'ref': 'face'},
                    'children': [
                      {
                        'type': 'text',
                        'text': {'ref': 'face'},
                      },
                    ],
                  },
                  {
                    'type': 'button',
                    'shortcutId': 'flip',
                    'text': 'Reveal',
                    'action': 'reveal',
                  },
                  {'type': 'input', 'id': 'words'},
                ],
              },
            },
            state: {'face': face},
            onAction: (a, args) => calls.add(a),
          ),
        ),
      );
      await t.pumpWidget(page('front'));
      await t.pumpAndSettle();
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      await t.sendKeyEvent(LogicalKeyboardKey.digit1);
      expect(calls, ['reveal']);
      await t.pumpWidget(page('back'));
      await t.pump(const Duration(milliseconds: 50));
      expect(find.text('front'), findsOneWidget);
      expect(find.text('back'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('front'), findsNothing);
      await t.tap(find.byType(TextField));
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.keyF);
      expect(calls, ['reveal']);
    },
  );

  testWidgets(
    'notebook review tools work without a lecture and use the ink scope',
    (t) async {
      Map? data;
      final registry = UiSlotRegistry()
        ..register(
          UiSlotContribution(
            target: 'canvas.toolbar.tools',
            mode: UiSlotMode.list,
            id: 'open',
            pluginId: 'demo',
            builder: (_, args) {
              data = args;
              return const Text('Review');
            },
          ),
        );
      await fixture.open(
        t,
        _Api(),
        notebook: true,
        wrap: (app) =>
            ChangeNotifierProvider.value(value: registry, child: app),
      );
      await t.tap(find.byKey(const ValueKey('study-menu')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('study-menu-plugins')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('demo/open')));
      await t.pumpAndSettle();
      expect(find.text('Review'), findsOneWidget);
      expect(data!['lecture_id'], '');
      expect(
        data!['scope'],
        'f16d05ec6b29248d2c61adb1e9263f78e4f7bace1b955014a2d17872cfe4064d',
      );
      await fixture.close(t);
    },
  );

  test('timed word has one sentence, no address, and rejects changed cues', () {
    final timeline = StudyTranscript.read(track)!;
    final cue = timeline.cues.single;
    final data = cue.selection('card', timeline.ref, 9, 13)!.toJson();
    expect(data, {
      'kind': 'subtitle',
      'card_id': 'card',
      'quote': 'page',
      'sentence': sentence,
      'media_ref': 'video.1',
      'start_ms': 258000,
      'end_ms': 260000,
    });
    expect(timeline.find(data), cue);
    for (final wrong in [
      {'sentence': 'Other page'},
      {'media_ref': 'other'},
      {'start_ms': 258001},
      {'end_ms': 260001},
    ]) {
      expect(timeline.find({...data, ...wrong}), isNull);
    }
    expect(cue.selection('card', timeline.ref, 9, 99), isNull);
    expect(
      StudyTranscript.read({...track, 'media_ref': 'https://media.example'}),
      isNull,
    );
  });
  testWidgets(
    'paste defaults to captions and local ASR, saves one transcript and supports undo',
    (t) async {
      final api = _Api();
      final state = await fixture.open(t, api, notebook: true);
      await submit(t);
      await t.pumpAndSettle();
      expect(api.data, {
        'provider': 'demo/source',
        'url': 'https://media.example/demo',
        'allow_cloud': false,
        'cache_video': false,
      });
      final d = state.currentState!.document!;
      final card = d.cards.single;
      expect(card.transcript!.json(), track);
      expect(find.text(sentence), findsOneWidget);
      final saved = jsonEncode(d.json());
      expect(saved, isNot(contains('media.example')));
      expect(
        StudyDocument.fromJson(jsonDecode(saved)).cards.single.transcript!
            .json(),
        track,
      );
      d.undo();
      expect(d.cards, isEmpty);
      await fixture.close(t);
    },
  );
  testWidgets('cancel aborts pending transfer and ignores a late result', (
    t,
  ) async {
    final api = _Api()..pending = true;
    final state = await fixture.open(t, api, notebook: true);
    await submit(t);
    await t.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextButton),
          )
          .last,
    );
    await t.pumpAndSettle();
    expect(api.aborted, isTrue);
    expect(state.currentState!.document!.cards, isEmpty);
    await fixture.close(t);
  });
  testWidgets('a subtitle selection exposes only that cue to a live slot', (
    t,
  ) async {
    final api = _Api();
    Map? props;
    final registry = UiSlotRegistry()
      ..register(
        UiSlotContribution(
          target: 'selection.actions',
          mode: UiSlotMode.list,
          id: 'lookup',
          pluginId: 'demo',
          builder: (_, data) {
            props = data;
            return const Text('Lookup');
          },
        ),
      );
    await fixture.open(
      t,
      api,
      notebook: true,
      wrap: (app) => ChangeNotifierProvider.value(value: registry, child: app),
    );
    await submit(t);
    await t.pumpAndSettle();
    final target = find.byType(SelectableText);
    final text = t.widget<SelectableText>(target);
    final editor = t.state<EditableTextState>(
      find.descendant(of: target, matching: find.byType(EditableText)),
    );
    editor.userUpdateTextEditingValue(
      editor.textEditingValue.copyWith(
        selection: const TextSelection(baseOffset: 9, extentOffset: 13),
      ),
      SelectionChangedCause.longPress,
    );
    expect(text.contextMenuBuilder, isNotNull);
    editor.showToolbar();
    await t.pumpAndSettle();
    expect(props!.keys, ['selection']);
    expect(props!['selection']['quote'], 'page');
    expect(props!['selection']['start_ms'], 258000);
    expect(props!['selection']['sentence'], sentence);
    await fixture.close(t);
  });
  testWidgets(
    'player seeks, stops at the exclusive end and repeats on request',
    (t) async {
      final p = _Player();
      final d = sheet()
        ..cards.add(
          StudyCard(
            id: 'caption',
            type: 'note',
            layer: 'main',
            rect: const Rect.fromLTWH(380, 300, 520, 380),
            transcript: StudyTranscript.recording('fixture', [
              const StudyCue(258000, 260000, sentence),
            ]),
          ),
        );
      await fixture.open(t, fixture.FixtureApi(d.json()), player: p);
      await t.tap(find.byKey(const ValueKey('replay/caption/258000')));
      await t.pumpAndSettle();
      expect(p.requestedPlayback, 258000);
      p.seekTo(259999);
      await t.pump();
      expect(p.pausedAfterCitation, isFalse);
      p.seekTo(260000);
      await t.pumpAndSettle();
      expect(p.pausedAfterCitation, isTrue);
      await t.tap(find.byType(SwitchListTile));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('replay-cue')));
      await t.pumpAndSettle();
      p.seekTo(260001);
      await t.pumpAndSettle();
      expect(p.plays, 3);
      expect(p.seekedMs, 258000);
      await fixture.close(t);
    },
  );
}
