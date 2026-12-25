import 'dart:async';
import 'dart:typed_data';

import 'package:coursive/core/models.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';

import 'package:coursive/l10n/l10n.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

StudyCard sample(String type) => StudyCard(
  id: 'sample',
  type: type,
  title: 'Sample',
  generation: type == 'conversation' ? 'markdown-aside' : '',
  conversationId: type == 'conversation' ? 'thread-id' : '',
  layer: 'main',
  rect: const Rect.fromLTWH(200, 200, 600, 440),
);

class CaptionPlayer extends fixture.FixturePlayer {
  @override
  final segments = [
    Segment({
      'idx': 0,
      'start_ms': 100,
      'end_ms': 500,
      'text': 'Exact caption',
    }),
  ];
  @override
  int segmentAt(int ms) => ms < 100 ? -1 : 0;
}

class FrameApi extends fixture.FixtureApi {
  FrameApi(super.doc);
  final frame = Completer<Uint8List>();
  final cancelled = <String>[];
  final uploads = <List<int>>[];
  @override
  Future<dynamic> prepareStudyMedia(String id, Map query) async {
    expect(query, {
      'object_id': 'sample',
      'from_ms': 320,
      'to_ms': 321,
      'frame': true,
      'transcribe': false,
    });
    return {'id': 'job'};
  }

  @override
  Future<dynamic> studyMediaTask(String id, String task) async => {
    'state': 'done',
    'result': {'image_path': 'synthetic/frame.png'},
  };
  @override
  Future<Uint8List> studyImageBytes(String path) => frame.future;
  @override
  Future<dynamic> cancelStudyMedia(String id, String task) async {
    cancelled.add(task);
  }

  @override
  Future<dynamic> importStudyAsset(
    String id,
    String name,
    Stream<List<int>> bytes,
    int length,
  ) async {
    expect(name, 'frame-320.png');
    uploads.add(await bytes.expand((part) => part).toList());
    return {
      'objects': [
        {
          ...sample('image').json(),
          'id': 'still',
          'path': 'study-assets/still.png',
        },
      ],
    };
  }
}

void main() {
  testWidgets('a notebook can display a lecture card without a player', (
    t,
  ) async {
    final api = fixture.FixtureApi(
      (sheet()..cards.add(sample('lecture'))).json(),
    );
    await fixture.open(t, api, notebook: true);
    expect(find.text(l10n.playerNoVideo), findsOneWidget);
    await t.tap(find.byTooltip(l10n.studyOpenMaterial));
    await t.pumpAndSettle();
    expect(find.byTooltip(l10n.studySaveRecordingFrame), findsNothing);
    expect(find.text(l10n.playerNoVideo), findsOneWidget);
    await fixture.close(t);
    api.close();
  });

  testWidgets(
    'focused recording places the exact active caption and skips a gap',
    (t) async {
      final api = fixture.FixtureApi(
        (sheet()..cards.add(sample('lecture'))).json(),
      );
      final player = CaptionPlayer()..seekTo(800);
      final canvas = (await fixture.open(t, api, player: player)).currentState!;
      await t.tap(find.byTooltip(l10n.studyOpenMaterial));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip(l10n.studySaveCaption));
      await t.pumpAndSettle();
      expect(canvas.document!.cards, hasLength(1));
      player.seekTo(320);
      await t.tap(find.byTooltip(l10n.studySaveCaption));
      await t.pumpAndSettle();
      final note = canvas.document!.cards.last;
      expect(note.blocks.single.text, contains('Exact caption'));
      final anchor = note.sources.single;
      expect(
        [anchor.objectId, anchor.timeStartMs, anchor.timeEndMs],
        ['sample', 100, 500],
      );
      expect(find.byType(BackButton), findsOneWidget);
      await fixture.close(t);
    },
  );

  for (final cancel in [false, true]) {
    testWidgets(
      'extracts one frame from the requested instant; reader dismissed $cancel',
      (t) async {
        final api = FrameApi((sheet()..cards.add(sample('lecture'))).json());
        final canvas = (await fixture.open(
          t,
          api,
          player: CaptionPlayer()..seekTo(320),
        )).currentState!;
        await t.tap(find.byTooltip(l10n.studyOpenMaterial));
        await t.pumpAndSettle();
        await t.tap(find.byTooltip(l10n.studySaveRecordingFrame));
        await t.pump();
        if (cancel) {
          await t.tap(find.byType(BackButton));
          await t.pumpAndSettle();
        }
        api.frame.complete(Uint8List.fromList([1, 2, 3]));
        await t.pumpAndSettle();
        expect(api.cancelled, ['job']);
        expect(canvas.document!.cards.length, cancel ? 1 : 2);
        expect(
          api.uploads,
          cancel
              ? []
              : [
                  [1, 2, 3],
                ],
        );
        if (!cancel) {
          final card = canvas.document!.cards.last;
          expect(card.type, 'image');
          final source = card.sources.single;
          expect(
            [source.objectId, source.timeStartMs, source.timeEndMs],
            ['sample', 320, 321],
          );
        }
        await fixture.close(t);
      },
    );
  }

  for (final type in [
    'knowledge',
    'explanation',
    'practice',
    'conversation',
    'image',
  ]) {
    testWidgets('opens and closes a $type card without moving the camera', (
      t,
    ) async {
      final api = fixture.FixtureApi((sheet()..cards.add(sample(type))).json());
      final state = (await fixture.open(t, api)).currentState!;
      final d = state.document!, camera = (d.camera, d.zoom);
      final before = d.cards.single.json();
      await t.tap(find.byTooltip(l10n.studyOpenMaterial));
      await t.pumpAndSettle();
      expect(find.byType(BackButton), findsOneWidget);
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      expect((d.camera, d.zoom), camera);
      expect(d.cards.single.json(), before);
      await fixture.close(t);
    });
  }
}
