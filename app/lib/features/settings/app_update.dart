import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/android_bridge.dart';

// In-app updates: GitHub releases on the 正式版 or 测试版 channel; the
// installer comes through the fastest of 下载线路's GitHub mirrors and is
// checked against the size and SHA-256 GitHub recorded for it, so a mirror
// can make it faster but never change it; then the platform's installer
// takes over. Contract: docs/specs/draft-in-app-updates.md.
//
// Source: the flow (release metadata only from GitHub's API, mirrors ranked
// by a 64 KiB ranged read of the asset itself, every route checked against
// GitHub's digest and passed over when it fails) follows YourTJ-Hub's
// apps/mobile updater (github.com/YourTongji/YourTJ-Hub, GPL-3.0); this is a
// separate implementation, no code was copied.

/// The repository Coursive is built from; its releases carry the app.
const repoSlug = 'WALKERKILLER/Coursive';
const repoUrl = 'https://github.com/$repoSlug';

/// The project's website.
const siteUrl = 'https://co.ryusel.com/';

/// 正式版 offers releases only; 测试版 pre-releases too.
enum UpdateChannel { stable, beta }

/// A release file the app can fetch and check.
class ReleaseAsset {
  const ReleaseAsset(this.name, this.url, this.size, this.sha256);
  final String name;
  final Uri url;
  final int size;

  /// Lower-case hex, as GitHub computed it when the file was uploaded.
  final String sha256;
}

/// A Coursive release on GitHub (tag `v<version>`).
class Release {
  Release(this.version, this.page, this.publishedAt, this.assets, {this.notes = '', this.prerelease = false});
  final String version;
  final String page;
  final DateTime? publishedAt;

  /// The release notes, Markdown.
  final String notes;
  final bool prerelease;

  /// The files that carry a digest; others cannot be checked and are left out.
  final List<ReleaseAsset> assets;

  /// This platform's installer, or null where the user picks a package on
  /// the release page.
  ReleaseAsset? get installer {
    final suffix = installerSuffix();
    if (suffix == null) return null;
    for (final a in assets) {
      if (a.name.endsWith(suffix)) return a;
    }
    return null;
  }
}

/// Replaces this platform's installer suffix in tests.
@visibleForTesting
String? debugInstallerSuffix;

/// The end of this platform's installer's name; null where the app cannot
/// replace itself: Linux outside an AppImage (a package manager owns the
/// files) and iOS.
String? installerSuffix({String? os, Abi? abi, Map<String, String>? env}) {
  if (os == null && debugInstallerSuffix != null) return debugInstallerSuffix;
  abi ??= Abi.current();
  return switch (os ?? Platform.operatingSystem) {
    'android' => abi == Abi.androidX64 ? 'android-x86_64.apk' : 'android-arm64-v8a.apk',
    'windows' => 'windows-x64-setup.exe',
    'macos' => 'macos-universal.dmg',
    'linux' when (env ?? Platform.environment)['APPIMAGE']?.isNotEmpty ?? false =>
      abi == Abi.linuxArm64 ? 'linux-arm64.AppImage' : 'linux-x64.AppImage',
    _ => null,
  };
}

