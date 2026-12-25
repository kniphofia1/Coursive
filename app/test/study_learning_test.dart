import 'dart:convert';

import 'package:coursive/features/plugins/speech.dart';
import 'package:coursive/features/plugins/srs.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_learning.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_pdf.dart' as pdf;
import 'support/study_plugins.dart';

const facet = {
  'algorithm': 'fsrs',
  'state': 'review',
  'stability': 4.6,
  'difficulty': 5,
  'due_ms': 5000,
  'history': [
    {'at_ms': 11, 'rating': 3},
  ],
};
const fromPdf = {
  'kind': 'pdf',
  'card_id': 'pdf',
  'quote': 'Page',
  'page': 14,
  'utf16_range': [0, 4],
  'rects': [
    [0, 0, .4, .1],
  ],
};
const fromMedia = {
  'kind': 'subtitle',
  'card_id': 'movie',
  'quote': 'page',
  'sentence': 'Turn the page.',
  'media_ref': 'sample',
  'start_ms': 258000,
  'end_ms': 260000,
};
Map<String, dynamic> merge(Map selection) => {
  'selection': selection,
  'key': selection['quote'],
  'content': {
    'title': 'Page',
    'text': '页',
    'data': {'renderer': 'word'},
  },
  'srs': facet,
};

void main() {
  test('native cards opt into FSRS, undo, redo and persist without changing legacy JSON', () {
    final d = withObjects([])..cards.add(pdf.pdf());
    expect(d.cards.single.json(), isNot(contains('srs')));
    d.setCardSrs('pdf', facet, d.edit);
    final saved = StudyDocument.fromJson(d.json());
    expect(saved.cards.single.srs!.json(), facet);
    d.undo();
    expect(d.cards.single.srs, isNull);
    d.redo();
    expect(d.cards.single.srs!.json(), facet);
    expect(() => d.setCardSrs('pdf', null, d.edit - 1), throwsFormatException);
    expect(
      () => d.cards.single.srs!.json()['state'] = 'bad',
      throwsUnsupportedError,
    );
  });
  test('invalid review state, rating and history order are rejected', () {
    for (final invalid in [
      {...facet, 'difficulty': 11},
      {...facet, 'algorithm': 'other'},
      {...facet, 'stability': double.nan},
      {
        ...facet,
        'history': [
          {'at_ms': 10, 'rating': 4},
          {'at_ms': 4, 'rating': 1},
        ],
      },
      {
        ...facet,
        'history': [
          {'at_ms': 10, 'rating': 0},
        ],
      },
    ]) {
      expect(StudySrs.read(invalid), isNull);
      expect(
        () => StudyPluginObject.fromJson({...object('word'), 'srs': invalid}),
        throwsFormatException,
      );
    }
  });
  test('PDF 14 and subtitle 04:18 merge across reopen, retries and zoom are idempotent', () {
    final d = withObjects([]);
    d.commitPluginBatch(
      d.mergeSelection(
        'words',
        merge(fromPdf),
        Offset.zero,
        sentence: 'Page numbers',
      )!,
    );
    final first = d.pluginObjects.single;
    expect(first.srs!.json(), facet);
    final saved = StudyDocument.fromJson(d.json());
    final another = saved.mergeSelection(
      'words',
      merge(fromMedia),
      const Offset(99, 100),
    );
    expect(another!.needsApproval, isTrue);
    saved.commitPluginBatch(another);
    final result = saved.pluginObjects.single;
    expect(result.id, first.id);
    expect(result.rect, first.rect);
    expect(result.revision, 2);
    expect(result.anchors.length, 2);
    expect(result.anchors.first['text'], 'Page numbers');
    expect(selectionLabel(result.anchors.last['selection']), contains('04:18'));
    expect(
      saved.mergeSelection(
        'words',
        merge({
          ...fromPdf,
          'rects': [
            [0, 0, .5, .5],
          ],
        }),
        Offset.zero,
      ),
      isNull,
    );
    expect(
      saved.mergeSelection('words', merge(fromMedia), Offset.zero),
      isNull,
    );
    final other = saved.mergeSelection('other', merge(fromPdf), Offset.zero);
    expect(other!.created.single.pluginId, 'other');
    saved.undo();
    expect(saved.pluginObjects.single.anchors.length, 1);
  });
  test(
    'speech refuses invalid input and never falls through to a remote voice',
    () async {
      int calls = 0, plays = 0;
      final speech = OfflineSpeech(
        (method, path, [body]) async {
          calls++;
          expect(path, '/api/speech/speak');
          expect(body, {'text': 'page', 'language': 'en-US'});
          return calls == 1
              ? {'status': 'ready', 'audio': base64Encode(List.filled(20, 1))}
              : {'status': 'unavailable'};
        },
        play: (audio) async {
          plays++;
          expect(audio.length, 20);
        },
      );
      expect(await speech.speak({'text': ' ', 'language': 'en-US'}), isFalse);
      expect(
        await speech.speak({'text': 'page', 'language': '--invalid'}),
        isFalse,
      );
      expect(
        await speech.speak({
          'text': 'page',
          'language': 'en-US',
          'uri': 'ignored',
        }),
        isTrue,
      );
      expect(
        await speech.speak({'text': 'page', 'language': 'en-US'}),
        isFalse,
      );
      expect(plays, 1);
      expect(calls, 2);
      final mobile = OfflineSpeech(
        speech.call,
        native: (request) async => false,
      );
      expect(await mobile.speak({'text': 'page'}), isFalse);
      expect(calls, 2);
    },
  );
}
