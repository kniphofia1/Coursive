import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../../core/activity_tracker.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../core/study_reference.dart' show CoursiveRef;
import '../../widgets/md_reader.dart';
import '../../widgets/states.dart';

/// Opens a source from the full-screen reader's route.
typedef CoursewareReferenceOpener = void Function(
  BuildContext readerContext,
  CoursiveRef ref, {
  required String lectureId,
});

/// Loads a parsed courseware file's Markdown through daemon.
Future<(CoursewareFile, String)> loadParsedCourseware(
  Api api,
  String lectureId,
  String file,
) async {
  final list = jsonList(await api.get('/api/lectures/$lectureId/courseware'))
      .map((e) => CoursewareFile((e as Map).cast<String, dynamic>()));
  var f = list.where((x) => x.path == file || x.name == file).firstOrNull;
  if (f == null && file.isNotEmpty) {
    final aliases = jsonList(
      await api.get('/api/lectures/$lectureId/courseware', {
        'former_path': file,
      }),
    );
    if (aliases.length == 1) {
      f = CoursewareFile((aliases.single as Map).cast<String, dynamic>());
    }
  }
  if (f == null) throw Exception(l10n.coursewareGone);
  return readPreparedCourseware(api, f);
}

Future<(CoursewareFile, String)> readPreparedCourseware(
  Api api,
  CoursewareFile f,
) async {
  if (!f.parsed) throw Exception(l10n.coursewareNotParsed);
  final res = await http.get(Uri.parse(api.fileUrl(f.mdPath)));
  if (res.statusCode != 200) {
    throw Exception(l10n.coursewareReadFailed(res.statusCode));
  }
  return (f, utf8.decode(res.bodyBytes));
}

/// Full-window reader for a parsed courseware file, with contents and search.
Future<void> openCoursewareReader(
  BuildContext context,
  CoursewareFile file, {
  required String lectureId,
  required CoursewareReferenceOpener onRef,
  String query = '',
  Api? preparedBy,
}) => Navigator.of(context, rootNavigator: true).push(
  MaterialPageRoute(
    builder: (_) => _CoursewareReaderPage(
      file: file,
      lectureId: lectureId,
      query: query,
      onRef: onRef,
      preparedBy: preparedBy,
    ),
  ),
);

class _CoursewareReaderPage extends StatefulWidget {
  const _CoursewareReaderPage({
    required this.file,
    required this.lectureId,
    required this.query,
    required this.onRef,
    this.preparedBy,
  });

  final Api? preparedBy;
  final CoursewareFile file;
  final String lectureId, query;
  final CoursewareReferenceOpener onRef;

  @override
  State<_CoursewareReaderPage> createState() => _CoursewareReaderPageState();
}

class _CoursewareReaderPageState extends State<_CoursewareReaderPage> {
  late final _data = widget.preparedBy != null
      ? readPreparedCourseware(widget.preparedBy!, widget.file)
      : loadParsedCourseware(
          context.read<AppState>().api,
          widget.lectureId,
          widget.file.path,
        );
  final _reader = MdReaderController();
  bool _search = false;

  @override
  void dispose() {
    _reader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return ActivityRegion(
      kind: 'read',
      lectureId: widget.lectureId,
      child: FutureBuilder(
        future: _data,
        builder: (context, snap) {
          final d = snap.data;
          final doc = d == null ? null : MdDoc(d.$2);
          return LayoutBuilder(
            builder: (context, c) {
              final tocPane =
                  c.maxWidth >= 1040 && (doc?.headings.isNotEmpty ?? false);
              final parsedBy = l10n.coursewareParsedBy(
                widget.file.pages > 0
                    ? l10n.coursewarePages(widget.file.pages)
                    : '',
              );
              return Scaffold(
                appBar: AppBar(
                  title: Text(
                    widget.file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  actions: [
                    // On a phone the title needs the room; the logo keeps the credit.
                    Tooltip(
                      message: parsedBy,
                      child: Padding(
                        padding: const EdgeInsets.only(right: Space.sm),
                        child: Row(
                          children: [
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.asset(
                                'assets/brands/mineru.png',
                                width: 18,
                                height: 18,
                              ),
                            ),
                            if (!context.isCompact) ...[
                              const SizedBox(width: 6),
                              Text(
                                parsedBy,
                                style: tt.labelMedium?.copyWith(
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (doc != null) ...[
                      IconButton(
                        tooltip: l10n.commonFind,
                        isSelected: _search,
                        onPressed: () => setState(() => _search = !_search),
                        icon: const Icon(Icons.search_rounded),
                      ),
                      if (!tocPane && doc.headings.isNotEmpty)
                        IconButton(
                          tooltip: l10n.commonContents,
                          onPressed: () => showModalBottomSheet(
                            context: context,
                            showDragHandle: true,
                            builder: (s) => SizedBox(
                              height: MediaQuery.sizeOf(s).height * 0.6,
                              child: ReaderToc(
                                doc: doc,
                                controller: _reader,
                                onPicked: () => Navigator.pop(s),
                              ),
                            ),
                          ),
                          icon: const Icon(Icons.toc_rounded),
                        ),
                    ],
                    const SizedBox(width: Space.sm),
                  ],
                  bottom: doc == null
                      ? null
                      : PreferredSize(
                          preferredSize: const Size.fromHeight(2),
                          child: ListenableBuilder(
                            listenable: _reader,
                            builder: (_, _) => LinearProgressIndicator(
                              value: _reader.progress,
                              minHeight: 2,
                              backgroundColor: Colors.transparent,
                            ),
                          ),
                        ),
                ),
                body: snap.hasError
                    ? ErrorState(error: snap.error!)
                    : doc == null
                    ? const CenteredLoader()
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (tocPane)
                            SizedBox(
                              width: 280,
                              child: ReaderToc(doc: doc, controller: _reader),
                            ),
                          Expanded(
                            child: Column(
                              children: [
                                if (_search)
                                  ReaderSearchBar(
                                    doc: doc,
                                    controller: _reader,
                                    onClose: () =>
                                        setState(() => _search = false),
                                  ),
                                Expanded(
                                  child: MarkdownReader(
                                    doc: doc,
                                    controller: _reader,
                                    lectureId: widget.lectureId,
                                    baseDir: p.posix.dirname(d!.$1.mdPath),
                                    initialQuery: widget.query,
                                    onRef: (ref) => widget.onRef(
                                      context,
                                      ref,
                                      lectureId: widget.lectureId,
                                    ),
                                    maxWidth: 820,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
              );
            },
          );
        },
      ),
    );
  }
}

/// Text and Markdown attachments share the courseware reader's document,
/// search and selection behavior, without bookmarks or remote resource loads.
class CoursewarePreview extends StatefulWidget {
  const CoursewarePreview(this.text, {super.key});
  final String text;
  @override
  State<CoursewarePreview> createState() => _CoursewarePreviewState();
}

class _CoursewarePreviewState extends State<CoursewarePreview> {
  late final doc = MdDoc(widget.text);
  final controller = MdReaderController();
  bool search = false;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      if (search)
        ReaderSearchBar(
          doc: doc,
          controller: controller,
          onClose: () => setState(() => search = false),
        )
      else
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: IconButton(
            tooltip: l10n.studySearchPaper,
            onPressed: () => setState(() => search = true),
            icon: const Icon(Icons.search),
          ),
        ),
      Expanded(
        child: MarkdownReader(
          doc: doc,
          controller: controller,
          allowRemoteImages: false,
        ),
      ),
    ],
  );
}
