// Standalone profile entry. No daemon, media library, credentials or disk saves.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:coursive/core/api.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_canvas_surface.dart';
import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../test/support/dense_canvas.dart';

// Compare versions on the same manuscript even when older standalone
// notebooks cannot mount a lecture without a player. Keep the original
// lecture case as the default to exercise that regression.
const _manuscript = bool.fromEnvironment('COURSIVE_MANUSCRIPT');

Map<String, dynamic> _sample() {
  final d = dense();
  if (_manuscript) {
    final original = d.cards.first;
    d.cards[0] = StudyCard(
      id: original.id,
      type: 'text',
      layer: original.layer,
      rect: original.rect,
      format: 'markdown',
      text: List.generate(
        50,
        (i) =>
            '## Section $i\n\nConsider the sequence '
            r'$a_n = \frac{1}{n^2}$'
            ' and its partial sums. 每一步都保留上界。\n\n'
            r'$$\sum_{k=1}^{\infty} \frac{1}{k^2} = \frac{\pi^2}{6}$$',
      ).join('\n\n'),
    );
  }
  final doc = d.json();
  d.dispose();
  return doc;
}

class _ProbeApi extends Api {
  _ProbeApi() : super('http://127.0.0.1:9', 'fixture');
  final fixture = _sample();
  @override
  Future<dynamic> studyCanvas(String id) async =>
      jsonDecode(jsonEncode(fixture));
  @override
  Future<dynamic> saveStudyCanvas(
    String id,
    Map<String, dynamic> document,
  ) async => document;
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async =>
      <String, dynamic>{};
  @override
  Stream<Map<String, dynamic>> sse(
    String path, {
    String method = 'GET',
    Object? body,
  }) => const Stream.empty();
}

Future<int?> _heap() async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final base = (await developer.Service.getInfo()).serverUri;
    if (base == null || !InternetAddress(base.host).isLoopback) return null;
    final url = base
        .resolve('getMemoryUsage')
        .replace(
          queryParameters: {
            'isolateId': developer.Service.getIsolateId(Isolate.current),
          },
        );
    final request = await client.getUrl(url);
    request.followRedirects = false;
    final res = await request.close();
    return jsonDecode(
          await res.transform(utf8.decoder).join(),
        )['result']['heapUsage']
        as int?;
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kProfileMode) throw StateError('Run in profile mode');
  var errors = 0;
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    errors++;
    previous?.call(details);
  };
  // This standalone benchmark must never read or write real device settings.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  final prefs = await UiPrefs.load();
  final api = _ProbeApi();
  final canvas = ValueNotifier<Widget>(const SizedBox());
  runApp(
    MaterialApp(
      theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
      home: Scaffold(
        body: ValueListenableBuilder<Widget>(
          valueListenable: canvas,
          builder: (_, child, _) => child,
        ),
      ),
    ),
  );
  final scheduler = SchedulerBinding.instance;
  final frames = <ui.FrameTiming>[];
  final rss = <int>[], heap = <int?>[];
  final collect = frames.addAll;
  for (var cycle = 0; cycle < 7; cycle++) {
    final key = GlobalKey<StudyCanvasState>();
    canvas.value = StudyCanvasSurface(
      prefs: prefs,
      child: StudyCanvas.notebook(
        key: key,
        api: api,
        id: 'probe',
        name: 'Fixture',
        onBack: () {},
      ),
    );
    for (var i = 0; i < 180 && key.currentState?.document == null; i++) {
      await scheduler.endOfFrame;
    }
    final view = key.currentState!;
    final doc = view.document!;
    for (var frame = 0; frame < 60; frame++) {
      view.update(() {
        doc.camera = Offset(-frame * 8.0, -frame * 4.0);
        doc.zoom = .25 + frame / 120;
      });
      await scheduler.endOfFrame;
    }
    canvas.value = const SizedBox();
    await scheduler.endOfFrame;
    if (key.currentState != null) throw StateError('Canvas retained');
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    rss.add(ProcessInfo.currentRss);
    heap.add(await _heap());
    if (cycle == 0) scheduler.addTimingsCallback(collect);
  }
  scheduler.removeTimingsCallback(collect);
  final total = frames.map((f) => f.totalSpan.inMicroseconds).toList()..sort();
  if (errors != 0) {
    throw StateError('Invalid profile sample: $errors Flutter errors');
  }
  if (total.isEmpty) throw StateError('No profile frames');
  Map<String, int> timings(
    String label,
    Duration Function(ui.FrameTiming) measure,
  ) {
    final us = frames.map((f) => measure(f).inMicroseconds).toList()..sort();
    return {
      '${label}_p50_us': us[us.length ~/ 2],
      '${label}_p95_us': us[(.95 * us.length).ceil() - 1],
      '${label}_over_16667_us': us.where((n) => n > 16667).length,
    };
  }

  final report = {
    'fixture': _manuscript ? 'manuscript' : 'lecture',
    ...timings('build', (f) => f.buildDuration),
    ...timings('raster', (f) => f.rasterDuration),
    'platform': Platform.operatingSystem,
    'mode': 'profile',
    'warmup_cycles': 1,
    'cycles': 6,
    'frames': total.length,
    'rss_bytes': rss,
    'heap_bytes': heap,
    'total_p50_us': total[total.length ~/ 2],
    'total_p95_us': total[(.95 * total.length).ceil() - 1],
    'over_16667_us': total.where((n) => n > 16667).length,
  };
  debugPrint('CYCLE_RESULT ${jsonEncode(report)}');
  api.close();
}
