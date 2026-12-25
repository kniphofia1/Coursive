import 'dart:async';

import 'package:coursive/core/models.dart';
import 'package:coursive/core/reference_navigation.dart';
import 'package:coursive/core/study_reference.dart';
import 'package:coursive/features/courseware/courseware.dart';
import 'package:coursive/features/library/markdown_focus_reader.dart';
import 'package:coursive/features/library/markdown_material.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/features/player/player_page.dart';
import 'package:coursive/features/player/player_view.dart';
import 'package:coursive/features/player/side_panel.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/shell_fixture.dart' as shell;

void main() {
  for (final action in ['new draft', 'newer reader', 'retry']) {
    testWidgets('late note request respects $action', (t) async {
      late LecturePlayer player;
      final (api, _) = await shell.pump(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(body: PlayerSidePanel(ctl: player)),
              ),
            ),
            child: const Text('Notes'),
          ),
        ),
      );
      final slow = Completer<Map>();
      final first = Note({'id': 'a', 'title': 'A', 'body': 'First note'});
      final second = Note({'id': 'b', 'title': 'B', 'body': 'Second note'});
      api.responses['/api/notes/a'] = slow.future;
      api.responses['/api/notes/b'] = second.j;
      player = LecturePlayer(
        api: api,
        lectureId: 'lecture',
        prefs: t.element(find.text('Notes')).read<UiPrefs>(),
      )..notes = [first, second];
      addTearDown(player.close);
      player.panelTab.value = 'notes';
      await t.tap(find.text('Notes'));
      await t.pumpAndSettle();
      await t.tap(find.text('A'));
      await t.pump();
      final field = find.byKey(const ValueKey('e'));
      if (action == 'new draft') {
        await t.tap(find.text(l10n.commonNew));
        await t.pumpAndSettle();
        await t.enterText(field, '尚未保存的例题');
        await t.pump();
      } else if (action == 'newer reader') {
        await t.tap(find.text('B'));
        await t.pumpAndSettle();
        expect(find.byType(NoteInlineReader), findsOneWidget);
      } else {
        slow.completeError(StateError('offline'));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text(l10n.commonTryAgain), findsOneWidget);
        api.responses['/api/notes/a'] = first.j;
        await t.tap(find.text('A'));
        await t.pumpAndSettle();
        expect(find.byType(NoteInlineReader), findsOneWidget);
        await t.pump(const Duration(seconds: 6));
        await t.pumpAndSettle();
        return;
      }
      slow.complete(first.j);
      await t.pumpAndSettle();
      if (action == 'new draft') {
        expect(field, findsOneWidget);
        expect(t.widget<TextField>(field).controller!.text, '尚未保存的例题');
      } else {
        expect(t.widget<NoteInlineReader>(find.byType(NoteInlineReader)).note.id, 'b');
      }
    });
  }

  testWidgets(
    'classic player shares the note reader and keeps timestamp editing and courseware',
    (t) async {
      late LecturePlayer player;
      CoursiveRef? opened;
      String? hostLecture;
      ValueChanged<TimeRef>? hostSeek;
      final (api, _) = await shell.pump(
        t,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Provider<OpenReference>.value(
                  value: (_, ref, {lectureId = '', onSeek, onPlay}) {
                    opened = ref;
                    hostLecture = lectureId;
                    hostSeek = onSeek;
                  },
                  child: Scaffold(
                    body: SizedBox(
                      width: 380,
                      child: PlayerSidePanel(ctl: player),
                    ),
                  ),
                ),
              ),
            ),
            child: const Text('Open player notes'),
          ),
        ),
      );
      final note = Note({
        'id': 'optics',
        'title': 'Optics notes',
        'body': '## Lenses\n\nFocal length and magnification.',
        'lecture_id': 'lecture',
        'path': 'notes/optics.md',
      });
      api.responses['/api/notes/optics'] = note.j;
      player =
          LecturePlayer(
              api: api,
              lectureId: 'lecture',
              prefs: t.element(find.text('Open player notes')).read<UiPrefs>(),
            )
            ..notes = [note]
            ..courseware = [
              CoursewareFile({'name': 'Lens handout.pdf', 'path': 'lens.pdf'}),
            ];
      player.position.value = const Duration(seconds: 42);
      player.panelTab.value = 'notes';
      await t.tap(find.text('Open player notes'));
      await t.pumpAndSettle();
      await t.tap(find.text(note.title));
      await t.pumpAndSettle();
      expect(find.byType(NoteInlineReader), findsOneWidget);
      final inline = find.byType(NoteInlineReader);
      expect(
        find.descendant(of: inline, matching: find.byType(Scaffold)),
        findsNothing,
      );
      expect(
        find.descendant(of: inline, matching: find.text(note.title)),
        findsOneWidget,
      );
      await t.tap(find.byTooltip('在阅读器中打开'));
      expect((opened as NoteRef).noteId, note.id);
      await t.tap(find.byIcon(Icons.edit_outlined));
      await t.pumpAndSettle();
      api.responses['/api/notes/optics'] = {...note.j, 'body': 'Refreshed optics'};
      api.syncEvents.add({'type': 'notes_changed'});
      await t.pumpAndSettle();
      expect(t.widget<TextField>(find.byKey(const ValueKey('e'))).controller!.text, 'Refreshed optics');
      await t.tap(find.text('插入时间'));
      await t.pump();
      expect(
        t.widget<TextField>(find.byKey(const ValueKey('e'))).controller!.text,
        contains('[00:42]'),
      );
      await t.tap(find.byTooltip('预览'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('00:42', findRichText: true).last);
      expect((opened as TimeRef).seconds, 42);
      expect(hostLecture, 'lecture');
      expect(hostSeek, isNotNull);
      player.position.value = const Duration(seconds: 45);
      await t.tap(find.text('插入时间'));
      await t.pumpAndSettle();
      expect(find.textContaining('00:45', findRichText: true), findsWidgets);
      await t.tap(find.byTooltip('编辑'));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byKey(const ValueKey('e'))).controller!.text,
        contains('[00:45]'),
      );
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.studyKeepEditing));
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(find.byKey(const ValueKey('e'))).controller!.text,
        contains('[00:45]'),
      );
      await t.tap(find.byType(BackButton));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.deskDiscard));
      await t.pumpAndSettle();
      expect(find.byType(NoteInlineReader), findsOneWidget);
      expect(t.widget<NoteInlineReader>(inline).note.body, 'Refreshed optics');
      player.panelTab.value = 'materials';
      await t.pumpAndSettle();
      expect(find.byType(CoursewareList), findsOneWidget);
      expect(find.text('Lens handout.pdf'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      player.dispose();
    },
  );

  testWidgets('player controls cannot silently close an unsaved note', (t) async {
    const id = 'draft-lecture';
    final (api, _) = await shell.pump(
      t,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => const PlayerPage(lectureId: id),
            ),
          ),
          child: const Text('Open lesson'),
        ),
      ),
    );
    api.responses['/api/lectures/$id'] = {
      'lecture': {'id': id, 'title': 'Lesson'},
    };
    api.responses['/api/lectures/$id/media'] = {
      'transcript_only': true,
      'streams': [],
      'duration': 600,
      'source_url': 'https://lectures.example/watch?lesson=1',
    };
    await t.tap(find.text('Open lesson'));
    await t.pumpAndSettle();
    PlayerView view() => t.widget<PlayerView>(find.byType(PlayerView));
    final playing = view().ctl;
    final navigator = Navigator.of(t.element(find.byType(PlayerPage)));
    navigator.push(MaterialPageRoute<void>(
      builder: (_) => const MarkdownMaterialPage.create('course'),
    ));
    await t.pumpAndSettle();
    final field = find.byKey(const ValueKey('e'));
    await t.enterText(field, '临时推导');
    await t.pump();
    revealPlayer(playing);
    await t.pumpAndSettle();
    expect(find.byType(MarkdownNoteForm), findsOneWidget);
    expect(t.widget<TextField>(field).controller!.text, '临时推导');
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.deskDiscard));
    await t.pumpAndSettle();

    // The compact layout always has a panel, even if we hid the desktop one.
    view().onTogglePanel!();
    await t.pumpAndSettle();
    t.view.physicalSize = const Size(760, 900);
    await t.pumpAndSettle();
    final viewFinder = find.byType(PlayerView);
    t.state<PlayerViewState>(viewFinder).showResume(65000);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    final prompt = t.getRect(find.byKey(const ValueKey<int?>(65000)));
    final video = t.getRect(viewFinder);
    expect(prompt.left, greaterThanOrEqualTo(video.left));
    expect(prompt.right, lessThanOrEqualTo(video.right));
    expect(t.getRect(find.text(l10n.playerStartOver)).right, lessThanOrEqualTo(video.right));
    await t.pump(const Duration(seconds: 9));
    await t.pumpAndSettle();
    view().ctl.panelTab.value = 'notes';
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.commonNew));
    await t.pumpAndSettle();
    final body = find.byKey(const ValueKey('e'));
    playing.playing = true;
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 400));
    expect(playing.boosting, isTrue);
    await t.tap(body);
    await t.pump();
    expect(playing.boosting, isFalse);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    playing.playing = false;
    await t.enterText(body, '待核对的例子');
    await t.pump();
    for (final width in [1200.0, 760.0, 1200.0]) {
      t.view.physicalSize = Size(width, 900);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(body).controller!.text, '待核对的例子');
    }
    for (final leave in [
      () => view().onBack!(),
      () => view().onTogglePanel!(),
      () => view().onCanvas!(),
      () => view().onFullscreen(),
    ]) {
      leave();
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await t.tap(find.text(l10n.studyKeepEditing));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(body).controller!.text, '待核对的例子');
    }
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.deskDiscard));
    await t.pumpAndSettle();
    expect(find.text('Open lesson'), findsOneWidget);
  });
}
