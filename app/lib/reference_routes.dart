import 'core/api.dart' show errorText;
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/app_state.dart';


import 'core/study_reference.dart';
import 'widgets/coursive_markdown.dart' show openLibraryFile;
import 'features/player/player_page.dart';
import 'features/practice/inline_practice.dart';
import 'features/library/markdown_material.dart';
import 'features/library/markdown_focus_reader.dart';
import 'features/library/canvas_navigation.dart';
import 'features/courses/course_page.dart';
import 'features/materials/materials_page.dart';

/// Opens a reference where no supporting pane exists (chat, player panel):
/// timestamps seek, slides and courseware open in a sheet, lectures in the
/// player and library files in the viewer or the system's app.
void routeReference(
  BuildContext context,
  CoursiveRef ref, {
  String lectureId = '',
  void Function(TimeRef)? onSeek,
  void Function(String, int)? onPlay,
}) {
  if (ref is LectureRef) {
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(builder: (_) => PlayerPage(lectureId: ref.lectureId)),
    );
    return;
  }
  if (ref is NoteRef) {
    Navigator.of(
      context,
      rootNavigator: true,
    ).push(MaterialPageRoute(builder: (_) => MarkdownMaterialPage.note(ref.noteId)));
    return;
  }
  if (ref is LibraryRef){_openLibraryLink(context,ref.uri);return;}
  if (ref is CanvasRef) {
    _openLibraryLink(context,ref.external);
    return;
  }
  if (ref is FileRef) {
    final citation = ref.citation;
    if (citation == null) {
      openLibraryFile(context, ref.path);
    } else {
      final source = context.read<AppState>().api.get('/api/desk-bridge/material-citation',citation);
      showDialog<void>(context:context,builder:(ctx) => AlertDialog(
        title: Text(ref.path),
        content: SizedBox(width:700,child:FutureBuilder<dynamic>(future:source,builder:(ctx,snapshot){
          if(snapshot.hasError) return SelectableText(errorText(snapshot.error!));
          if(!snapshot.hasData) return const Center(child:CircularProgressIndicator());
          final data=snapshot.data as Map;
          return SingleChildScrollView(child:Column(mainAxisSize: MainAxisSize.min, children:[
            if(data['data'] case final String png) Image.memory(base64Decode(png)),
            SelectableText(data['text'] as String? ?? ''),
          ]));
        })),
        actions:[TextButton(onPressed:()=>Navigator.pop(ctx),child:Text(MaterialLocalizations.of(ctx).closeButtonLabel))],
      ));
    }
    return;
  }
  if (ref is TimeRef && ref.quote == null) {
    if (onSeek != null) {
      onSeek(ref);
    } else {
      seekOrOpen(
        context,
        ref.lectureId.isNotEmpty ? ref.lectureId : lectureId,
        ref.seconds,
      );
    }
    return;
  }
  showModalBottomSheet(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 720),
    builder: (sheet) => FractionallySizedBox(
      heightFactor: 0.85,
      child: SourcePane(
        ref: ref,
        lectureId: lectureId,
        onPlay: onPlay == null
            ? null
            : (id, ms) {
                Navigator.pop(sheet);
                onPlay(id, ms);
              },
      ),
    ),
  );
}


Future<void> _openLibraryLink(BuildContext context, Uri uri) async {
  if (uri.host == 'quiz') {
    await showModalBottomSheet<void>(
      context: context, useRootNavigator: true, useSafeArea:true, isScrollControlled:true,
      builder:(sheet)=>FractionallySizedBox(heightFactor:.85,child:InlinePractice(
        quizId:uri.pathSegments.single, initialItem: int.tryParse(uri.queryParameters['q'] ?? '') ?? 0,
        onClose:()=>Navigator.pop(sheet),
      )),
    );
    return;
  }
  final api = context.read<AppState>().api;
  try {
    final target = await api.resolveLibraryLink(uri);
    if (!context.mounted) return;
    final q = Uri.parse(target['uri'] as String).queryParameters;
    final lecture = target['lectureId'] as String?;
    final start = int.tryParse(q['start_ms'] ?? '');
    final page = int.tryParse(q['page'] ?? '');
    final navigator = Navigator.of(context, rootNavigator: true);
    if (lecture != null && start != null) {
      await navigator.push(MaterialPageRoute<void>(
        builder: (_) => PlayerPage(lectureId: lecture, startMs:start),
      ));
      return;
    }
    switch (target['kind']) {
      case 'canvas':
        final metadata = await api.canvasSummary(target['canvasId'] as String);
        final object = target['objectId'] as String?;
        if (context.mounted) {
          await openCanvasSummary(context, metadata,
          initialCardId: q['ink'] == '1' ? 'ink/$object' :
              object != null && (q.containsKey('page')||q.containsKey('t'))
                  ? (target['uri'] as String) : object);
        }
      case 'material':
        final path = target['path'] as String;
        if (lecture != null && page != null && page > 0) {
          routeReference(context, CoursewareRef(lecture,path,'',page:page));
        } else {
          await openLibraryFile(context, path);
        }
      case 'space':
        final course = target['courseId'] as String?;
        await navigator.push(MaterialPageRoute<void>(builder: (_) =>
          course==null ? const MaterialsPage() : CoursePage(courseId:course)));
    }
  } catch (e) {
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(errorText(e))));
  }
}