/// Orders versions such as `0.2.0` and `0.2.0-beta.1`; a pre-release comes
/// before its release (semantic versioning).
int compareVersions(String a, String b) {
  (List<String>, List<String>) split(String v) {
    v = v.split('+').first;
    final i = v.indexOf('-');
    return (
      (i < 0 ? v : v.substring(0, i)).split('.'),
      i < 0 ? const <String>[] : v.substring(i + 1).split('.'),
    );
  }

  int part(String x, String y) {
    final nx = int.tryParse(x), ny = int.tryParse(y);
    if (nx != null && ny != null) return nx.compareTo(ny);
    if (nx != null) return -1; // numeric identifiers sort first
    if (ny != null) return 1;
    return x.compareTo(y);
  }

  final (ca, pa) = split(a);
  final (cb, pb) = split(b);
  for (var i = 0; i < 3; i++) {
    final c = (int.tryParse(i < ca.length ? ca[i] : '0') ?? 0).compareTo(int.tryParse(i < cb.length ? cb[i] : '0') ?? 0);
    if (c != 0) return c;
  }
  if (pa.isEmpty != pb.isEmpty) return pa.isEmpty ? 1 : -1;
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final c = part(pa[i], pb[i]);
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

/// The channel someone gets before choosing: the one their version is on.
UpdateChannel channelOf(String version) => version.contains('-') ? UpdateChannel.beta : UpdateChannel.stable;

final _releaseTag = RegExp(r'^v(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)(?:-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$');
final _digest = RegExp(r'^sha256:([0-9a-fA-F]{64})$');

/// An asset of release [tag] as GitHub lists it, or null unless it is a
/// file of this repository's release with a size and a SHA-256.
ReleaseAsset? _asset(Map a, String tag) {
  final name = '${a['name']}';
  final url = Uri.tryParse('${a['browser_download_url']}');
  final size = a['size'];
  final digest = _digest.firstMatch('${a['digest'] ?? ''}');
  if (url == null ||
      url.scheme != 'https' ||
      url.host != 'github.com' ||
      url.userInfo.isNotEmpty ||
      url.hasPort ||
      url.hasFragment ||
      !RegExp(r'^[A-Za-z0-9][A-Za-z0-9._+-]*$').hasMatch(name) ||
      url.hasQuery ||
      url.path != '/$repoSlug/releases/download/$tag/$name' ||
      size is! int ||
      size <= 0 ||
      size > 1 << 31 ||
      digest == null) {
    return null;
  }
  return ReleaseAsset(name, url, size, digest[1]!.toLowerCase());
}

/// The newest published release after [current] in GitHub's release list;
/// pre-releases count on [UpdateChannel.beta] only.
Release? newerRelease(List releases, String current, {UpdateChannel? channel}) {
  final beta = (channel ?? channelOf(current)) == UpdateChannel.beta;
  Release? best;
  for (final r in releases.whereType<Map>()) {
    final tag = '${r['tag_name'] ?? ''}';
    final pre = r['prerelease'] == true || tag.split('+').first.contains('-');
    if (r['draft'] == true || !_releaseTag.hasMatch(tag) || (pre && !beta)) continue;
    final published = DateTime.tryParse('${r['published_at']}');
    if (published == null) continue;
    final v = tag.substring(1);
    if (compareVersions(v, current) <= 0 || (best != null && compareVersions(v, best.version) <= 0)) continue;
    best = Release(
      v,
      'https://github.com/$repoSlug/releases/tag/$tag',
      published.toLocal(),
      [
        for (final a in (r['assets'] as List? ?? const []).whereType<Map>())
          ?_asset(a, tag),
      ],
      notes: '${r['body'] ?? ''}'.trim(),
      prerelease: pre,
    );
  }
  return best;
}

/// GitHub's release list. Metadata comes from GitHub only, never a mirror:
/// the digests in it are what every download is checked against.
Future<List> fetchGitHubReleases() async {
  final r = await http.get(Uri.parse('https://api.github.com/repos/$repoSlug/releases?per_page=30'),
      headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 20));
  if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}');
  return jsonDecode(utf8.decode(r.bodyBytes)) as List;
}

/// A way to the installer: GitHub itself or one of 下载线路's mirrors.
class UpdateRoute {
  const UpdateRoute(this.id, this.name, this.url);
  final String id, name;
  final Uri url;
}

/// [asset] through each mirror in 下载线路's [state] that serves release
/// files (`/api/sources/market/mirrors`), the user's chosen mirror first.
/// GitHub itself is always among them.
List<UpdateRoute> routesFor(Map? state, Uri asset) {
  final routes = <UpdateRoute>[];
  final path = asset.path.substring(1);
  for (final m in (state?['mirrors'] as List? ?? const []).whereType<Map>()) {
    final template = '${m['template'] ?? ''}';
    if (!(m['kinds'] as List? ?? const []).contains('release') || template.contains('{owner}')) continue;
    final via = template.isEmpty
        ? asset
        : Uri.tryParse(template.replaceAll('{url}', '${asset.scheme}://${asset.host}/$path').replaceAll('{path}', path));
    if (via == null || via.scheme != 'https') continue;
    routes.add(UpdateRoute('${m['id']}', '${m['name']}', via));
  }
  if (!routes.any((r) => r.url == asset)) routes.insert(0, UpdateRoute('direct', 'GitHub', asset));
  final chosen = routes.indexWhere((r) => r.id == state?['mode']);
  if (chosen > 0) routes.insert(0, routes.removeAt(chosen));
  return routes;
}

