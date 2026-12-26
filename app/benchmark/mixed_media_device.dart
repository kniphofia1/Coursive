// Device benchmark entry point. The normal application never imports this file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'package:coursive/core/ink_curve.dart';
import 'package:coursive/core/workspace.dart';
import 'package:coursive/features/player/pdf_dock.dart';
import 'package:coursive/features/study_canvas/study_document.dart';

void main() => runProbe();

Future<void> runProbe({
  Future<void> Function(Directory, Map<String, dynamic>)? setup,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  final root = Platform.isAndroid
      ? (await getExternalStorageDirectory())!
      : Directory(
          Platform.environment['COURSIVE_BENCH_OUTPUT'] ??
              Directory.systemTemp.path,
        );
  await root.create(recursive: true);
  final report = <String, dynamic>{'platform': Platform.operatingSystem};
  try {
    if (setup != null) {
      try {
        await setup(root, report);
      } catch (e) {
        report['configurationError'] = e.runtimeType.toString();
      }
    }
    runApp(MaterialApp(home: _DeviceProbe(root, report)));
  } catch (e) {
    report['benchmark_error'] = e.runtimeType.toString();
    await File(path.join(root.path, 'mixed-media.json'))
        .writeAsString(jsonEncode(report));
  }
}

class _DeviceProbe extends StatefulWidget {
  const _DeviceProbe(this.root, this.report);
  final Directory root;
  final Map<String, dynamic> report;
  @override
  State<_DeviceProbe> createState() => _ProbeState();
}

class _ProbeState extends State<_DeviceProbe> {
  final player = Player();
  late final controller = VideoController(player);
  final doc = StudyDocument();
  Uint8List? page;
  int tick = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => run());
  }

  Future<void> run() async {
    final r = widget.report;
    Directory? temp;
    DockPDF? pdf;
    final frames = <ui.FrameTiming>[];
    void collect(List<ui.FrameTiming> batch) => frames.addAll(batch);
    try {
      final String lib;
      if (Platform.isAndroid) {
        final ws = Workspace();
        await ws.load();
        lib = ws.library;
        temp = await Directory(ws.filesDir).createTemp('coursive-brush-');
      } else {
        lib = Platform.environment['COURSIVE_BENCH_LIBRARY']!;
        temp = await Directory.systemTemp.createTemp('coursive-brush-');
      }
      final files = await Directory(path.join(lib, 'courses'))
          .list(recursive: true, followLinks: false)
          .where((f) => f is File)
          .cast<File>()
          .toList();
      final clips = files
          .where((f) => f.path.toLowerCase().endsWith('.mp4'))
          .toList();
      final pages = files
          .where(
            (f) =>
                f.path.toLowerCase().endsWith('.pdf') && !f.path.contains('批注'),
          )
          .toList();
      final docs = files
          .where(
            (f) => RegExp(
              r'\.(pdf|md|json|png|srt|vtt|jpg)$',
              caseSensitive: false,
            ).hasMatch(f.path),
          )
          .take(192);
      r['real_videos_available'] = clips.length;
      r['pdf_files_available'] = pages.length;
      final timer = Stopwatch()..start();
      int reads = 0, bytes = 0;
      for (final f in docs) {
        final handle = await f.open();
        try {
          bytes += (await handle.read(65536)).length;
          reads++;
        } finally {
          await handle.close();
        }
      }
      r['file_reads'] = {
        'count': reads,
        'bytes': bytes,
        'ms': timer.elapsedMilliseconds,
      };
      if (pages.isEmpty || clips.isEmpty) {
        throw StateError('course fixtures missing');
      }
      final mediaErrors = <String>[];
      final sub = player.stream.error.listen(
        (e) => mediaErrors.add('decoder error'),
      );
      await player.setVolume(0);
      int decoded = 0;
      // Use the real platform decoder and require a decoded image from each clip.
      for (final f in clips.take(4)) {
        await player.open(Media(f.path), play: true);
        await player.stream.position
            .firstWhere((d) => d.inMilliseconds > 200)
            .timeout(const Duration(seconds: 22));
        final pixels = await player.screenshot().timeout(
          const Duration(seconds: 12),
        );
        if (pixels == null || pixels.isEmpty) {
          throw StateError('empty decoded video frame');
        }
        decoded++;
      }
      r['videos_decoded'] = decoded;
      r['stage'] = 'PDF';
      final folder = await Directory(path.join(temp.path, 'courseware'))
          .create();
      final original = pages.firstWhere(
        (f) => f.path.contains('课件截图版'),
        orElse: () => pages.first,
      );
      final out = path.join(folder.path, 'probe-annotated.pdf');
      final helper = Platform.isWindows
          ? path.join(
              Platform.environment['LOCALAPPDATA']!,
              'Programs',
              'Coursive',
              'pdf-notes',
              'coursive-pdf-notes.exe',
            )
          : Platform.isMacOS
          ? '/Applications/Coursive.app/Contents/Resources/pdf-notes/coursive-pdf-notes'
          : null;
      pdf = await DockPDF.open(original.path, out, executable: helper);
      final physical = pdf.sizes.first;
      final curve = InkCurve();
      final ink = <Offset>[];
      Offset? prev;
      for (var i = 0; i <= 24; i++) {
        final a = 2 * math.pi * i / 24;
        final pos = Offset(
          physical.width * (.38 + .16 * math.cos(a)),
          physical.height * (.42 + .12 * math.sin(a)),
        );
        Offset normalized(Offset p) =>
            Offset(p.dx / physical.width, p.dy / physical.height);
        if (prev == null) {
          ink.add(normalized(pos));
        } else {
          curve.append(prev, pos, 2, (p, _) => ink.add(normalized(p)));
        }
        prev = pos;
      }
      final originalCount = pdf.strokes.length;
      pdf.strokes.add(StudyStroke.pdf(1, ink));
      await pdf.save();
      await pdf.close();
      pdf = null;
      pdf = await DockPDF.open(original.path, out, executable: helper);
      if (pdf.strokes.length != originalCount + 1) {
        throw StateError('PDF annotation count changed');
      }
      final restored = pdf.strokes.last.points;
      if (restored.length != ink.length ||
          List.generate(
            ink.length,
            (i) => (restored[i].p - ink[i]).distance,
          ).any((d) => d > .0001)) {
        throw StateError('PDF coordinates changed');
      }
      r['pdf'] = {
        'pages': pdf.sizes.length,
        'input_samples': 25,
        'persisted_points': restored.length,
        'round_trip': true,
      };
      for (final i in {
        1,
        math.max(1, pdf.sizes.length ~/ 2),
        pdf.sizes.length,
      }) {
        page = await pdf.render(i);
        if (page!.isEmpty) throw StateError('empty page');
        setState(() {});
      }
      r['stage'] = 'mixed';
      for (var i = 0; i < 10000; i++) {
        final x = (i % 100) * 20.0, y = (i ~/ 100) * 20.0;
        doc.strokes.add(
          StudyStroke(
            id: 's$i',
            layer: 'main',
            width: 2,
            color: 0xff334466,
            points: [
              for (var j = 0; j < 16; j++)
                InkPoint(Offset(x + j, y + math.sin(j * .22) * 2), .7),
            ],
          ),
        );
      }
      final wall = Stopwatch()..start();
      final start = player.state.position.inMilliseconds;
      SchedulerBinding.instance.addTimingsCallback(collect);
      final hits = <int>[], writes = <int>[];
      for (var i = 0; i < 120; i++) {
        final t = Stopwatch()..start();
        final x = (i % 15) * 20.0, y = (i % 9) * 20.0;
        doc.erase(Offset(x, y), Offset(x + 3, y + 1), 2);
        hits.add(t.elapsedMicroseconds);
        t.reset();
        doc.addStroke(
          StudyStroke(
            id: 'live$i',
            layer: 'main',
            width: 2.2,
            color: 0xff102e64,
            points: [
              for (var n = 0; n < 25; n++)
                InkPoint(Offset(x + n, y + math.sin(n * .2) * 4), .6),
            ],
          ),
        );
        writes.add(t.elapsedMicroseconds);
        setState(() => tick = i);
        await SchedulerBinding.instance.endOfFrame;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
      int p95(List<int> values) {
        values.sort();
        return values.isEmpty ? 0 : values[(values.length * .95).ceil() - 1];
      }

      final advance = player.state.position.inMilliseconds - start;
      r['mixed'] = {
        'starting_strokes': 10000,
        'points': 160000,
        'iterations': 120,
        'elapsed_ms': wall.elapsedMilliseconds,
        'video_advanced_ms': advance,
        'frames': frames.length,
        'build_p95_us': p95(
          frames.map((f) => f.buildDuration.inMicroseconds).toList(),
        ),
        'raster_p95_us': p95(
          frames.map((f) => f.rasterDuration.inMicroseconds).toList(),
        ),
        'erase_p95_us': p95(hits),
        'commit_p95_us': p95(writes),
      };
      if (advance <= 0 || frames.isEmpty || mediaErrors.isNotEmpty) {
        throw StateError('mixed playback or frame delivery failed');
      }
      await sub.cancel();
      r['stage'] = 'complete';
    } catch (e, st) {
      r['benchmark_error'] = e.toString().replaceAll(
        RegExp(r'Bearer [^ ]+'),
        '[redacted]',
      );
      r['failure_site'] = st.toString().split('\n').take(2).toList();
    } finally {
      SchedulerBinding.instance.removeTimingsCallback(collect);
      await player.pause();
      await pdf?.close();
      if (temp != null && temp.existsSync()) await temp.delete(recursive: true);
      await File(path.join(widget.root.path, 'mixed-media.json'))
          .writeAsString(jsonEncode(r), flush: true);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Row(
      children: [
        Expanded(
          child: Video(controller: controller, controls: NoVideoControls),
        ),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (page != null) Image.memory(page!, fit: BoxFit.contain),
              CustomPaint(painter: _Ink(doc, tick)),
            ],
          ),
        ),
      ],
    ),
  );
}

class _Ink extends CustomPainter {
  _Ink(this.doc, this.tick);
  final StudyDocument doc;
  final int tick;
  @override
  void paint(Canvas c, Size s) {
    final shift = Offset((tick % 50) * 3.0, 0);
    c.save();
    c.clipRect(Offset.zero & s);
    c.translate(-shift.dx, 0);
    for (final mark in doc.inkIn(shift & s)) {
      mark.paint(c);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Ink old) => old.tick != tick;
}
