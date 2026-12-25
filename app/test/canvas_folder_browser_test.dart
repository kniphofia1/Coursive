import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:coursive/core/api.dart';
import 'package:coursive/features/library/canvas_folder_browser.dart';
import 'package:coursive/features/library/folder_previews.dart';
import 'package:coursive/features/library/markdown_material.dart';
import 'package:coursive/features/library/material_entry.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class FolderApi extends Api {
  FolderApi() : super('', '');
  final changes = StreamController<Map<String, dynamic>>.broadcast();
  final originals = <String, List<int>>{};

  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) => changes.stream;

  @override
  Future<Map> listCanvasFolder(
    String id, [
    String path = '',
    String query = '',
  ]) async => {
    'library_dir': 'notebooks/example/materials',
    'items': [
      for (final rel in originals.keys)
        if (rel.contains(query)) {'path': rel, 'directory': false},
    ],
  };

  @override
  Future<dynamic> uploadCanvasFile(
    String id,
    String path,
    Stream<List<int>> bytes,
    int length,
  ) async {
    originals[path] = await bytes.expand((s) => s).toList();
    changes.add({'type': 'canvas_folder_changed'});
  }

  @override
  Future<Map> moveCanvasFile(String id, String path, String to) async {
    originals[to] = originals.remove(path)!;
    changes.add({'type': 'canvas_folder_changed'});
    return {'path': to};
  }

}

/// A course folder: lecture, notes and recordings folders over loose files.
class TreeApi extends FolderApi {
  final tree = <String, List<Map>>{
    '': [
      {'path': '2026-09-16第1-3节-4824b79c7e60', 'directory': true},
      {'path': 'notes', 'directory': true},
      {'path': '录像', 'directory': true},
      {'path': 'worker.py', 'directory': false, 'size': 2048},
      {'path': 'handout.pdf', 'directory': false, 'size': 3 << 20},
    ],
    'notes': [
      {'path': 'notes/复习-20261013-3c1310b818a5.md', 'directory': false, 'size': 64},
    ],
    'frames': [
      for (var i = 1; i <= 5; i++)
        {'path': 'frames/000$i.jpg', 'directory': false, 'size': 1024},
      {'path': 'frames/transcript.srt', 'directory': false, 'size': 10},
    ],
    '录像': [
      {'path': '录像/week1.mp4', 'directory': false, 'size': 1 << 30},
    ],
  };

  @override
  Future<Map> listCanvasFolder(
    String id, [
    String path = '',
    String query = '',
  ]) async => {
    'library_dir': 'spaces/os/materials',
    'items': tree[path] ?? const [],
  };

  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async => [
    if (path == '/api/notes')
      {'id': 'n1', 'path': 'spaces/os/materials/notes/复习-20261013-3c1310b818a5.md'},
  ];

  @override
  Future<Uint8List> studyImageBytes(String rel) async {
    expect(rel, 'spaces/os/materials/worker.py');
    return utf8.encode('print("hello")');
  }
}