/// A route's speed test: the time to the first 64 KiB of the installer.
class RouteProbe {
  const RouteProbe({this.took, this.latency, this.speed = 0, this.error});
  final Duration? took;

  /// Time to the response's headers.
  final Duration? latency;

  /// Bytes per second over the sample.
  final double speed;
  final String? error;
  bool get ok => took != null;
}

const _sample = 64 * 1024;

/// A client whose connections give up after [connect]: an abort cannot
/// stop a connection that is still being made, and a poisoned address
/// would otherwise hold it for minutes.
http.Client updateClient({Duration connect = const Duration(seconds: 8)}) => IOClient(HttpClient()..connectionTimeout = connect);

/// Reads the first 64 KiB of [asset] through [route] within 8 s. A mirror
/// passes when the bytes it sends are the right part of a file of the
/// right size.
Future<RouteProbe> probeRoute(http.Client client, UpdateRoute route, ReleaseAsset asset) =>
    _probeRoute(client, route, asset).timeout(const Duration(seconds: 10), onTimeout: () => const RouteProbe(error: 'timeout'));

Future<RouteProbe> _probeRoute(http.Client client, UpdateRoute route, ReleaseAsset asset) async {
  final abort = Completer<void>();
  final deadline = Timer(const Duration(seconds: 8), abort.complete);
  final watch = Stopwatch()..start();
  final want = asset.size < _sample ? asset.size : _sample;
  try {
    final req = http.AbortableRequest('GET', route.url, abortTrigger: abort.future)
      ..headers['Range'] = 'bytes=0-${want - 1}';
    final res = await client.send(req);
    final latency = watch.elapsed;
    final ranged = res.statusCode == 206 && res.headers['content-range'] == 'bytes 0-${want - 1}/${asset.size}';
    // A mirror that ignores the range sends the whole file; its length shows the file is right.
    final whole = res.statusCode == 200 && res.contentLength == asset.size;
    if (!ranged && !whole) {
      unawaited(res.stream.drain<void>().catchError((_) {}));
      return RouteProbe(error: 'HTTP ${res.statusCode}');
    }
    var got = 0;
    await for (final chunk in res.stream) {
      got += chunk.length;
      if (got >= want) break;
    }
    if (got < want) return const RouteProbe(error: 'short');
    final took = watch.elapsed;
    return RouteProbe(took: took, latency: latency, speed: want / (took.inMicroseconds / 1e6));
  } on http.RequestAbortedException {
    return const RouteProbe(error: 'timeout');
  } catch (e) {
    final message = '$e';
    return RouteProbe(error: message.contains('timed out') ? 'timeout' : e is SocketException || e is http.ClientException ? 'unreachable' : message);
  } finally {
    deadline.cancel();
    if (!abort.isCompleted) abort.complete();
  }
}

/// Where an update stands.
enum UpdatePhase { idle, checking, latest, available, downloading, ready, failed }

/// What [AppUpdater.install] did.
enum InstallOutcome {
  /// The system installer opened (Android, macOS).
  opened,

  /// Android asks the user to let Coursive install apps first.
  needsPermission,

  /// The new AppImage replaced the old one; a restart runs it.
  replaced,

  /// The Windows installer runs and the app quits for it.
  quitting,
}

/// The app's update: the check, the channel, the routes' speed test, the
/// download and the hand-over to the installer. One for the app, so a
/// download keeps going while the user leaves 关于.
class AppUpdater extends ChangeNotifier {
  AppUpdater({
    required this.version,
    this.fetchReleases = fetchGitHubReleases,
    this.mirrors,
    http.Client Function()? client,
    this.directory,
    this.prefs,
  }) : _client = client ?? updateClient;

  /// The running version, as daemon reports it; empty until it does.
  final String Function() version;
  final Future<List> Function() fetchReleases;

