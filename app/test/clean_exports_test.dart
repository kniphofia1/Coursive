import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:coursive/core/atomic_output.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/features/export/bundle_exporter.dart';
import 'package:coursive/features/export/canvas_scene_renderer.dart';
import 'package:coursive/features/export/export_snapshot.dart';
import 'package:coursive/features/export/markdown_exporter.dart';
import 'package:coursive/features/export/unsaved_draft.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter_test/flutter_test.dart';

const pixel =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class _Api implements Api {
  Map<String, String>? last;
  @override
  String canvasPath(String id) => '/api/canvases/$id';
  @override
  Future<dynamic> studyCanvas(String id) async => {
    'revision': 2,
    'base_hash': 'same',
  };
  @override
  Future<int> download(
    String path,
    Map<String, String> query,
    File dest, {
    void Function(int)? onProgress,
  }) async {
    expect(path, '/api/canvases/focus/bundle');
    last = query;
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

StudyDocument sample() => StudyDocument()
  ..cards.addAll([
    StudyCard(
      id: 'b',
      layer: 'main',
      type: 'image',
      path: 'attachment',
      rect: const ui.Rect.fromLTWH(750, 0, 64, 64),
    ),
    StudyCard(
      id: 'a',
      layer: 'main',
      type: 'conversation',
      conversationId: 'thread',
      title: 'Memory',
      rect: const ui.Rect.fromLTWH(0, 100, 400, 192),
      text:
          '![img](data:image/png;base64,$pixel) [file](/Users/private/notes.md) https://example.org/learn',
      sources: [
        StudyAnchor(
          id: 'ref',
          objectId: 'sheet',
          kind: 'pdf',
          page: 3,
          quote: 'See also',
          materialId: 'sheet',
        ),
      ],
    ),
  ])
  ..connections.add(StudyConnection('edge', 'a', 'b', ''))
  ..strokes.add(
    StudyStroke(
      id: 'fresh',
      layer: 'main',
      width: 8,
      color: 0xff1066cc,
      points: const [
        InkPoint(ui.Offset(10, 307), .1),
        InkPoint(ui.Offset(124, 360), .8),
        InkPoint(ui.Offset(260, 310), 1),
      ],
    ),
  );

Future<ExportSnapshot> capture(StudyDocument d, {Set<String>? selection}) =>
    ExportSnapshot.capture(
      d,
      canvasId: 'opaque',
      title: 'Notes',
      selection: selection,
      asset: (_) async => base64Decode(pixel),
      conversation: (_) async => {
        'turns': [
          {'question': 'Why?', 'answer': 'Explanation'},
        ],
      },
    );
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  File target(String name) => File('${dir.path}/$name');
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('export-');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  test('Markdown uses topological order, deduplicated assets, sources and portable links', () async {
    final d = sample();
    final snapshot = await capture(d);
    expect(snapshot.cards.map((c) => c.id), ['a', 'b']);
    await const MarkdownExporter().write(snapshot, dir, 'Notes');
    final body = await target('Notes.md').readAsString();
    for (final s in [
      'Explanation',
      'Why?',
      'assets/',
      '[^1]: p. 3',
      'https://example.org/learn',
      'coursive://material/sheet',
    ]) {
      expect(body, contains(s));
    }
    for (final s in ['data:image', '/Users/', 'base64,']) {
      expect(body, isNot(contains(s)));
    }
    final assets = await Directory('${dir.path}/assets').list().toList();
    expect(assets, hasLength(2));
    for (final a in assets) {
      expect(a.path, matches(RegExp(r'/[a-f0-9]{64}\.(png|svg)$')));
    }
    final svg = await (assets.firstWhere(
      (a) => a.path.endsWith('.svg'),
    ) as File).readAsString();
    expect(svg, contains('<path'));
    expect((await capture(d, selection: {'a'})).strokes, isEmpty);
    d.connections.add(StudyConnection('cycle', 'b', 'a', ''));
    expect((await capture(d)).cards.map((c) => c.id), ['b', 'a']);
    expect(
      MarkdownExporter.portableText(
        r'C:\private\a http://localhost:1234/a?key=b /opt/user/local',
      ),
      '[local] [local] [local]',
    );
  });
  test(
    'PNG decodes across tiles and PDF retains vector strokes over two pages',
    () async {
      final renderer = CanvasSceneRenderer(await capture(sample()));
      await renderer.png(target('scene.png'));
      final codec = await ui.instantiateImageCodec(
        await target('scene.png').readAsBytes(),
      );
      final image = (await codec.getNextFrame()).image;
      expect(image.width, (renderer.bounds.width * 2).ceil());
      expect(image.height, (renderer.bounds.height * 2).ceil());
      final bytes = (await image.toByteData())!.buffer.asUint8List();
      expect(bytes.where((c) => c == 0x66).length, greaterThan(40));
      image.dispose();
      codec.dispose();
      expect(renderer.pages, hasLength(2));
      await renderer.pdf(target('scene.pdf'), compress: false);
      final pdf = latin1.decode(await target('scene.pdf').readAsBytes());
      expect(pdf.startsWith('%PDF-'), true);
      expect(RegExp(r'\d+(\.\d+)? w\s+').hasMatch(pdf), true);
      expect(RegExp(r'\d m\s+[\d.]+ [\d.]+ l\s+S').hasMatch(pdf), true);
    },
  );
  test('vector ink and Unicode extraction preserve Chinese, code, labels and page boundaries', () async {
    final doc = sample();
    final card = doc.cards.last;
    card.title = '中文标题 Study 42';
    card.conversationId = '';
    card.text = '中文正文段落可直接搜索。\n```\nprint(123)\n```';
    card.rect = const ui.Rect.fromLTWH(0, 0, 450, 160);
    doc.cards.add(
      StudyCard(
        id: 'long',
        layer: 'main',
        type: 'note',
        title: '跨页卡片',
        text: '第一行\n\n\n\n第二页测试',
        rect: const ui.Rect.fromLTWH(0, 900, 400, 350),
      ),
    );
    doc.connections.first
      ..showLabel = true
      ..label = '连线说明';
    doc.cards.first.title = 'No inferred caption';
    doc.cards.add(
      StudyCard(
        id: 'original',
        type: 'pdf',
        layer: 'main',
        path: 'original.png',
        text: '原页选区',
        textBoxes: const [
          {'start': 0, 'end': 4, 'x': .1, 'y': .25, 'w': .8, 'h': .2},
        ],
        rect: const ui.Rect.fromLTWH(0, 430, 160, 160),
      ),
    );
    final file = target('unicode.pdf');
    await CanvasSceneRenderer(await capture(doc)).pdf(file, compress: false);
    final raw = latin1.decode(await file.readAsBytes());
    expect(raw.contains('/ToUnicode'), isTrue);
    expect(raw.contains('3 Tr'), isTrue);
    expect(RegExp(r'\d m\s+[\d.]+ [\d.]+ l\s+S').hasMatch(raw), isTrue);
    final extraction = Platform.isMacOS
        ? await Process.run('/usr/bin/osascript', [
            '-l',
            'JavaScript',
            '-e',
            r'''
function run(args) {
 ObjC.import('PDFKit');
 let doc=$.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(args[0]));
 return ObjC.unwrap(doc.string);
}''',
            file.path,
          ])
        : await Process.run('pdftotext', ['-enc', 'UTF-8', file.path, '-']);
    expect(extraction.exitCode, 0, reason: extraction.stderr.toString());
    final text = extraction.stdout.toString();
    for (final sent in [
      '中文标题 Study 42',
      '中文正文段落可直接搜索。',
      'print(123)',
      '连线说明',
      '跨页卡片',
      '第一行',
      '第二页测试',
      '原页选区',
    ]) {
      expect(text, contains(sent));
      expect(sent.allMatches(text), hasLength(1));
    }
    expect(text, isNot(contains('attachment')));
    expect(text, isNot(contains('No inferred caption')));
  });
  test('rescue freezes RAM and failed disk publication retains the previous output', () async {
    final d = sample();
    final rescue = UnsavedDraft.capture(d);
    d.strokes.clear();
    expect(jsonDecode(rescue.json)['strokes'].single['id'], 'fresh');
    final file = await target('safe.pdf').writeAsString('previous');
    await expectLater(
      publishFile(file, (f) async {
        await f.writeAsString('partial');
        throw const FileSystemException();
      }),
      throwsA(isA<FileSystemException>()),
    );
    expect(await file.readAsString(), 'previous');
    expect(await dir.list().length, 1);
  });
  test(
    'bundle refuses drift and pins revision, hash and media to stream',
    () async {
      final api = _Api();
      final exporter = BundleExporter(api);
      await expectLater(
        exporter.write('focus', target('a'), saved: sample()),
        throwsFormatException,
      );
      expect(api.last, isNull);
      await exporter.write('focus', target('b'), media: true);
      expect(api.last, {'revision': '2', 'base': 'same', 'media': '1'});
    },
  );
}
