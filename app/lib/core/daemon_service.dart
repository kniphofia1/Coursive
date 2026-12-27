import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'workspace.dart';
import 'mobile_platform.dart';
import '../l10n/l10n.dart';

/// [setup]: on Android, the Linux workspace daemon runs in is not installed.
enum DaemonState { setup, starting, ready, failed }

/// Starts and supervises the Go daemon (daemon): next to the app on desktop,
/// in the Linux workspace on Android. The daemon in turn supervises the
/// Node.js Pi agent host.
class DaemonService extends ChangeNotifier {
  DaemonService({Workspace? workspace}) : workspace = workspace ?? (Platform.isAndroid ? Workspace() : null);

  /// The Android Linux workspace; null on desktop.
  final Workspace? workspace;

  DaemonState state = DaemonState.starting;
  String? error;
  late String token;
  int port = 0;
  String libraryRoot = '';
  final List<String> log = [];

  Process? _proc;
  int _restarts = 0;
  Completer<void>? _retry;
  bool _disposed = false;
  Completer<void> _ready = Completer();

  String get baseUrl => 'http://127.0.0.1:$port';
  Future<void> get ready => _ready.future;

  static String _token() {
    final r = Random.secure();
    return List.generate(24, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  String get _exeDir => p.dirname(Platform.resolvedExecutable);

  /// Search order: env override, bundled next to the executable, then the
  /// development tree (coursive/daemon/bin/coursive-daemon).
  String? _find(String envKey, List<String> bundled, List<String> devRel) {
    final env = Platform.environment[envKey];
    if (env != null && File(env).existsSync()) return env;
    for (final b in bundled) {
      final f = p.join(_exeDir, b);
      if (File(f).existsSync()) return f;
    }
    var dir = Directory(_exeDir);
    for (var i = 0; i < 10; i++) {
      for (final rel in devRel) {
        final f = p.join(dir.path, rel);
        if (File(f).existsSync()) return f;
      }
      final parent = dir.parent;
      if (parent.path == dir.path) break;
      dir = parent;
    }
    return null;
  }

  String? _findNode() {
    final env = Platform.environment['COURSIVE_NODE'];
    if (env != null && File(env).existsSync()) return env;
    final win = Platform.isWindows;
    final home = Platform.environment[win ? 'USERPROFILE' : 'HOME'] ?? '';
    final candidates = <String>[];
    for (final dir in (Platform.environment['PATH'] ?? '').split(win ? ';' : ':')) {
      if (dir.isNotEmpty) candidates.add(p.join(dir, win ? 'node.exe' : 'node'));
    }
    final mise = Directory(p.join(home, '.local/share/mise/installs/node'));
    if (mise.existsSync()) {
      final versions = mise.listSync().whereType<Directory>().map((d) => d.path).toList()..sort();
      for (final v in versions.reversed) {
        candidates.add(win ? p.join(v, 'node.exe') : p.join(v, 'bin', 'node'));
      }
    }
    // Apps started from Finder or the Start menu get a minimal PATH.
    candidates.addAll(win
        ? [p.join(Platform.environment['ProgramFiles'] ?? r'C:\Program Files', 'nodejs', 'node.exe')]
        : ['/usr/bin/node', '/usr/local/bin/node', '/opt/homebrew/bin/node']);
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  Future<void> start() async {
    if (MobilePlatform.embedded) {
      MobilePlatform.iosChannel.setMethodCallHandler((call) async {
        if (call.method == 'connected' && !_disposed) {
          _connected(Map<String, dynamic>.from(call.arguments as Map));
        }
      });
    }
    token = _token();
    await _spawn();
  }

  /// Starts daemon once the workspace has been installed.
  Future<void> afterSetup() async {
    _ready = Completer();
    await _spawn();
  }

  // Finder launches do not inherit shell proxy settings. Give the local Node
  // assistant the same explicit HTTP(S) proxy as the macOS network service.
  Future<Map<String, String>> _macAssistantProxy() async {
    if (!Platform.isMacOS) return {};
    try {
      final result = await Process.run('/usr/sbin/scutil', ['--proxy']);
      final values = <String,String>{};
      for (final line in result.stdout.toString().split('\n')) {
        final m = RegExp(r'^\s*(HTTPS?\w+)\s*:\s*(.+)$').firstMatch(line);
        if (m != null) values[m[1]!] = m[2]!.trim();
      }
      final env = <String,String>{};
      for (final protocol in ['HTTP', 'HTTPS']) {
        final host = values['${protocol}Proxy'];
        final port = int.tryParse(values['${protocol}Port'] ?? '');
        if (values['${protocol}Enable'] != '1' || host == null || port == null) continue;
        final url = Uri(scheme:'http', host:host, port:port).toString();
        env['${protocol}_PROXY'] = url;
        env['${protocol.toLowerCase()}_proxy'] = url;
      }
      if (env.isNotEmpty || Platform.environment.containsKey('HTTPS_PROXY')) {
        env['NODE_USE_ENV_PROXY'] = '1';
        final bypass = ['127.0.0.1','localhost','::1',Platform.environment['NO_PROXY'] ?? Platform.environment['no_proxy'] ?? ''].where((v)=>v.isNotEmpty).join(',');
        env['NO_PROXY'] = env['no_proxy'] = bypass;
      }
      return env;
    } catch (_) { return {}; }
  }

  Future<void> _spawn() async {
    if (MobilePlatform.embedded) {
      try {
        final ready = await MobilePlatform.iosChannel.invokeMapMethod<String,dynamic>('start');
        if (ready == null) throw const FormatException('Missing daemon connection');
        if (!_disposed) _connected(ready);
      } catch (e) {
        if (!_disposed) _fail(l10n.daemonCannotStart(e));
      }
      return;
    }
    final ws = workspace;
    if (ws != null) return _spawnInWorkspace(ws);
    final exe = Platform.isWindows ? 'coursive-daemon.exe' : 'coursive-daemon';
    final bin = _find('COURSIVE_DAEMON', [exe, 'lib/$exe'], ['coursive/daemon/bin/$exe', 'daemon/bin/$exe']);
    if (bin == null) {
      _fail(l10n.daemonNotFound);
      return;
    }
    // A macOS app keeps the agent in Contents/Resources, beside Contents/MacOS.
    final agent = _find('COURSIVE_AGENT', ['agent/src/host.mjs', '../Resources/agent/src/host.mjs'], ['coursive/agent/src/host.mjs', 'agent/src/host.mjs']);
    final node = _findNode();
    // Without Node.js daemon still gets the agent, so the in-app runtime
    // install (docs/specs/0008-assistant-runtime-setup.md) can set it up.
    final args = ['-exit-on-stdin-eof'];
    if (agent != null) args.addAll(['-agent', agent]);
    if (node != null) args.addAll(['-node', node]);
    await _launch(bin, args, {
      'COURSIVE_TOKEN': token,
      ...await _macAssistantProxy(),
      if (Platform.isMacOS) 'PATH': macOSDaemonPath(Platform.environment['PATH']),
    });
  }

  Future<void> _spawnInWorkspace(Workspace ws) async {
    try {
      await ws.load();
    } catch (e) {
      _fail(l10n.daemonCannotReadAppDir(e));
      return;
    }
    if (!ws.installed) {
      state = DaemonState.setup;
      notifyListeners();
      return;
    }
    state = DaemonState.starting;
    notifyListeners();
    try {
      await ws.ensureAgent();
    } catch (e) {
      _log('agent sources: $e');
    }
    final (exe, args, env) = ws.guest([
      '${Workspace.guestNative}/libcoursive_daemon.so',
      '-exit-on-stdin-eof',
      '-data', ws.dataDir,
      '-library', ws.library,
      '-agent', '${ws.agentDir}/src/host.mjs',
    ], env: {
      'COURSIVE_TOKEN': token,
      if (ws.device.isNotEmpty) 'COURSIVE_DEVICE': ws.device,
    });
    await _launch(exe, args, env);
  }

  Future<void> _launch(String exe, List<String> args, Map<String, String> env) async {
    state = DaemonState.starting;
    notifyListeners();
    try {
      _proc = await Process.start(exe, args, environment: env);
    } catch (e) {
      _fail(l10n.daemonCannotStart(e));
      return;
    }
    final proc = _proc!;
    proc.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(_log);
    proc.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      const ready = 'COURSIVE_READY ';
      if (line.startsWith(ready)) {
        final info = jsonDecode(line.substring(ready.length)) as Map<String, dynamic>;
        _connected(info);
      } else {
        _log(line);
      }
    });
    unawaited(proc.exitCode.then((code) async {
      if (_disposed) return;
      if (_proc == proc) _proc = null;
      _log('daemon exited with code $code');
      state = DaemonState.starting;
      notifyListeners();
      _restarts++;
      if (_restarts > 5) {
        _fail(l10n.daemonKeepsExiting(code));
        return;
      }
      final retry = _retry = Completer<void>();
      await retry.future.timeout(
        Duration(milliseconds: 400 * _restarts * _restarts),
        onTimeout: () {},
      );
      _retry = null;
      if (!_disposed) {
        _ready = Completer();
        await _spawn();
      }
    }));
  }

  String? providerSettingsKey;

  void _connected(Map<String, dynamic> info) {
    providerSettingsKey = info['settingsKey'] as String?;
    token = info['token'] as String? ?? token;
    port = info['port'] as int;
    libraryRoot = info['library'] as String? ?? '';
    state = DaemonState.ready;
    error = null;
    _restarts = 0;
    if (!_ready.isCompleted) _ready.complete();
    notifyListeners();
  }

  void _log(String line) {
    log.add(line);
    if (log.length > 400) log.removeRange(0, log.length - 400);
    if (kDebugMode) debugPrint('[daemon] $line');
  }

  void _fail(String msg) {
    state = DaemonState.failed;
    error = msg;
    if (!_ready.isCompleted) {
      _ready.future.ignore(); // the failed state already reports it
      _ready.completeError(msg);
    }
    notifyListeners();
  }

  // Wake a pending retry without starting two owners of the same library.
  void retryStartup() {
    final retry = _retry;
    if (retry != null && !retry.isCompleted) retry.complete();
  }

  Future<void> restart() async {
    _restarts = 0;
    _ready = Completer();
    final old = _proc;
    _proc = null;
    if (old != null) {
      old.kill(ProcessSignal.sigterm);
      return; // exit handler respawns
    }
    await _spawn();
  }

  @override
  void dispose() {
    _disposed = true;
    if (MobilePlatform.embedded) {
      MobilePlatform.iosChannel.setMethodCallHandler(null);
      unawaited(MobilePlatform.iosChannel.invokeMethod<void>('stop').catchError((Object error) {
        _log('Embedded daemon shutdown: $error');
      }));
    }
    _proc?.stdin.close(); // daemon exits on stdin EOF
    _proc?.kill(ProcessSignal.sigterm);
    super.dispose();
  }
}

/// Finder does not load shell profiles. Preserve explicit tool precedence and
/// include the standard package-manager locations for daemon child processes.
String macOSDaemonPath(String? inherited) => <String>{
  ...?inherited?.split(':').where((part) => part.isNotEmpty),
  '/opt/homebrew/bin',
  '/usr/local/bin',
  '/usr/bin',
  '/bin',
  '/usr/sbin',
  '/sbin',
}.join(':');