  /// 下载线路's state; null where daemon cannot be asked.
  final Future<Map?> Function()? mirrors;
  final http.Client Function() _client;

  /// Where installers are kept; the app's cache by default.
  final Future<Directory> Function()? directory;
  final Future<SharedPreferences> Function()? prefs;

  SharedPreferences? _sp;
  UpdateChannel? _channel;
  bool _auto = true;

  UpdatePhase phase = UpdatePhase.idle;
  Release? release;
  Object? error;

  /// The routes for [release]'s installer and their speed tests.
  List<UpdateRoute> routes = const [];
  Map<String, RouteProbe> probes = const {};
  int _generation = 0;
  Future<void>? _probing;
  bool get probing => _probing != null;

  /// The route the user picked; null takes the fastest.
  String? pinned;

  /// Download progress; [speed] is smoothed so the estimate holds still.
  int received = 0;
  double speed = 0;
  UpdateRoute? via;

  /// The last route given up during this download, to say why it moved on.
  UpdateRoute? droppedRoute;

  /// The finished file is being checked against GitHub's digest.
  bool verifying = false;

  /// Seconds left at the current speed, or null before it is known.
  int? get secondsLeft {
    final size = release?.installer?.size;
    if (size == null || speed <= 0) return null;
    return ((size - received) / speed).ceil();
  }

  /// The checked installer, once [phase] is ready.
  File? file;
  Completer<void>? _abort;

  Future<SharedPreferences?> _prefs() async {
    if (_sp != null) return _sp;
    try {
      _sp = await (prefs ?? SharedPreferences.getInstance)();
      final c = _sp!.getString('update.channel');
      _channel = UpdateChannel.values.where((v) => v.name == c).firstOrNull;
      _auto = _sp!.getBool('update.auto') ?? true;
    } catch (_) {
      // Without storage the defaults hold.
    }
    return _sp;
  }

  /// Reads the saved choices.
  Future<void> load() async {
    await _prefs();
    notifyListeners();
  }

  UpdateChannel get channel => _channel ?? channelOf(version());

  Future<void> setChannel(UpdateChannel c) async {
    if (c == channel || phase == UpdatePhase.downloading) return;
    final prefs = await _prefs();
    if (phase == UpdatePhase.downloading) return;
    _channel = c;
    _reset();
    await prefs?.setString('update.channel', c.name);
    if (_channel != c) return;
    await check();
  }

  /// Whether the app looks for a new version on its own, at most daily.
  bool get autoCheck => _auto;

  Future<void> setAutoCheck(bool on) async {
    _auto = on;
    notifyListeners();
    await (await _prefs())?.setBool('update.auto', on);
  }

  void _reset() {
    _generation++;
    _probing = null;
    release = null;
    error = null;
    file = null;
    routes = const [];
    probes = const {};
    pinned = null;
    phase = UpdatePhase.idle;
  }

  /// Looks for a newer release on the channel; with an installer for this
  /// platform, tests the routes to it.
  Future<Release?> check() async {
    if (phase == UpdatePhase.checking || phase == UpdatePhase.downloading) return release;
    final generation = _generation;
    final known = release?.version;
    final previous = release?.installer;
    phase = UpdatePhase.checking;
    error = null;
    notifyListeners();
    try {
      await _prefs();
      final r = newerRelease(await fetchReleases(), version(), channel: channel);
      if (generation != _generation) return null;
      await _sp?.setInt('update.lastCheck', DateTime.now().millisecondsSinceEpoch);
      if (generation != _generation) return null;
      if (r?.version != known || previous?.sha256 != r?.installer?.sha256 ||
          previous?.url != r?.installer?.url || previous?.size != r?.installer?.size) {
        _reset();
        release = r;
      }
      phase = r == null
          ? UpdatePhase.latest
          : file != null
              ? UpdatePhase.ready
              : UpdatePhase.available;
      notifyListeners();
      if (r?.installer != null && probes.isEmpty) unawaited(probe());
      return r;
    } catch (e) {
      if (generation != _generation) return null;
      error = e;
      phase = UpdatePhase.failed;
      notifyListeners();
      return null;
    }
  }

