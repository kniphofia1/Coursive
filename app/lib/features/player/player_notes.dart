import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../widgets/states.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../theme/tokens.dart';
import '../library/markdown_material.dart';
import 'lecture_player.dart';
import '../../core/reference_navigation.dart';
import '../library/markdown_focus_reader.dart';
import '../practice/quiz.dart';
import '../../core/study_reference.dart';
import '../../l10n/l10n.dart';

class PlayerNotesTab extends StatefulWidget {
  const PlayerNotesTab({
    super.key,
    required this.ctl,
    this.onAsk,
    this.noteEditorKey,
  });
  final Key? noteEditorKey;
  final LecturePlayer ctl;
  final ValueChanged<String>? onAsk;
  @override
  State<PlayerNotesTab> createState() => _NotesTabState();
}

class _NotesTabState extends State<PlayerNotesTab>
    with AutomaticKeepAliveClientMixin {
  Note? _editing;
  bool _new = false;
  bool _write = false;
  int _request = 0;
  String? _opening, _failed;

  Future<void> _read(Note note) async {
    final ctl = widget.ctl;
    final request = ++_request;
    setState(() {
      _opening = note.id;
      _failed = null;
    });
    bool current() => mounted && request == _request && ctl == widget.ctl;
    try {
      final full = await ctl.api.get('/api/notes/${Uri.encodeComponent(note.id)}');
      if (!current()) return;
      final loaded = Note((full as Map).cast<String, dynamic>());
      setState(() {
        _opening = null;
        _editing = loaded;
        _write = false;
      });
    } catch (_) {
      if (!current()) return;
      setState(() {
        _opening = null;
        _failed = note.id;
      });
    }
  }

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ctl = widget.ctl;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    void seek(TimeRef t) {
      if (t.lectureId.isEmpty || t.lectureId == ctl.lectureId) {
        ctl.openCitedTime(t.startMs ?? t.seconds * 1000);
      } else {
        openRef(context, t);
      }
    }

    if (_editing != null && !_write) {
      final note = _editing!;
      return NoteInlineReader(
        key: ValueKey(note.id),
        note: note,
        onSeek: seek,
        onBack: () => setState(() => _editing = null),
        onEdit: () => setState(() => _write = true),
      );
    }
    if (_editing != null || _new) {
      return Padding(
        padding: const EdgeInsets.all(Space.md),
        child: MarkdownNoteForm(
          key: widget.noteEditorKey ?? ValueKey(_editing?.id ?? 'new'),
          note: _editing,
          courseId: ctl.lecture?.courseId ?? '',
          lectureId: ctl.lectureId,
          timestamp: () => ctl.positionMs,
          onRef: (ref) =>
              openRef(context, ref, lectureId: ctl.lectureId, onSeek: seek),
          onReloaded: (n) {
            if (_editing?.id == n.id) _editing = n;
          },
          onSaved: (n) {
            ctl.reloadNotes();
            if (_editing != null) _editing = n;
          },
          onClose: () => setState(() {
            if (_editing == null) _new = false;
            _write = false;
          }),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(Space.md),
      children: [
        Row(
          children: [
            Text(l10n.commonBookmarks, style: tt.titleSmall),
            const Spacer(),
            TextButton.icon(
              onPressed: () => ctl.addBookmark(),
              icon: const Icon(Icons.bookmark_add_outlined, size: 18),
              label: Text(l10n.panelCurrentPosition),
            ),
          ],
        ),
        if (ctl.bookmarks.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Text(
              l10n.bookmarksHint,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        for (final b in ctl.bookmarks)
          ListTile(
            contentPadding: const EdgeInsets.only(left: Space.sm),
            leading: ActionChip(
              label: Text(fmtClock(b.tMs)),
              onPressed: () => ctl.seekTo(b.tMs),
            ),
            title: Text(
              b.label.isEmpty ? _snippetAt(ctl, b.tMs) : b.label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: tt.bodyMedium,
            ),
            trailing: IconButton(
              onPressed: () async {
                try {
                  await ctl.deleteBookmark(b);
                } catch (error) {
                  if (context.mounted) showToast(context, errorText(error), kind: ToastKind.error);
                }
              },
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
            onTap: () => ctl.seekTo(b.tMs),
          ),
        const SizedBox(height: Space.lg),
        Row(
          children: [
            Text(l10n.commonNotes, style: tt.titleSmall),
            const Spacer(),
            FilledButton.tonalIcon(
              onPressed: () => setState(() {
                // An earlier read must never replace a new, unsaved draft.
                _request++;
                _opening = _failed = null;
                _new = true;
              }),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: Text(l10n.commonNew),
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        if (ctl.notes.isEmpty)
          Text(
            l10n.notesHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        for (final n in ctl.notes)
          Card(
            color: cs.surfaceContainerHigh,
            child: ListTile(
              leading: Icon(
                n.source == 'agent'
                    ? Icons.auto_awesome_outlined
                    : Icons.description_outlined,
              ),
              title: Text(n.title),
              subtitle: Text(
                _failed == n.id
                    ? l10n.commonTryAgain
                    : fmtRelative(
                        DateTime.fromMillisecondsSinceEpoch(n.updatedAt * 1000),
                      ),
              ),
              trailing: _opening == n.id
                  ? const Icon(Icons.hourglass_top_rounded)
                  : _failed == n.id
                  ? const Icon(Icons.refresh_rounded)
                  : null,
              onTap: _opening == n.id ? null : () => _read(n),
            ),
          ),
        const SizedBox(height: Space.lg),
        Row(
          children: [
            Text(l10n.commonPractice, style: tt.titleSmall),
            const Spacer(),
            if (widget.onAsk != null)
              FilledButton.tonalIcon(
                onPressed: () => showQuizSheet(
                  context,
                  lectureId: ctl.lectureId,
                  onAsk: widget.onAsk!,
                ),
                icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                label: Text(l10n.panelQuiz),
              ),
          ],
        ),
        const SizedBox(height: Space.sm),
        QuizList(
          lectureId: ctl.lectureId,
          empty: Text(
            l10n.panelQuizHint,
            style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      ],
    );
  }

  String _snippetAt(LecturePlayer ctl, int ms) {
    final i = ctl.segmentAt(ms);
    return i >= 0 ? ctl.segments[i].text : l10n.commonBookmarks;
  }
}