void main() {
  test('kinds come from folder roles and extensions', () {
    MaterialKind kind(String rel, [bool dir = false]) =>
        MaterialKind.of(rel, directory: dir);
    expect(kind('2026-09-16第1-3节-4824b79c7e60', true), MaterialKind.lecture);
    expect(kind('课件', true), MaterialKind.slides);
    expect(kind('Homework', true), MaterialKind.assignments);
    expect(kind('notes', true), MaterialKind.notes);
    expect(kind('Recordings', true), MaterialKind.recordings);
    expect(kind('misc', true), MaterialKind.folder);
    expect(kind('examples', true), MaterialKind.folder);
    expect(kind('keynote', true), MaterialKind.folder);
    expect(kind('Exam 2', true), MaterialKind.assignments);
    expect(kind('a/b.PDF'), MaterialKind.pdf);
    expect(kind('slides.pptx'), MaterialKind.presentation);
    expect(kind('0001_t00-00-00.jpg'), MaterialKind.image);
    expect(kind('transcript.srt'), MaterialKind.subtitles);
    expect(kind('summary.md'), MaterialKind.note);
    expect(kind('unknown.bin'), MaterialKind.other);
    expect(
      materialDisplayName('notes/海洋沉积总结-20261013-3c1310b818a5.md'),
      '海洋沉积总结.md',
    );
    expect(materialDisplayName('2026-09-16第1-3节-4824b79c7e60'), '2026-09-16第1-3节');
    expect(materialDisplayName('paper.pdf'), 'paper.pdf');
  });

  testWidgets(
    'folders show their role, breadcrumbs and back climb out, text opens in the app',
    (t) async {
      final api = TreeApi();
      addTearDown(api.changes.close);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CanvasFolderBrowser(
              api: api,
              canvas: 'space:os',
              libraryRoot: null,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('2026-09-16第1-3节'), findsOneWidget);
      for (final label in [
        l10n.folderKindLecture,
        l10n.folderKindNotes,
      ]) {
        expect(find.text(label), findsOneWidget);
      }
      MaterialKind badge(String rel) => t
          .widget<MaterialBadge>(
            find.descendant(
              of: find.byKey(ValueKey('material-entry-$rel')),
              matching: find.byType(MaterialBadge),
            ),
          )
          .kind;
      expect(badge('handout.pdf'), MaterialKind.pdf);
      expect(badge('录像'), MaterialKind.recordings);
      expect(find.text('PDF · 3.0 MB'), findsOneWidget);
      expect(find.byTooltip(l10n.folderUp), findsNothing);

      await t.tap(find.text('录像'));
      await t.pumpAndSettle();
      expect(find.text('week1.mp4'), findsOneWidget);
      expect(find.text(l10n.folderAll), findsOneWidget);
      await t.tap(find.byTooltip(l10n.folderUp));
      await t.pumpAndSettle();
      expect(find.text('handout.pdf'), findsOneWidget);

      await t.tap(find.text('录像'));
      await t.pumpAndSettle();
      // System back leaves the subfolder, not the page holding the browser.
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('handout.pdf'), findsOneWidget);
      await t.tap(find.text('录像'));
      await t.pumpAndSettle();
      await t.tap(find.text(l10n.folderAll));
      await t.pumpAndSettle();
      expect(find.text('handout.pdf'), findsOneWidget);

      await t.tap(find.text('worker.py'));
      await t.pumpAndSettle();
      expect(find.byType(FolderTextPage), findsOneWidget);
      expect(find.text('print("hello")'), findsOneWidget);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.byType(FolderTextPage), findsNothing);
      expect(find.text('handout.pdf'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'batch drop, rename in the library, and place from the live drawer',
    (t) async {
      final api = FolderApi();
      addTearDown(api.changes.close);
      final placed = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Row(
              children: [
                Expanded(
                  child: CanvasFolderBrowser(
                    api: api,
                    canvas: 'main',
                    libraryRoot: null,
                  ),
                ),
                Expanded(
                  child: CanvasFolderBrowser(
                    api: api,
                    canvas: 'mid',
                    libraryRoot: null,
                    onPlace: placed.add,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final drop = t.widget<DropTarget>(find.byType(DropTarget).first);
      drop.onDragDone!(
        DropDoneDetails(
          files: [
            for (final name in [
              'draft.md',
              'worker.py',
              'lecture.mp4',
              'handout.pdf',
            ])
              DropItemFile.fromData(Uint8List.fromList([1, 2, 3]), path: name),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      await t.pumpAndSettle();
      expect(placed, isEmpty);
      final row = find.byKey(const ValueKey('material-entry-draft.md'));
      expect(row, findsNWidgets(2));
      await t.tap(
        find.descendant(
          of: row.first,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(
        find.byWidgetPredicate(
          (w) => w is PopupMenuItem<String> && w.value == 'move',
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        'revised.md',
      );
      await t.tap(find.byType(FilledButton));
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 250));
      final revised = find.byKey(const ValueKey('material-entry-revised.md'));
      expect(row, findsNothing);
      expect(revised, findsNWidgets(2));
      expect(api.originals['revised.md'], [1, 2, 3]);
      await t.tap(
        find.descendant(
          of: revised.last,
          matching: find.byType(PopupMenuButton<String>),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(
        find.byWidgetPredicate(
          (w) => w is PopupMenuItem<String> && w.value == 'place',
        ),
      );
      await t.pumpAndSettle();
      expect(placed, ['revised.md']);
      await t.pumpWidget(const SizedBox());
    },
  );


  testWidgets('slide captures form a gallery whose tiles open actions on a long press', (t) async {
    final api = TreeApi();
    addTearDown(api.changes.close);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CanvasFolderBrowser(
            api: api,
            canvas: 'space:os',
            libraryRoot: null,
            initialDirectory: 'frames',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('${l10n.folderImages} · 5'), findsOneWidget);
    expect(find.text('${l10n.folderFiles} · 1'), findsOneWidget);
    await t.longPress(find.byKey(const ValueKey('material-entry-frames/0001.jpg')));
    await t.pumpAndSettle();
    expect(
      find.byWidgetPredicate((w) => w is PopupMenuItem<String> && w.value == 'move'),
      findsOneWidget,
    );
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('a library note in the folder opens in the note page and returns', (t) async {
    final api = TreeApi();
    addTearDown(api.changes.close);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CanvasFolderBrowser(
            api: api,
            canvas: 'space:os',
            libraryRoot: null,
            initialDirectory: 'notes',
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('复习.md'), findsOneWidget);
    await t.tap(find.text('复习.md'));
    await t.pumpAndSettle();
    expect(
      t.widget<MarkdownMaterialPage>(find.byType(MarkdownMaterialPage)).noteId,
      'n1',
    );
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('复习.md'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
