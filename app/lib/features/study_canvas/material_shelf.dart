import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/format.dart';
import '../../core/models.dart' hide Source;
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import '../player/lecture_player.dart';

import '../practice/quiz_models.dart';
import 'study_document.dart';

import 'shelf_files.dart';

// The lecture's material, out of the player's tabs: subtitles, files,
// practice, notes and conversations sit on a shelf beside the canvas and
// drag onto it as ordinary cards. Files fan out like a small stack of paper.
// Contract: docs/study-canvas.md (课次素材).

/// Something on the shelf that becomes a card where it is dropped.
class StudyAsset {
  const StudyAsset(
    this.kind,
    this.title, {
    this.data,
    this.size = const Size(420, 320),
  });

  /// segments, file, quiz, note, thread or new-thread.
  final String kind;
  final String title;
  final Object? data;

  /// The card's world size, for the drop outline.
  final Size size;
}

enum ShelfTab { transcript, files, practice, notes, threads }

/// What a dragged shelf item looks like under the pointer.
class _AssetChip extends StatelessWidget {
  const _AssetChip({required this.icon, required this.label});
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      type: MaterialType.transparency,
      child: FractionalTranslation(
        translation: const Offset(-.5, -.5),
        child: GlassSurface(
          depth: GlassDepth.float,
          radius: Corners.full,
          padding: const EdgeInsets.fromLTRB(
            Space.md,
            Space.sm,
            Space.lg,
            Space.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18, color: cs.primary),
              const SizedBox(width: Space.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MaterialShelf extends StatefulWidget {
  const MaterialShelf({
    super.key,
    required this.api,
    required this.ctl,
    required this.side,
    required this.tab,
    required this.select,
    required this.place,
    required this.openPanel,
    required this.threads,
    required this.active,
    required this.summary,
    required this.activate,
  });

  final Api api;
  final LecturePlayer ctl;
  final bool side;
  final ValueChanged<ShelfTab?> select;
  final ValueChanged<StudyAsset> place;
  final VoidCallback openPanel;
  final List<StudyCard> threads;
  final String? active;
  final Map<String, Map> summary;
  final ValueChanged<String> activate;
  final ShelfTab tab;

  @override
  State<MaterialShelf> createState() => _ShelfState();
}

class _ShelfState extends State<MaterialShelf> {
  LecturePlayer get ctl => widget.ctl;
  List<Map>? _files;
  List<Quiz>? _quizzes;
  Object? _filesError, _quizError;
  String? _openGroup;
  final _transcript = ScrollController();
  final _nowKey = GlobalKey();

  @override
  void didUpdateWidget(MaterialShelf old) {
    super.didUpdateWidget(old);
    _load();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _transcript.dispose();
    super.dispose();
  }

  /// Reads files and practice the first time their tab shows.
  void _load() {
    if (widget.tab == ShelfTab.files && _files == null && _filesError == null) {
      final course = ctl.lecture?.courseId;
      if (course == null) return;
      widget.api
          .libraryCatalog(courseId: course)
          .then((v) {
            if (mounted) setState(() => _files = (v as List).cast<Map>());
          })
          .catchError((Object e) {
            if (mounted) setState(() => _filesError = e);
          });
    }
    if (widget.tab == ShelfTab.practice &&
        _quizzes == null &&
        _quizError == null) {
      widget.api
          .get('/api/quizzes', {'lecture_id': ctl.lectureId})
          .then((v) {
            if (!mounted) return;
            setState(
              () => _quizzes = [
                for (final q in jsonList(v))
                  Quiz((q as Map).cast<String, dynamic>()),
              ],
            );
          })
          .catchError((Object e) {
            if (mounted) setState(() => _quizError = e);
          });
    }
  }

  /// Wide windows drag sideways out of the list (vertical moves scroll);
  /// phones lift an item with a long press.
  Widget _drag(StudyAsset asset, IconData icon, Widget child) {
    final feedback = _AssetChip(icon: icon, label: asset.title);
    final placeholder = Opacity(opacity: .35, child: child);
    return widget.side
        ? Draggable<StudyAsset>(
            data: asset,
            affinity: Axis.horizontal,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedback,
            childWhenDragging: placeholder,
            child: child,
          )
        : LongPressDraggable<StudyAsset>(
            data: asset,
            delay: const Duration(milliseconds: 280),
            hapticFeedbackOnStart: true,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: feedback,
            childWhenDragging: placeholder,
            child: child,
          );
  }

  Widget _place(StudyAsset asset) => IconButton(
    tooltip: l10n.studyShelfPlace,
    visualDensity: VisualDensity.compact,
    onPressed: () => widget.place(asset),
    icon: const Icon(Icons.add_rounded, size: 20),
  );

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final labels = {
      ShelfTab.transcript: (
        l10n.studyShelfTranscript,
        Icons.subtitles_outlined,
      ),
      ShelfTab.files: (l10n.studyShelfFiles, Icons.folder_copy_outlined),
      ShelfTab.practice: (l10n.studyShelfPractice, Icons.quiz_outlined),
      ShelfTab.notes: (l10n.studyShelfNotes, Icons.sticky_note_2_outlined),
      ShelfTab.threads: (l10n.studyShelfThreads, Icons.forum_outlined),
    };
    return GlassSurface(
      depth: GlassDepth.panel,
      radius: Corners.xl,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.xs, 0),
            child: Row(
              children: [
                Expanded(child: Text(l10n.studyShelf, style: tt.titleMedium)),
                IconButton(
                  tooltip: l10n.studyShelfPanel,
                  onPressed: widget.openPanel,
                  icon: const Icon(Icons.view_sidebar_outlined, size: 20),
                ),
                IconButton(
                  tooltip: l10n.commonClose,
                  onPressed: () => widget.select(null),
                  icon: const Icon(Icons.close_rounded, size: 20),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: Text(
              widget.side ? l10n.studyShelfHint : l10n.studyShelfHintTouch,
              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.md,
              Space.md,
              Space.sm,
            ),
            // Five sections side by side, styled like the navigation dock.
            child: Row(
              children: [
                for (final MapEntry(key: tab, value: (label, icon))
                    in labels.entries)
                  Expanded(
                    child: Semantics(
                      selected: widget.tab == tab,
                      button: true,
                      child: InkResponse(
                        key: ValueKey('study-shelf-${tab.name}'),
                        radius: 28,
                        onTap: () => widget.select(tab),
                        child: Column(
                          children: [
                            AnimatedContainer(
                              duration: Motion.durationOf(
                                context,
                                Motion.short4,
                              ),
                              curve: Motion.emphasized,
                              width: 48,
                              height: 30,
                              decoration: ShapeDecoration(
                                color: widget.tab == tab
                                    ? cs.secondaryContainer
                                    : Colors.transparent,
                                shape: const StadiumBorder(),
                              ),
                              child: Icon(
                                icon,
                                size: 20,
                                color: widget.tab == tab
                                    ? cs.onSecondaryContainer
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: Space.xxs),
                            Text(
                              label,
                              style: tt.labelSmall?.copyWith(
                                color: widget.tab == tab
                                    ? cs.onSurface
                                    : cs.onSurfaceVariant,
                                fontWeight: widget.tab == tab
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: Motion.durationOf(context, Motion.short4),
              child: KeyedSubtree(
                key: ValueKey(widget.tab),
                child: switch (widget.tab) {
                  ShelfTab.transcript => _transcriptList(context),
                  ShelfTab.files => _fileStacks(context),
                  ShelfTab.practice => _practiceList(context),
                  ShelfTab.notes => _noteList(context),
                  ShelfTab.threads => _threadList(context),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _empty(String text, {VoidCallback? retry}) {
    final tt = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Space.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: tt.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (retry != null)
              TextButton(onPressed: retry, child: Text(l10n.commonRetry)),
          ],
        ),
      ),
    );
  }

  Widget _transcriptList(BuildContext context) {
    final segments = ctl.segments;
    if (segments.isEmpty) return _empty(l10n.studyShelfNoTranscript);
    final chapters = ctl.chapters;
    // Chapter headers interleave with their lines.
    final rows = <Object>[];
    var c = 0;
    for (final s in segments) {
      while (c < chapters.length && chapters[c].startMs <= s.startMs) {
        rows.add(chapters[c++]);
      }
      rows.add(s);
    }
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Stack(
      children: [
        ValueListenableBuilder<Duration>(
          valueListenable: ctl.position,
          builder: (context, position, _) {
            final now = ctl.segmentAt(position.inMilliseconds);
            return ListView.builder(
              controller: _transcript,
              padding: const EdgeInsets.fromLTRB(
                Space.sm,
                0,
                Space.sm,
                Space.huge,
              ),
              itemCount: rows.length,
              itemBuilder: (context, i) {
                final row = rows[i];
                if (row is Chapter) {
                  final inside = [
                    for (final s in segments)
                      if (s.startMs >= row.startMs &&
                          (row.endMs <= 0 || s.startMs < row.endMs))
                        s,
                  ];
                  final asset = StudyAsset('segments', row.title, data: inside);
                  return _drag(
                    asset,
                    Icons.segment_rounded,
                    ListTile(
                      dense: true,
                      contentPadding: const EdgeInsets.only(
                        left: Space.sm,
                        right: Space.xxs,
                      ),
                      title: Text(
                        row.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: tt.titleSmall,
                      ),
                      subtitle: Text(
                        l10n.studyShelfChapterLines(inside.length),
                        style: tt.labelSmall,
                      ),
                      trailing: inside.isEmpty ? null : _place(asset),
                    ),
                  );
                }
                final s = row as Segment;
                final playing = segments.indexOf(s) == now;
                final asset = StudyAsset(
                  'segments',
                  s.text,
                  data: [s],
                  size: const Size(420, 220),
                );
                return _drag(
                  asset,
                  Icons.subtitles_outlined,
                  Material(
                    key: playing ? _nowKey : null,
                    color: playing ? cs.secondaryContainer : Colors.transparent,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: BorderRadius.circular(Corners.md),
                    ),
                    child: InkWell(
                      customBorder: RoundedSuperellipseBorder(
                        borderRadius: BorderRadius.circular(Corners.md),
                      ),
                      onTap: () => ctl.openCitedTime(s.startMs),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.sm,
                          Space.sm,
                          Space.xxs,
                          Space.sm,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: 48,
                              child: Text(
                                fmtClock(s.startMs),
                                style: tt.labelMedium?.copyWith(
                                  color: cs.primary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                s.text,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: tt.bodyMedium?.copyWith(
                                  color: playing
                                      ? cs.onSecondaryContainer
                                      : cs.onSurface,
                                  height: 1.45,
                                ),
                              ),
                            ),
                            _place(asset),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            );
          },
        ),
        Positioned(
          right: Space.md,
          bottom: Space.md,
          child: FloatingActionButton.small(
            heroTag: null,
            tooltip: l10n.studyShelfNow,
            onPressed: () {
              final row = _nowKey.currentContext;
              if (row != null) {
                Scrollable.ensureVisible(
                  row,
                  alignment: .3,
                  duration: Motion.medium2,
                  curve: Motion.emphasized,
                );
                return;
              }
              final i = rows.indexOf(
                segments[math.max(
                  0,
                  ctl.segmentAt(ctl.position.value.inMilliseconds),
                )],
              );
              _transcript.jumpTo(
                (i * 64.0).clamp(0, _transcript.position.maxScrollExtent),
              );
            },
            child: const Icon(Icons.my_location_rounded),
          ),
        ),
      ],
    );
  }

  Widget _fileStacks(BuildContext context) {
    if (ctl.lecture?.courseId == null) return _empty(l10n.studyShelfNoCourse);
    if (_filesError != null) {
      return _empty(
        l10n.studyShelfLoadFailed('$_filesError'),
        retry: () => setState(() {
          _filesError = null;
          _load();
        }),
      );
    }
    final files = _files;
    if (files == null) return const Center(child: CircularProgressIndicator());
    if (files.isEmpty) return _empty(l10n.studyShelfNoFiles);
    // This lecture's files first, then one stack per kind of material.
    final groups = <String, List<Map>>{};
    for (final f in files) {
      final key = f['lecture_id'] == ctl.lectureId
          ? l10n.studyShelfThisLecture
          : '${f['category'] ?? ''}'.isEmpty
          ? l10n.studyShelfFiles
          : '${f['category']}';
      (groups[key] ??= []).add(f);
    }
    final open = _openGroup;
    if (open != null && groups[open] != null) {
      return _openStack(context, open, groups[open]!);
    }
    return GridView.extent(
      maxCrossAxisExtent: 160,
      childAspectRatio: .86,
      padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.lg),
      mainAxisSpacing: Space.md,
      crossAxisSpacing: Space.md,
      children: [
        for (final MapEntry(:key, :value) in groups.entries)
          ShelfFileFan(
            key: ValueKey('study-fan-$key'),
            label: key,
            files: value,
            onOpen: () => setState(() => _openGroup = key),
            drag: (f, child) => _fileDrag(f, child),
          ),
      ],
    );
  }

  Widget _fileDrag(Map f, Widget child) {
    final supported = _studyImportable.contains('${f['file_type']}');
    if (!supported) {
      return Tooltip(
        message: l10n.studyShelfUnsupported,
        child: Opacity(opacity: .45, child: child),
      );
    }
    return _drag(
      StudyAsset(
        'file',
        '${f['name']}',
        data: '${f['path']}',
        size: const Size(320, 420),
      ),
      Icons.description_outlined,
      child,
    );
  }

  Widget _openStack(BuildContext context, String label, List<Map> files) {
    final tt = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.sm),
          child: Row(
            children: [
              IconButton(
                tooltip: l10n.studyShelfBack,
                onPressed: () => setState(() => _openGroup = null),
                icon: const Icon(Icons.arrow_back_rounded, size: 20),
              ),
              Expanded(
                child: Text(
                  label,
                  style: tt.titleSmall,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                l10n.studyShelfFilesCount(files.length),
                style: tt.labelSmall,
              ),
              const SizedBox(width: Space.md),
            ],
          ),
        ),
        Expanded(
          child: GridView.extent(
            maxCrossAxisExtent: 100,
            childAspectRatio: .62,
            padding: const EdgeInsets.fromLTRB(
              Space.md,
              Space.sm,
              Space.md,
              Space.lg,
            ),
            mainAxisSpacing: Space.md,
            crossAxisSpacing: Space.sm,
            children: [
              for (final f in files)
                _fileDrag(
                  f,
                  InkWell(
                    borderRadius: BorderRadius.circular(Corners.md),
                    onTap: _studyImportable.contains('${f['file_type']}')
                        ? () => widget.place(
                            StudyAsset(
                              'file',
                              '${f['name']}',
                              data: '${f['path']}',
                            ),
                          )
                        : null,
                    child: Column(
                      children: [
                        ShelfFileTile(file: f),
                        const SizedBox(height: Space.xs),
                        Text(
                          '${f['name']}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: tt.labelSmall,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _practiceList(BuildContext context) {
    if (_quizError != null) {
      return _empty(
        l10n.studyShelfLoadFailed('$_quizError'),
        retry: () => setState(() {
          _quizError = null;
          _load();
        }),
      );
    }
    final quizzes = _quizzes;
    if (quizzes == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (quizzes.isEmpty) return _empty(l10n.studyShelfNoPractice);
    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.lg),
      children: [
        for (final q in quizzes)
          _drag(
            StudyAsset('quiz', q.title, data: q.id, size: const Size(520, 560)),
            Icons.quiz_outlined,
            ListTile(
              leading: const Icon(Icons.quiz_outlined),
              title: Text(
                q.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                q.meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: _place(StudyAsset('quiz', q.title, data: q.id)),
            ),
          ),
      ],
    );
  }

  Widget _noteList(BuildContext context) {
    final notes = ctl.notes;
    if (notes.isEmpty) return _empty(l10n.studyShelfNoNotes);
    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.lg),
      children: [
        for (final n in notes)
          _drag(
            StudyAsset(
              'note',
              n.title.isEmpty ? l10n.studyShelfNotes : n.title,
              data: n.id,
              size: const Size(480, 420),
            ),
            Icons.sticky_note_2_outlined,
            ListTile(
              leading: const Icon(Icons.sticky_note_2_outlined),
              title: Text(
                n.title.isEmpty ? l10n.studyShelfNotes : n.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                n.body.replaceAll(RegExp(r'\s+'), ' '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: _place(StudyAsset('note', n.title, data: n.id)),
            ),
          ),
      ],
    );
  }

  Widget _threadList(BuildContext context) {
    const fresh = StudyAsset('new-thread', '', size: Size(300, 200));
    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.lg),
      children: [
        _drag(
          StudyAsset('new-thread', l10n.studyThreadNew, size: fresh.size),
          Icons.add_comment_outlined,
          ListTile(
            leading: const Icon(Icons.add_comment_outlined),
            title: Text(l10n.studyThreadNew),
            subtitle: Text(l10n.studyShelfThreadHint),
            trailing: _place(fresh),
          ),
        ),
        for (final t in widget.threads)
          _drag(
            StudyAsset('thread', t.title, data: t.id, size: t.rect.size),
            Icons.forum_outlined,
            ListTile(
              leading: Icon(
                Icons.forum_outlined,
                color: t.id == widget.active
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
              title: Text(t.title),
              subtitle: Text(
                l10n.studyThreadTurns(
                  widget.summary[t.id]?['turns'] as int? ?? 0,
                ),
              ),
              onTap: () => widget.activate(t.id),
            ),
          ),
      ],
    );
  }
}

/// File types the canvas can import (mirrors the importer's accepted types).
const _studyImportable = {
  'pdf',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'webp',
  'txt',
  'md',
  'markdown',
  'svg',
  'html',
  'mp4',
  'mov',
  'm4v',
  'webm',
  'mkv',
};

/// A stack of up to five files fanned like paper in a hand. Hovering opens
/// the fan and lifts the file under the pointer; that file drags straight
/// onto the canvas. Tapping the stack lays all its files out.
