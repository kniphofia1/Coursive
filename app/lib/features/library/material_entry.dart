import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/organic_shapes.dart';

/// What a material folder entry is, judged from its name: folders by the
/// role their name gives them, files by extension.
enum MaterialKind {
  folder(Icons.folder_rounded, OrganicShape.squircle, null, isFolder: true),
  lecture(Icons.co_present_rounded, OrganicShape.squircle, null, isFolder: true),
  notes(Icons.edit_note_rounded, OrganicShape.squircle, 150, isFolder: true),
  recordings(Icons.video_library_rounded, OrganicShape.squircle, 285, isFolder: true),
  slides(Icons.slideshow_rounded, OrganicShape.squircle, 35, isFolder: true),
  assignments(Icons.assignment_rounded, OrganicShape.squircle, null, isFolder: true),
  canvas(Icons.gesture_rounded, OrganicShape.cookie9, null),
  pdf(Icons.picture_as_pdf_rounded, OrganicShape.cookie4, 12),
  presentation(Icons.slideshow_rounded, OrganicShape.cookie6, 35),
  document(Icons.description_rounded, OrganicShape.pebble, 225),
  sheet(Icons.table_chart_rounded, OrganicShape.pebble, 135),
  note(Icons.edit_note_rounded, OrganicShape.clover4, 150),
  text(Icons.notes_rounded, OrganicShape.pebble, null),
  subtitles(Icons.subtitles_rounded, OrganicShape.pill, null),
  video(Icons.movie_rounded, OrganicShape.pill, 285),
  audio(Icons.graphic_eq_rounded, OrganicShape.softBurst, 330),
  image(Icons.image_rounded, OrganicShape.flower, 60),
  archive(Icons.folder_zip_rounded, OrganicShape.gem, null),
  code(Icons.code_rounded, OrganicShape.pebble, 255),
  data(Icons.data_object_rounded, OrganicShape.pebble, null),
  other(Icons.insert_drive_file_rounded, OrganicShape.pebble, null);

  const MaterialKind(this.icon, this.shape, this.hue, {this.isFolder = false});
  final IconData icon;
  final OrganicShape shape;

  /// A seed hue for kinds people look for by colour; the rest use the
  /// theme's own roles.
  final int? hue;
  final bool isFolder;

  static MaterialKind of(String rel, {bool directory = false}) {
    final name = path.posix.basename(rel).toLowerCase();
    if (directory) {
      if (_notes.hasMatch(name)) return notes;
      if (_recordings.hasMatch(name)) return recordings;
      if (_slides.hasMatch(name)) return slides;
      if (_assignments.hasMatch(name)) return assignments;
      if (_lecture.hasMatch(name)) return lecture;
      return folder;
    }
    return switch (path.posix.extension(name)) {
      '.pdf' => pdf,
      '.ppt' || '.pptx' || '.key' || '.odp' => presentation,
      '.doc' || '.docx' || '.odt' || '.rtf' || '.pages' => document,
      '.xls' || '.xlsx' || '.csv' || '.ods' || '.numbers' => sheet,
      '.md' || '.markdown' => note,
      '.txt' || '.log' => text,
      '.srt' || '.vtt' || '.ass' => subtitles,
      '.mp4' || '.mov' || '.mkv' || '.webm' || '.avi' || '.m4v' => video,
      '.mp3' || '.m4a' || '.wav' || '.flac' || '.aac' || '.ogg' || '.opus' => audio,
      '.png' || '.jpg' || '.jpeg' || '.gif' || '.webp' || '.bmp' || '.heic' => image,
      '.zip' || '.rar' || '.7z' || '.tar' || '.gz' => archive,
      '.py' || '.ipynb' || '.dart' || '.js' || '.ts' || '.c' || '.cpp' || '.h' || '.java' || '.go' || '.rs' || '.m' || '.r' || '.sh' => code,
      '.json' || '.yaml' || '.yml' || '.xml' || '.toml' => data,
      _ => other,
    };
  }

  // Chinese roles match anywhere in a name; English ones only as whole
  // words, so "examples" is not an exam.
  static final _notes = RegExp(r'笔记|\bnotes?\b');
  static final _recordings = RegExp(r'录像|录播|视频|\b(recordings?|videos?)\b');
  static final _slides = RegExp(r'课件|讲义|\b(slides?|courseware|ppts?)\b');
  static final _assignments = RegExp(r'作业|考试|测验|试卷|\b(homeworks?|assignments?|exams?|quiz(zes)?)\b');

  /// Dated or numbered folders hold one lecture each.
  static final _lecture = RegExp(r'^\d{4}-\d{2}-\d{2}|第.+[节讲课周]|^(lecture|week|lec)[\s_-]*\d');

  /// Text the app can show itself instead of handing to another app.
  bool get readable => this == note || this == text || this == subtitles || this == code || this == data;

  String get label => switch (this) {
    folder => l10n.folderKindFolder,
    lecture => l10n.folderKindLecture,
    notes => l10n.folderKindNotes,
    recordings => l10n.folderKindRecordings,
    slides => l10n.folderKindSlides,
    assignments => l10n.folderKindAssignments,
    canvas => l10n.fileKindCanvas,
    pdf => 'PDF',
    presentation => l10n.fileKindPresentation,
    document => l10n.fileKindDocument,
    sheet => l10n.fileKindSheet,
    note => l10n.fileKindNote,
    text => l10n.fileKindText,
    subtitles => l10n.fileKindSubtitles,
    video => l10n.fileKindVideo,
    audio => l10n.fileKindAudio,
    image => l10n.fileKindImage,
    archive => l10n.fileKindArchive,
    code => l10n.fileKindCode,
    data => l10n.fileKindData,
    other => l10n.fileKindOther,
  };

