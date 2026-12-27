import '../../core/api.dart' show errorText;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/activity_tracker.dart';
import '../../widgets/markdown_editing.dart';
import '../study_canvas/reference_picker.dart';
import '../../core/api.dart' show ApiError;
import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../core/reference_navigation.dart';
import '../../widgets/coursive_markdown.dart';
import '../../core/study_reference.dart';
import '../../theme/tokens.dart';
import '../../widgets/report_screen.dart';
import '../../widgets/states.dart';
import 'markdown_focus_reader.dart';
import '../../l10n/l10n.dart';

/// Resolves a library note and supplies its persistence actions to the reader.
class MarkdownMaterialPage extends StatefulWidget {
  const MarkdownMaterialPage.note(this.noteId, {super.key}) : courseId = '';
  const MarkdownMaterialPage.create(this.courseId, {super.key}) : noteId = null;
  final String? noteId;
  final String courseId;

  @override
  State<MarkdownMaterialPage> createState() => _MarkdownMaterialPageState();
}

class _MarkdownMaterialPageState extends State<MarkdownMaterialPage> {
  late Future<Note?> _loading = _load();
  late bool _editing = widget.noteId == null;
  Note? _saved;

  Future<Note?> _load() async {
    final id = widget.noteId;
    if (id == null) return null;
    final raw = await context.read<AppState>().api.get(
      '/api/notes/${Uri.encodeComponent(id)}',
    );
    return Note((raw as Map).cast<String, dynamic>());
  }

  Future<void> _delete(Note note) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: Text(l10n.noteDeleteTitle),
        content: Text(l10n.noteDeleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await context.read<AppState>().api.delete('/api/notes/${note.id}');
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Note?>(
    future: _loading,
    builder: (context, snapshot) {
      final note = _saved ?? snapshot.data;
      final Widget page;
      if (snapshot.hasError ||
          snapshot.connectionState != ConnectionState.done) {
        page = Scaffold(
          appBar: AppBar(),
          body: snapshot.hasError
              ? ErrorState(
                  error: snapshot.error!,
                  onRetry: () => setState(() => _loading = _load()),
                )
              : const CenteredLoader(),
        );
      } else if (_editing || note == null) {
        page = Scaffold(
          appBar: AppBar(title: Text(note?.title ?? l10n.noteNew)),
          body: ContentWidth(
            max: 860,
            child: Padding(
              padding: const EdgeInsets.all(Space.lg),
              child: MarkdownNoteForm(
                note: note,
                courseId: widget.courseId,
                onRef: (ref) =>
                    openRef(context, ref, lectureId: note?.lectureId ?? ''),
                onSaved: (value) => setState(() => _saved = value),
                onReloaded: (value) => setState(() => _saved = value),
                onRead: note == null
                    ? null
                    : () => setState(() => _editing = false),
              ),
            ),
          ),
        );
      } else {
        page = MarkdownFocusReader(
          document: note,
          libraryNote: true,
          onEdit: () => setState(() => _editing = true),
          onDelete: () => _delete(note),
        );
      }
      return ReportScreen(
        value: {
          'screen': l10n.commonNotes,
          if (note != null) 'note_id': note.id,
          if (note != null) 'note_title': note.title,
          if (note?.lectureId.isNotEmpty == true) 'lecture_id': note!.lectureId,
        },
        child: ActivityRegion(
          kind: 'read',
          lectureId: note?.lectureId ?? '',
          child: page,
        ),
      );
    },
  );
}

/// The write surface retains the revision a draft was based on across sync events.
class MarkdownNoteForm extends StatefulWidget {
  const MarkdownNoteForm({
    super.key,
    this.note,
    this.courseId = '',
    this.onRead,
    this.lectureId = '',
    this.timestamp,
    this.onRef,
    this.onClose,
    required this.onSaved,
    this.onReloaded,
  });
  final Note? note;
  final String courseId;
  final String lectureId;
  final int Function()? timestamp;
  final ValueChanged<CoursiveRef>? onRef;
  final VoidCallback? onRead, onClose;
  final ValueChanged<Note> onSaved;
  // Keep the reader's snapshot current without triggering post-save effects.
  final ValueChanged<Note>? onReloaded;
  @override
  State<MarkdownNoteForm> createState() => MarkdownNoteFormState();
}

enum _NoteExit { save, discard }

class MarkdownNoteFormState extends State<MarkdownNoteForm> {
  bool _confirmingExit = false;
  late final _title = TextEditingController(text: widget.note?.title ?? '');
  bool _preview = false;
  late final _body = TextEditingController(text: widget.note?.body ?? '');
  bool _saving = false;
  Future<bool>? _pendingSave;
  bool _dirty = false;
  late Note? _saved = widget.note;
  Note? _pendingReader;
  int _reloadVersion = 0;
  bool _refreshAfterSave = false;
  StreamSubscription? _updates;