  /// Checks once the version is known, if [autoCheck] and a day has passed;
  /// [found] hears of each version once.
  void checkWhenReady(Listenable app, void Function(Release) found) {
    var started = false;
    void ready() {
      if (started || !RegExp(r'^\d+\.\d+\.\d+').hasMatch(version())) return;
      started = true;
      app.removeListener(ready);
      unawaited(_daily(found));
    }

    app.addListener(ready);
    ready();
  }

  Future<void> _daily(void Function(Release) found) async {
    final sp = await _prefs();
    final last = sp?.getInt('update.lastCheck') ?? 0;
    if (!_auto || DateTime.now().millisecondsSinceEpoch - last < const Duration(hours: 20).inMilliseconds) return;
    final r = await check();
    if (r == null || sp?.getString('update.notified') == r.version) return;
    await sp?.setString('update.notified', r.version);
    found(r);
  }

  /// Tests every route to the installer at once; a test under way is
  /// joined.
  Future<void> probe() {
    final generation = _generation;
    return _probing ??= _probe().whenComplete(() {
      if (generation != _generation) return;
      _probing = null;
      notifyListeners();
    });
  }

  Future<void> _probe() async {
    final asset = release?.installer;
    if (asset == null) return;
    notifyListeners();
    Map? state;
    try {
      state = await mirrors?.call();
    } catch (_) {
      // GitHub itself remains.
    }
    final client = _client();
    try {
      if (!identical(asset, release?.installer)) return;
      final candidates = routes = routesFor(state, asset.url);
      final results = await Future.wait([for (final r in candidates) probeRoute(client, r, asset)]);
      if (!identical(asset, release?.installer)) return;
      probes = {for (var i = 0; i < candidates.length; i++) candidates[i].id: results[i]};
    } finally {
      client.close();
    }
  }

  void pin(String? id) {
    pinned = id;
    notifyListeners();
  }

  /// The routes a download tries: the picked one, then those that passed
  /// the speed test, fastest first, then the rest.
  List<UpdateRoute> get order {
    int rank(UpdateRoute r) => r.id == pinned ? 0 : (probes[r.id]?.ok ?? false) ? 1 : probes[r.id] == null ? 2 : 3;
    Duration took(UpdateRoute r) => probes[r.id]?.took ?? Duration.zero;
    return [...routes]..sort((a, b) {
        final c = rank(a).compareTo(rank(b));
        return c != 0 ? c : took(a).compareTo(took(b));
      });
  }

  /// The route a download would take first.
  UpdateRoute? get best => order.firstOrNull;

  /// Fetches the installer along [order] until a route brings the file
  /// GitHub recorded.
  Future<void> download() async {
    final r = release, asset = r?.installer;
    if (asset == null || phase == UpdatePhase.downloading || phase == UpdatePhase.checking) return;
    if (routes.isEmpty) await probe();
    if (!identical(asset, release?.installer) || phase == UpdatePhase.downloading) return;
    phase = UpdatePhase.downloading;
    file = null;
    final abort = _abort = Completer<void>();
    final client = _client();
    try {
      // The per-user cache, not a shared temporary folder where another
      // account could swap the file between its check and its install.
      final dir = Directory('${(await (directory ?? getApplicationCacheDirectory)()).path}/coursive-update');
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      final target = File('${dir.path}/${asset.name}');
      final part = File('${target.path}.part');
      error = null;
      received = 0;
      speed = 0;
      droppedRoute = null;
      notifyListeners();
      for (final route in order) {
        if (abort.isCompleted) break;
        via = route;
        received = 0;
        notifyListeners();
        try {
          await _fetch(client, route, asset, part, abort.future);
          verifying = true;
          notifyListeners();
          await _verifyInstaller(part, asset);
          verifying = false;
          if (abort.isCompleted) {
            await part.delete();
            break;
          }
          error = null;
          file = await part.rename(target.path);
          phase = UpdatePhase.ready;
          return;
        } catch (e) {
          error = e;
          verifying = false;
          speed = 0;
          if (!abort.isCompleted) droppedRoute = route;
          if (await part.exists()) await part.delete();
          // A slow or altered mirror only hands over to the next route.
          probes = {...probes, route.id: RouteProbe(error: e is FormatException ? 'mismatch' : 'failed')};
        }
      }
      phase = abort.isCompleted ? UpdatePhase.available : UpdatePhase.failed;
      if (abort.isCompleted) error = null;
    } catch (e) {
      phase = UpdatePhase.failed;
      error = e;
    } finally {
      client.close();
      _abort = null;
      notifyListeners();
    }
  }