  ({Color container, Color on}) tones(ColorScheme cs) {
    final hue = this.hue;
    if (hue != null) {
      final s = _palette.putIfAbsent((hue, cs.brightness), () => ColorScheme.fromSeed(
        seedColor: HSLColor.fromAHSL(1, hue.toDouble(), .55, .5).toColor(),
        brightness: cs.brightness,
      ));
      return (container: s.primaryContainer, on: s.onPrimaryContainer);
    }
    return switch (this) {
      folder => (container: cs.secondaryContainer, on: cs.onSecondaryContainer),
      lecture || canvas => (container: cs.primaryContainer, on: cs.onPrimaryContainer),
      assignments => (container: cs.tertiaryContainer, on: cs.onTertiaryContainer),
      _ => (container: cs.surfaceContainerHighest, on: cs.onSurfaceVariant),
    };
  }

  static final _palette = <(int, Brightness), ColorScheme>{};
}

/// The name shown for an entry: allocation suffixes (`-3c1310b818a5`, or a
/// date and one) only keep paths unique and mean nothing to a reader.
String materialDisplayName(String rel) {
  final base = path.posix.basename(rel);
  final ext = path.posix.extension(base);
  final stem = base.substring(0, base.length - ext.length);
  final trimmed = stem.replaceFirst(_suffix, '');
  return trimmed.isEmpty ? base : '$trimmed$ext';
}

final _suffix = RegExp(r'-(\d{8}-)?[0-9a-f]{12}$');

/// `PDF · 2.4 MB`, or the kind alone for folders.
String materialMeta(MaterialKind kind, Map item, {String? place}) => [
  ?place,
  kind.label,
  if (!kind.isFolder && item['size'] is num) fmtBytes(item['size'] as num),
].join(' · ');

/// A kind's glyph: folders keep a folder silhouette with their role inside,
/// files sit in the organic shape of their kind.
class MaterialBadge extends StatelessWidget {
  const MaterialBadge({super.key, required this.kind, this.size = 44, this.selected = false});
  final MaterialKind kind;
  final double size;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = kind.tones(cs);
    final Widget glyph;
    if (selected) {
      glyph = Container(
        key: const ValueKey('selected'),
        width: size,
        height: size,
        decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
        child: Icon(Icons.check_rounded, size: size * .5, color: cs.onPrimary),
      );
    } else if (kind.isFolder) {
      glyph = SizedBox.square(
        key: ValueKey(kind),
        dimension: size,
        child: Stack(alignment: Alignment.center, children: [
          Icon(Icons.folder_rounded, size: size * 1.08, color: t.container),
          if (kind != MaterialKind.folder)
            Padding(
              padding: EdgeInsets.only(top: size * .14),
              child: Icon(kind.icon, size: size * .38, color: t.on),
            ),
        ]),
      );
    } else {
      glyph = CustomPaint(
        key: ValueKey(kind),
        painter: _ShapePainter(kind.shape, t.container),
        child: SizedBox.square(
          dimension: size,
          child: Icon(kind.icon, size: size * .48, color: t.on),
        ),
      );
    }
    return AnimatedSwitcher(
      duration: Motion.durationOf(context, Motion.short4),
      transitionBuilder: (child, a) => ScaleTransition(
        scale: Tween(begin: .6, end: 1.0).animate(CurvedAnimation(parent: a, curve: Motion.emphasized)),
        child: FadeTransition(opacity: a, child: child),
      ),
      child: glyph,
    );
  }
}

class _ShapePainter extends CustomPainter {
  _ShapePainter(this.shape, this.color);
  final OrganicShape shape;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(shapePath(shapeRadii(shape), Offset.zero & size), Paint()..color = color);

  @override
  bool shouldRepaint(_ShapePainter old) => old.shape != shape || old.color != color;
}

/// One file or folder in a list: badge, name, what it is, and its actions.
/// Tapping the badge selects when [onSelect] is given.
class MaterialEntryRow extends StatelessWidget {
  const MaterialEntryRow({
    super.key,
    required this.kind,
    required this.title,
    required this.meta,
    this.onTap,
    this.onSelect,
    this.selected = false,
    this.leading,
    this.trailing = const [],
    this.selectKey,
  });
  final MaterialKind kind;
  final String title, meta;
  final VoidCallback? onTap, onSelect;
  final bool selected;

  /// Replaces the badge, e.g. with a thumbnail.
  final Widget? leading;
  final List<Widget> trailing;
  final Key? selectKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    Widget badge = leading == null || selected
        ? MaterialBadge(kind: kind, selected: selected)
        : SizedBox.square(dimension: 44, child: leading);
    if (onSelect != null) {
      badge = Semantics(
        checked: selected,
        child: InkResponse(
          key: selectKey,
          onTap: onSelect,
          radius: 28,
          child: badge,
        ),
      );
    }
    return Material(
      color: selected ? cs.secondaryContainer.withValues(alpha: .55) : Colors.transparent,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.lg)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onSelect,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(Space.md, Space.sm, Space.xs, Space.sm),
            child: Row(children: [
              badge,
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodyLarge),
                    const SizedBox(height: Space.xxs),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              ...trailing,
            ]),
          ),
        ),
      ),
    );
  }
}
