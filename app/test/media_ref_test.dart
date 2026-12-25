import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/features/study_canvas/study_media_reconnect.dart';

void main() {
  test('canonical recording links retain part numbers but not tracking parameters', () {
    expect(
      recordingLink('https://www.bilibili.com/video/BV1ab411c7mD?p=7&tracking=private', 127654).toString(),
      'https://www.bilibili.com/video/BV1ab411c7mD?p=7&t=127',
    );
    expect(
      recordingLink('https://youtu.be/abcdefghijk?si=private', 127654).toString(),
      'https://www.youtube.com/watch?v=abcdefghijk&t=127s',
    );
    expect(MediaRef.publicLink(Uri.parse('https://www.youtube.com.invalid/watch?v=abcdefghijk')), isNull);
    expect(MediaRef.publicLink(Uri.parse('https://user@youtu.be/abcdefghijk')), isNull);
    expect(LectureMedia({'allow_drag': false}).allowDrag, isFalse);
    expect(LectureMedia({}).allowDrag, isTrue);
  });
  test('video with no local path keeps its reference and captions across copy and reload', () {
    final c = StudyCard(
      id: 'a',
      type: 'video',
      layer: 'main',
      rect: const Rect.fromLTWH(0, 0, 480, 340),
      mediaRef: const MediaRef('provider', 'lecture.2', provider: 'demo/library'),
      transcript: StudyTranscript.recording('lecture.2', [
        const StudyCue(1000, 2000, 'a'),
        const StudyCue(2000, 3000, 'b'),
      ]),
    );
    final d = StudyDocument()..cards.add(c.copy());
    final reopened = StudyDocument.fromJson(d.json()).cards.single;
    expect(reopened.path, isEmpty);
    expect(reopened.mediaRef!.json(), c.mediaRef!.json());
    expect(reopened.transcript!.json(), c.transcript!.json());
    expect(transcriptIndex(reopened.transcript!, 1999), 0);
    expect(transcriptIndex(reopened.transcript!, 2000), 1);
  });
  testWidgets('no-video reader positions and highlights the cited cue', (t) async {
    final track = StudyTranscript.recording('lecture.2', [
      for (int i = 0; i < 100; i++) StudyCue(1000 * i, 1000 * i + 990, 'Line $i'),
    ])!;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: TranscriptMoment(track, 75200))));
    await t.pumpAndSettle();
    expect(t.widget<ListTile>(find.widgetWithText(ListTile, 'Line 75')).selected, isTrue);
  });
}