  @override
  void initState() {
    super.initState();
    _updates = context.read<AppState>().events.listen((e) {
      if (e['type'] != 'notes_changed') return;
      final data = e['data'];
      if (data is Map) {
        final id = data['id'];
        if (id is String && id.isNotEmpty && _saved != null && id != _saved!.id) return;
        if (id == null && data['canvas_id'] != null) return;
      }
      if (_saving) {
        _refreshAfterSave = true;
      } else if (_saved != null && (!_dirty || widget.onReloaded != null)) {
        unawaited(_reload());
      }
    });
  }

  Future<void> _reload() async {
    final version = ++_reloadVersion;
    final id = _saved!.id;
    try {
      final r = await context.read<AppState>().api.get(
        '/api/notes/${Uri.encodeComponent(id)}',
      );
      if (!mounted || version != _reloadVersion) return;
      final note = Note((r as Map).cast<String, dynamic>());
      if (note.id != id) return;
      // A refreshed reader may move forward while a draft is open. Its new
      // body is never the optimistic save base for that older draft.
      if (_dirty) {
        _pendingReader = note;
        return;
      }
      _pendingReader = null;
      _saved = note;
      if (_title.text != note.title) _title.text = note.title;
      if (_body.text != note.body) _body.text = note.body;
      setState(() {});
      widget.onReloaded?.call(note);
    } catch (_) {
      // The next change event retries the read. Keep the draft and its save base intact.
    }
  }

  bool get _hasEdits =>
      _title.text != (_saved?.title ?? '') ||
      _body.text != (_saved?.body ?? '');

  void _mark() {
    final dirty = _hasEdits;
    if (_dirty != dirty) setState(() => _dirty = dirty);
  }

  @override
  void dispose() {
    _updates?.cancel();
    _title.dispose();
    _body.dispose();
    super.dispose();
  }

  void _insertTimestamp() {
    final ms = widget.timestamp!();
    final s = ms ~/ 1000;
    final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
    String two(int n) => n.toString().padLeft(2, '0');
    final tag = h > 0
        ? '[${two(h)}:${two(m)}:${two(sec)}] '
        : '[${two(m)}:${two(sec)}] ';
    final sel = _body.selection;
    final text = _body.text;
    final at = sel.isValid ? sel.start : text.length;
    final prefix = at > 0 && text[at - 1] != '\n' ? '\n' : '';
    final ins = '$prefix$tag';
    _body.value = TextEditingValue(
      text: text.replaceRange(at, sel.isValid ? sel.end : at, ins),
      selection: TextSelection.collapsed(offset: at + ins.length),
    );
    _mark();
  }

