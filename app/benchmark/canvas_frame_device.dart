// Physical-device probe. It opens a specified fixture through the production
// canvas and its normal API. The release application never imports this entry.
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:coursive/core/api.dart';
import 'package:coursive/features/study_canvas/study_canvas.dart';
import 'package:coursive/features/study_canvas/study_canvas_surface.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  const url = String.fromEnvironment('PROBE_URL');
  const id = String.fromEnvironment('PROBE_NOTEBOOK');
  if (Uri.parse(url).host != '127.0.0.1' || id.isEmpty) {
    throw StateError('Specify a loopback fixture URL and notebook ID');
  }
  final prefs = await UiPrefs.load();
  final directory = (await getExternalStorageDirectory())!;
  final timings = File('${directory.path}/frame-times.csv').openWrite()
    ..writeln('vsync_us,build_us,raster_us,total_us');
  final inputs = File('${directory.path}/stylus-input.csv').openWrite()
    ..writeln('event,device_us,x,y,moves,max_event_gap_us');
  int moves = 0, previous = 0, gap = 0;
  GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
    if (e.kind != PointerDeviceKind.stylus) return;
    final now = e.timeStamp.inMicroseconds;
    if (e is PointerDownEvent) {
      moves = 0; gap = 0; previous = now;
      inputs.writeln('down,$now,${e.position.dx},${e.position.dy},0,0');
    } else if (e is PointerMoveEvent) {
      moves++;
      if (now - previous > gap) gap = now - previous;
      previous = now;
    } else if (e is PointerUpEvent || e is PointerCancelEvent) {
      inputs.writeln('up,$now,${e.position.dx},${e.position.dy},$moves,$gap');
      inputs.flush();
    }
  });
  var pending = Future<void>.value();
  SchedulerBinding.instance.addTimingsCallback((List<FrameTiming> frames) {
    for (final f in frames) {
      timings.writeln('${f.timestampInMicroseconds(FramePhase.vsyncStart)},'
          '${f.buildDuration.inMicroseconds},${f.rasterDuration.inMicroseconds},'
          '${f.totalSpan.inMicroseconds}');
    }
    pending = pending.then((_) => timings.flush());
  });
  runApp(MaterialApp(
    theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
    home: Scaffold(body: StudyCanvasSurface(
      prefs: prefs,
      child: StudyCanvas.notebook(
        api: Api(url, const String.fromEnvironment('PROBE_TOKEN')),
        id: id, name: '缩放实测', onBack: () {},
      ),
    )),
  ));
}
