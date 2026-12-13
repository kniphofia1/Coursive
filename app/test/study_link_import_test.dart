import 'dart:convert';

import 'package:coursive/core/ui_slots.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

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
    responses['${notebookCanvasPath('fixture')}/document'] = doc;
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

class _Player extends fixture.FixturePlayer {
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
  await t.tap(find.byKey(const ValueKey('study-paste-link')));
  await t.pumpAndSettle();
  await t.enterText(
    find.byKey(const ValueKey('link-input')),
    'https://media.example/demo',
  );
  await t.tap(find.byKey(const ValueKey('link-submit')));
  await t.pump();
}

void main() {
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
      () => StudyTranscript.read({
        ...track,
        'media_ref': 'https://media.example',
      }),
      throwsFormatException,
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