  Future<void> _fetch(http.Client client, UpdateRoute route, ReleaseAsset asset, File part, Future<void> abort) async {
    final expired = Completer<void>();
    final req = http.AbortableRequest('GET', route.url, abortTrigger: Future.any([abort, expired.future]));
    final res = await client.send(req).timeout(const Duration(seconds: 30), onTimeout: () {
      expired.complete();
      throw TimeoutException('response headers');
    });
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
    if (res.contentLength != null && res.contentLength != asset.size) throw const FormatException('size');
    final sink = part.openWrite();
    final watch = Stopwatch()..start();
    var mark = 0;
    try {
      // A route that stalls for half a minute hands over to the next.
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        received += chunk.length;
        if (received > asset.size) throw const FormatException('size');
        sink.add(chunk);
        if (watch.elapsedMilliseconds >= 500) {
          final now = (received - mark) / (watch.elapsedMicroseconds / 1e6);
          speed = speed == 0 ? now : speed * 0.7 + now * 0.3;
          mark = received;
          watch.reset();
          notifyListeners();
        }
      }
    } finally {
      await sink.close();
    }
  }

  void cancel() {
    final current = _abort;
    if (current != null && !current.isCompleted) current.complete();
  }

  static Future<void> _verifyInstaller(File file, ReleaseAsset asset) async {
    final path = file.path;
    if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file ||
        await file.length() != asset.size) {
      throw const FormatException('size');
    }
    final sum = await Isolate.run(() async => '${await sha256.bind(File(path).openRead()).first}');
    if (sum != asset.sha256) throw const FormatException('digest');
  }

  /// Hands the checked installer to the platform.
  Future<InstallOutcome> install() async {
    final f = file;
    final asset = release?.installer;
    if (f == null || asset == null || phase != UpdatePhase.ready) throw StateError('no installer');
    try {
      await _verifyInstaller(f, asset);
    } catch (e) {
      if (file == f) {
        file = null;
        error = e;
        phase = UpdatePhase.failed;
        notifyListeners();
      }
      rethrow;
    }
    if (file != f || release?.installer != asset) throw StateError('release changed');
    switch (Platform.operatingSystem) {
      case 'android':
        return await AndroidBridge.installPackage(f.path) ? InstallOutcome.opened : InstallOutcome.needsPermission;
      case 'windows':
        // Inno Setup's Restart Manager closes the app and daemon if needed;
        // quitting first frees their files.
        await Process.start(f.path, const [], mode: ProcessStartMode.detached);
        return InstallOutcome.quitting;
      case 'macos':
        final opened = await Process.run('open', [f.path]);
        if (opened.exitCode != 0) throw ProcessException('open', [f.path], '${opened.stderr}', opened.exitCode);
        return InstallOutcome.opened;
      default:
        final image = Platform.environment['APPIMAGE'];
        if (image == null || image.isEmpty) throw StateError('not an AppImage');
        // Beside the old file, so the rename that replaces it is atomic.
        final stage = await File(image).parent.createTemp('.coursive-update-');
        final next = File('${stage.path}/installer');
        try {
          await f.copy(next.path);
          await _verifyInstaller(next, asset);
          final chmod = await Process.run('chmod', ['755', next.path]);
          if (chmod.exitCode != 0) throw ProcessException('chmod', [next.path], '${chmod.stderr}', chmod.exitCode);
          await next.rename(image);
        } finally {
          await stage.delete(recursive: true);
        }
        return InstallOutcome.replaced;
    }
  }

  /// Starts the new AppImage once this app and its daemon have quit.
  Future<void> restart() async {
    final image = Platform.environment['APPIMAGE'];
    if (image == null) return;
    await Process.start('sh', ['-c', r'sleep 2; exec "$0"', image], mode: ProcessStartMode.detached);
    exit(0);
  }
}
