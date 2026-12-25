import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/core/api.dart';
import 'package:coursive/features/player/lecture_player.dart';
import 'package:coursive/theme/prefs.dart';

class _Events extends Fake implements PlayerStream {
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<Duration> get buffer => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<double> get rate => const Stream.empty();
  @override
  Stream<double> get volume => const Stream.empty();
  @override
  Stream<String> get error => const Stream.empty();
}

class _Decoder extends Fake implements Player {
  _Decoder(this.released);
  final void Function() released;
  final opened = <Media>[];
  final pauses = <bool>[];
  Completer<void>? closing;
  @override
  final stream = _Events();
  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    opened.add(playable as Media);
  }

  @override
  Future<void> dispose() async {
    await closing?.future;
    released();
  }

  @override
  Future<void> play() async => pauses.add(false);
  @override
  Future<void> pause() async => pauses.add(true);
  @override
  Future<void> seek(Duration duration) async {}
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setRate(double rate) async {}
}

class _LectureApi extends Api {
  _LectureApi() : super('http://127.0.0.1:9', '');
  @override
  Future<dynamic> get(String path, [Map<String, String>? query]) async {
    if (path.endsWith('/media')) {
      return {
        'streams': [
          {'label': 'Main', 'url': 'memory://one'},
          {'label': 'Board', 'url': 'memory://two'},
        ],
        'duration': 600,
      };
    }
    if (path == '/api/lectures/course') {
      return {
        'lecture': {'id': 'course'},
      };
    }
    return [];
  }

  @override
  Future<dynamic> put(String path, Object body) async {
    positions.add((body as Map)['position_ms'] as int);
    await pending?.future;
    return {};
  }
  final positions = <int>[];
  Completer<void>? pending;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a switch waits for the last native decoder before ACK',() async {
    SharedPreferences.setMockInitialValues({});
    final api=_LectureApi();
    var disposed=0;
    final decoder=_Decoder((){disposed++;})..closing=Completer<void>();
    final player=LecturePlayer(api:api,lectureId:'course',prefs:await UiPrefs.load(),
      attachVideo:(_)=>null,createDecoder:()=>decoder);
    await player.load();
    var ack=false;
    final switching=api.quiesce().then((_){ack=true;});
    await Future<void>.delayed(Duration.zero);
    expect(ack,isFalse);
    expect(decoder.pauses.last,isTrue);
    decoder.closing!.complete();
    await switching;
    expect(disposed,1);
    await player.close();
    expect(disposed,1);
  });
  test('a delayed position write cannot keep playing after close', () async {
    SharedPreferences.setMockInitialValues({});
    final api = _LectureApi()..pending = Completer<void>();
    final decoder = _Decoder(() {});
    final player = LecturePlayer(
      api: api, lectureId: 'course', prefs: await UiPrefs.load(),
      initialPositionMs: 8317, attachVideo: (_) => null, createDecoder: () => decoder,
    );
    await player.load();
    var closed = false;
    final exit = player.close().then((_) => closed = true);
    try {
      await Future<void>.delayed(Duration.zero);
      expect(api.positions, [8317]);
      expect(closed, isFalse);
      expect(decoder.pauses.lastOrNull, isTrue);
    } finally {
      api.pending!.complete();
      await exit;
    }
    expect(closed, isTrue);
    expect(api.positions, [8317]);
  });

  test('a playable stream starts at the cited millisecond',() async {
    SharedPreferences.setMockInitialValues({});
    final decoder=_Decoder((){});
    final player=LecturePlayer(api:_LectureApi(),lectureId:'course',prefs:await UiPrefs.load(),initialPositionMs:8317,
      attachVideo:(_)=>null,createDecoder:()=>decoder);
    await player.load();
    expect(decoder.opened.single.uri,'memory://one');
    expect(decoder.opened.single.start?.inMilliseconds,8317);
    await player.close();
  });
  test('only explicit picture-in-picture owns a second decoder, and handoff releases both angles', () async {
    SharedPreferences.setMockInitialValues({});
    final created = <_Decoder>[];
    int live = 0, peak = 0;
    final prefs = await UiPrefs.load();
    LecturePlayer controller() => LecturePlayer(
      api: _LectureApi(), lectureId: 'course', opensInCanvas: true, prefs: prefs,
      attachVideo: (_) => null,
      createDecoder: () {
        live++;
        if (live > peak) peak = live;
        final decoder = _Decoder(() => live--);
        created.add(decoder);
        return decoder;
      },
    );
    final first = controller(), second = controller();
    await first.load();
    await second.load();
    expect(created, isEmpty);
    await first.play();
    expect(live, 1);
    await first.setPip(1);
    expect(live, 2);
    expect(created.first.opened.single.uri, 'memory://one');
    expect(created.last.opened.single.uri, 'memory://two');
    await first.setPip(null);
    expect(live, 1);
    await first.setPip(1);
    await second.play();
    expect(live, 1);
    expect(first.pipIdx, isNull);
    expect(peak, 2);
    await first.close();
    await second.close();
    expect(live, 0);
  });

  test('visible recordings, focus transitions and paused citations share only one decoder', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    final decoders = <_Decoder>[];
    int live = 0, peak = 0;
    final api = Api('http://127.0.0.1:9', '');
    LecturePlayer controller() => LecturePlayer(
      api: api,
      lectureId: '',
      prefs: prefs,
      attachVideo: (_) => null,
      createDecoder: () {
        live++;
        if (live > peak) peak = live;
        final decoder = _Decoder(() => live--);
        decoders.add(decoder);
        return decoder;
      },
    );
    final first = controller(), second = controller();
    final material = Source(label: 'Recording', uri: 'memory://recording');
    await first.openMaterial(material, 2300);
    await second.openMaterial(material, 5000);
    first.attachView();
    second.attachView();
    expect(live, 0);
    await first.play();
    expect(decoders.single.opened.single.start?.inMilliseconds, 2300);
    await first.pause();
    expect(live, 1);
    await first.seek(6400);
    decoders.single.closing = Completer<void>();
    final handoff = second.playFrom(9800);
    await Future<void>.delayed(Duration.zero);
    expect(decoders, hasLength(1));
    decoders.single.closing!.complete();
    await handoff;
    expect(decoders, hasLength(2));
    expect(decoders.last.opened.single.start?.inMilliseconds, 9800);
    expect(first.positionMs, 6400);
    second.detachView();
    second.attachView(); // the focused reader adopts the same controller
    await Future<void>.delayed(Duration.zero);
    expect(live, 1);
    second.detachView();
    await Future<void>.delayed(Duration.zero);
    expect(live, 0);
    await first.play();
    expect(decoders.last.opened.single.start?.inMilliseconds, 6400);
    await second.showFrameAt(12500);
    expect(decoders.last.opened.single.start?.inMilliseconds, 12500);
    expect(decoders.last.pauses, [true]);
    expect(peak, 1);
    await first.close();
    await second.close();
    expect(live, 0);
  });
}