  /// The host can replace the editor without popping its route (for example,
  /// switching from the player to the canvas). Guard those exits too.
  Future<bool> confirmLeave() async {
    final pending = _pendingSave;
    if (pending != null) showToast(context, l10n.commonSaving);
    if (_confirmingExit) return false;
    if (pending == null && !_dirty) return true;
    _confirmingExit = true;
    try {
      // Share the write with the Save button. One exit may wait on it, and
      // typing or a failed save must keep the editor open.
      if (pending != null) return await pending && mounted && !_dirty;
      final choice = await showDialog<_NoteExit>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(l10n.noteUnsavedChanges),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l10n.studyKeepEditing),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog, _NoteExit.discard),
              child: Text(l10n.deskDiscard),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, _NoteExit.save),
              child: Text(l10n.commonSave),
            ),
          ],
        ),
      );
      if (!mounted || choice == null) return false;
      if (choice == _NoteExit.discard) return true;
      return await _save();
    } finally {
      _confirmingExit = false;
    }
  }

  Future<void> _closeEditor(VoidCallback close) async {
    if (!await confirmLeave() || !mounted) return;
    if (_pendingReader case final note?) widget.onReloaded?.call(note);
    if (mounted) close();
  }

  Future<bool> _save() =>
      _pendingSave ??= _writeNote().whenComplete(() => _pendingSave = null);

  Future<bool> _writeNote({bool asCopy = false}) async {
    if (_saving) return false;
    final title = _title.text;
    final body = _body.text;
    final base = asCopy ? null : _saved;
    bool retryAsCopy = false;
    _reloadVersion++;
    setState(() => _saving = true);
    try {
      final r = await context.read<AppState>().api.put('/api/notes', {
        if (base != null) 'id': base.id,
        if (base != null) 'base_body': base.body,
        if (base != null) 'base_title': base.title,
        'course_id': widget.note?.courseId ?? widget.courseId,
        'lecture_id': widget.note?.lectureId ?? widget.lectureId,
        'title': title.trim().isEmpty ? l10n.noteUntitled : title.trim(),
        'body': body,
        'source': widget.note?.source.isNotEmpty == true
            ? widget.note!.source
            : 'user',
      });
      if (!mounted) return false;
      final n = Note((r as Map).cast<String, dynamic>());
      _pendingReader = null;
      _saved = n;
      if (_title.text == title && title != n.title) _title.text = n.title;
      if (_body.text == body && body != n.body) _body.text = n.body;
      setState(() => _dirty = _hasEdits);
      widget.onSaved(n);
      if (mounted) showToast(context, l10n.noteSaved, kind: ToastKind.success);
      // Typing is allowed during the request. Only leave when it saved
      // everything still visible in the editor.
      return !_dirty;
    } catch (e) {
      if (e is ApiError && e.status == 409 && mounted) {
        final keep = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text(l10n.noteCopyConflict),
            content: Text(l10n.noteCopyHint),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(l10n.studyKeepEditing),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(l10n.noteSaveCopy),
              ),
            ],
          ),
        );
        retryAsCopy = keep == true;
      } else if (mounted) {
        showToast(context, l10n.commonSaveFailed(errorText(e)), kind: ToastKind.error);
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
        if (_refreshAfterSave && _saved != null) {
          unawaited(_reload());
        }
        _refreshAfterSave = false;
      }
    }
    if (retryAsCopy && mounted) return _writeNote(asCopy: true);
    return false;
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_dirty && !_saving,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop || (!_dirty && !_saving) || !await confirmLeave()) return;
      if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.of(context).pop();
      }
    },
    child: _editor(context),
  );

  Widget _editor(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (widget.onClose case final close?)
              BackButton(onPressed: () => _closeEditor(close)),
            Expanded(
              child: TextField(
                controller: _title,
                onChanged: (_) => _mark(),
                style: tt.titleLarge,
                decoration: InputDecoration(
                  hintText: l10n.commonTitle,
                  border: InputBorder.none,
                  filled: false,
                  isDense: true,
                ),
              ),
            ),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: false,
                  icon: Icon(Icons.edit_outlined, size: 18),
                  tooltip: l10n.commonEdit,
                ),
                ButtonSegment(
                  value: true,
                  icon: Icon(Icons.visibility_outlined, size: 18),
                  tooltip: l10n.commonPreview,
                ),
              ],
              selected: {_preview},
              onSelectionChanged: (s) => setState(() => _preview = s.first),
            ),
          ],
        ),
        const SizedBox(height: Space.sm),
        Expanded(
          child: AnimatedSwitcher(
            duration: Motion.durationOf(context, Motion.medium1),
            child: _preview
                ? Container(
                    key: const ValueKey('p'),
                    padding: const EdgeInsets.all(Space.lg),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(Corners.lg),
                    ),
                    child: SingleChildScrollView(
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: _body,
                        builder: (_, value, _) => CoursiveMarkdown(
                          value.text.isEmpty
                              ? l10n.noteEmptyPreview
                              : value.text,
                          style: tt.bodyMedium?.copyWith(height: 1.7),
                          lectureId: widget.note?.lectureId ?? widget.lectureId,
                          baseDir: widget.note == null
                              ? ''
                              : p.posix.dirname(widget.note!.path),
                          onRef: widget.onRef,
                        ),
                      ),
                    ),
                  )
                : MarkdownEditing(controller:_body,changed:()=>_mark(),pick:()=>pickReference(context,context.read<AppState>().api),
                  builder:(menu,changed)=>TextField(
                    key: const ValueKey('e'),
                    controller: _body,
                    contextMenuBuilder:menu,onChanged:changed,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    style: tt.bodyMedium?.copyWith(height: 1.6),
                    decoration: InputDecoration(
                      hintText: l10n.noteEditorHint(
                        widget.timestamp != null
                            ? l10n.noteEditorHintTimestamp
                            : '',
                      ),
                      alignLabelWithHint: true,
                    ),
                  )),
          ),
        ),
        const SizedBox(height: Space.sm),
        Row(
          children: [
            if (widget.timestamp != null)
              TextButton.icon(
                onPressed: _insertTimestamp,
                icon: const Icon(Icons.more_time_rounded, size: 18),
                label: Text(l10n.noteInsertTime),
              ),
            if (widget.onRead case final read?)
              TextButton(
                onPressed: () => _closeEditor(read),
                child: Text(l10n.commonBack),
              ),
            const Spacer(),
            AnimatedOpacity(
              opacity: _dirty ? 1 : 0,
              duration: Motion.durationOf(context, Motion.short4),
              child: Text(
                l10n.noteUnsaved,
                style: tt.labelSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
            const SizedBox(width: Space.sm),
            FilledButton.icon(
              onPressed: _saving || !_dirty && _saved != null ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check_rounded, size: 18),
              label: Text(l10n.commonSave),
            ),
          ],
        ),
      ],
    );
  }
}
