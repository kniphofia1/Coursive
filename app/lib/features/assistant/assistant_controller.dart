import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../core/activity_tracker.dart';
import '../../core/api.dart';
import '../../core/chat_core.dart';
import '../../core/app_state.dart';
import '../../core/format.dart';
import 'bot_avatar.dart';
import '../../l10n/l10n.dart';

import '../chat/chat_message.dart';
export '../chat/chat_message.dart';

class ChatSession {
  ChatSession(this.j);
  final Map<String, dynamic> j;
  String? get spaceId => j['spaceId'] as String?;
  String? get canvasId => j['canvasId'] as String?;
  String get id => '${j['id']}';
  String get title => '${j['title'] ?? l10n.chatNew}';
  String get kind => '${j['kind'] ?? 'chat'}';
  String get courseId => '${j['course_id'] ?? ''}';
  String get course => '${j['course'] ?? ''}';
  DateTime get modified =>
      DateTime.tryParse('${j['modified']}')?.toLocal() ?? DateTime.fromMillisecondsSinceEpoch(0);
  int get messages => (j['messages'] as num?)?.toInt() ?? 0;
}

/// Talks to the embedded Pi agent host (proxied by daemon under /agent).
class AssistantController extends ChangeNotifier {
  final core = ChatCoreController();
  final references = <String, String>{};
  String get thread => sessionId ?? 'new-$view-${pendingCourse?.id ?? ""}';
  void reference(String key, String? label) {
    if (label == null) {
      references.remove(key);
    } else {
      references[key] = label;
    }
    notifyListeners();
  }

  ChatTurn? branchOf(ChatMessage user) => core.store.path
      .where(
        (turn) => user.turnId != null
            ? turn['id'] == user.turnId
            : user.runId != null && turn['runId'] == user.runId,
      )
      .firstOrNull;

  Future<bool> detach(ChatMessage user, Map file) async {
    final id = sessionId;
    final turn = branchOf(user);
    if (id == null || turn == null || busy || loadingSession) return false;
    loadingSession = true;
    notifyListeners();
    try {
      final next = await app.api.post('/agent/sessions/${Uri.encodeComponent(id)}/detach', {
        'turnId': turn['id'],
        'expected': core.store.activeLeafId,
        'hash': file['sha256'] ?? file['materialId'],
      });
      if (id == sessionId && !_disposed) {
        core.store.restore(next as Map);
        user.files = List<Map>.from(branchOf(user)?['files'] ?? []);
      }
      return true;
    } finally {
      if (id == sessionId && !_disposed) {
        loadingSession = false;
        notifyListeners();
      }
    }
  }

  Future<void> switchBranch(String leaf) async {
    final id = sessionId;
    if (id == null || busy || loadingSession) return;
    loadingSession = true;
    notifyListeners();
    try {
      await app.api.post('/agent/sessions/${Uri.encodeComponent(id)}/branch', {
        'leaf': leaf,
        'expected': core.store.activeLeafId,
      });
    } finally {
      if (id == sessionId && !_disposed) {
        loadingSession = false;
        await openSession(id);
      }
    }
  }

  AssistantController(this.app, this.screen, this.players) {
    app.addListener(_onApp);
    screen.addListener(_followScreen);
    _events = app.events.listen(_onAppEvent);
  }
  final AppState app;
  final ScreenContext screen;
  final PlayerHub players;

  List<ChatSession> sessions = [];
  String? sessionId;
  List<ChatMessage> messages = [];
  bool loadingSession = false;

  /// Token, cost and context usage of the open session (from Pi's session stats).
  Map<String, dynamic>? stats;
  bool compacting = false;
  Map<String, dynamic>? models;
  Object? modelsError;
  StreamSubscription<Map<String, dynamic>>? _stream;
  Completer<void>? _streamDone;
  StreamSubscription? _events;
  bool _wasReady = false;
  bool _disposed = false;

  bool get ready => app.agentReady;
  bool get busy => messages.isNotEmpty && messages.last.streaming;
  String get agentState => '${app.agent['state'] ?? 'starting'}';
  String get agentError => '${app.agent['error'] ?? ''}';

  List<Map<String, dynamic>> get providers =>
      jsonList(models?['providers']).whereType<Map>().map((entry) => entry.cast<String, dynamic>()).toList();

  Map<String, dynamic>? get selected => models?['selected'] as Map<String, dynamic>?;
  String get modelLabel {
    final s = selected;
    if (s == null) return l10n.modelNone;
    return '${s['model']}';
  }

  String get thinking => '${(models?['prefs'] as Map?)?['thinking'] ?? 'medium'}';

  /// How the assistant's changes run: 'auto' at once with 撤销, 'ask' as
  /// cards the user applies (docs/specs/0016-agent-acts.md).
  String get approval => (models?['prefs'] as Map?)?['approval'] == 'ask' ? 'ask' : 'auto';

  /// Switches [approval], showing the new mode before the agent answers.
  Future<void> setApproval(String mode) async {
    final prefs = models?['prefs'];
    final was = approval;
    if (prefs is Map) {
      prefs['approval'] = mode;
      notifyListeners();
    }
    try {
      await setPrefs({'approval': mode});
    } catch (_) {
      if (prefs is Map) prefs['approval'] = was;
      notifyListeners();
      rethrow;
    }
  }

  void _onApp() {
    if (ready && !_wasReady) {
      _wasReady = true;
      unawaited(refreshSessions());
      unawaited(loadModels());
      unawaited(
        loadBot(openThread: _selection == 0 && view == 'bot' && sessionId == null && messages.isEmpty),
      );
      if (_appState != null) unawaited(pushAppState(_appState!));
    } else if (!ready) {
      _wasReady = false;
    }
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  // ---- models ----

  Future<void> _preferenceWrite = Future.value();
  int _prefsGeneration = 0;
  Object? _preferenceError;

  Future<void> loadModels() async {
    final generation = _prefsGeneration;
    await _preferenceWrite;
    try {
      final result = (await app.api.get('/agent/models') as Map).cast<String, dynamic>();
      if (generation != _prefsGeneration) return;
      models = result;
      modelsError = null;
    } catch (e) {
      modelsError = e;
    }
    notifyListeners();
  }

  Future<void> waitForPreferences() async {
    await _preferenceWrite;
    if (_preferenceError != null) throw StateError(l10n.modelPrefsSaveFailed);
  }

  Future<void> setPrefs(Map<String, dynamic> patch) {
    final changesModel = patch.containsKey('provider') || patch.containsKey('model');
    ++_prefsGeneration;
    final write = _preferenceWrite.then((_) async {
      models = (await app.api.put('/agent/prefs', patch) as Map).cast<String, dynamic>();
      modelsError = null;
      if (changesModel) _preferenceError = null;
      notifyListeners();
    });
    _preferenceWrite = write.catchError((Object e) {
      modelsError = e;
      if (changesModel) _preferenceError = e;
      notifyListeners();
    });
    return write;
  }

  Future<void> setKey(String provider, String key) async {
    models = (await app.api.saveProvider(provider, {'api_key': key}, keyOnly: true) as Map)
        .cast<String, dynamic>();
    notifyListeners();
  }

  Future<void> upsertProvider(String id, Map<String, dynamic> body) async {
    models = (await app.api.saveProvider(id, body) as Map).cast<String, dynamic>();
    notifyListeners();
  }

  Future<void> removeProvider(String id) async {
    models = (await app.api.removeProvider(id) as Map).cast<String, dynamic>();
    notifyListeners();
  }

  /// Model IDs offered by an endpoint, enriched with models.dev metadata.
  Future<List<Map<String, dynamic>>> discover({
    String? provider,
    String? baseUrl,
    String? api,
    String? apiKey,
    String? catalogId,
  }) async {
    final r = await app.api.discoverProvider({
      'provider': ?provider,
      'base_url': ?baseUrl,
      'api': ?api,
      'api_key': ?apiKey,
      'catalog_id': ?catalogId,
    }) as Map;
    return jsonList(r['models']).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  List<Map<String, dynamic>>? _catalog;

  /// models.dev provider directory (cached by the agent host for a day).
  Future<List<Map<String, dynamic>>> catalogProviders({bool refresh = false}) async {
    if (_catalog != null && !refresh) return _catalog!;
    final r = await app.api.get('/agent/catalog/providers', refresh ? {'refresh': '1'} : null) as Map;
    return _catalog = jsonList(r['providers'])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
  }

  Future<List<Map<String, dynamic>>> catalogModels(String id) async {
    final r = await app.api.get('/agent/catalog/providers/${Uri.encodeComponent(id)}/models') as Map;
    return jsonList(r['models']).whereType<Map>().map((e) => e.cast<String, dynamic>()).toList();
  }

  /// Metadata of the selected model from the provider registry.
  Map<String, dynamic>? get explicitModelChoice {
    final prefs = models?['prefs'] as Map?;
    final provider = prefs?['provider'];
    final model = prefs?['model'];
    if (provider is! String || provider.isEmpty || model is! String || model.isEmpty) {
      return null;
    }
    return {'provider': provider, 'model': model};
  }

  Map<String, dynamic>? get selectedModelInfo {
    final s = selected;
    if (s == null) return null;
    for (final p in providers) {
      if (p['id'] != s['provider']) continue;
      for (final m in jsonList(p['models']).whereType<Map>()) {
        if (m['id'] == s['model']) return m.cast<String, dynamic>();
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> testProvider(String id, String model) async =>
      (await app.api.post('/agent/providers/${Uri.encodeComponent(id)}/test', {'model': model}) as Map)
          .cast<String, dynamic>();

  /// Copies custom providers and API keys from the Pi CLI; returns a summary.
  Future<String> importPi() async {
    final r = (await app.api.post('/agent/import/pi') as Map).cast<String, dynamic>();
    models = (r['models'] as Map).cast<String, dynamic>();
    notifyListeners();
    final imp = (r['imported'] as Map?) ?? const {};
    return l10n.modelsImported(imp['providers'] ?? 0, imp['keys'] ?? 0);
  }

  // ---- the resident bot (docs/specs/0007-resident-bot-and-course-agents.md) ----

  /// GET /agent/bot: name, shape, color, persona, session_id, memory switches.
  Map<String, dynamic> bot = const {};
  String get botName => '${bot['name'] ?? l10n.botDefaultName}';
  String get botShape => '${bot['shape'] ?? kDefaultBotShape}';
  String get botColor => '${bot['color'] ?? 'theme'}';
  bool consolidating = false;

  /// 'bot' shows the bot's single thread; 'sessions' course agents and chats.
  int _selection = 0;
  String view = 'bot';

  /// The course of a course agent not yet started (it starts with the first message).
  ({String id, String title})? pendingCourse;

  /// The course of the open conversation, when it is a course agent.
  ({String id, String title})? course;

  /// The course agent last left for the bot, which the panel offers back.
  ({String id, String title})? recentCourse;

  bool composerFocused = false;
  DateTime? _happyUntil, _confusedUntil;
  Timer? _moodTimer;

  /// Memory files changed (by the bot or a consolidation run); the bot page reloads.
  final memoryChanged = ValueNotifier<int>(0);

  final _appOps = StreamController<Map<String, dynamic>>.broadcast();

  /// App operations from tool results as they happen (never from history).
  Stream<Map<String, dynamic>> get appOps => _appOps.stream;

  BotMood get mood {
    final now = DateTime.now();
    if (busy) {
      final r = messages.last;
      if (r.blocks.any((b) => b.kind == 'tool' && b.running)) {
        return BotMood.working;
      }
      final b = r.lastBlock;
      if (b != null && b.kind == 'text' && b.text.isNotEmpty) {
        return BotMood.talking;
      }
      return BotMood.thinking;
    }
    if (_confusedUntil != null && now.isBefore(_confusedUntil!)) {
      return BotMood.confused;
    }
    if (_happyUntil != null && now.isBefore(_happyUntil!)) return BotMood.happy;
    if (consolidating) return BotMood.dreaming;
    if (pendingProposals > 0) return BotMood.notify;
    if (composerFocused) return BotMood.listening;
    return BotMood.idle;
  }

  /// Cards in the open conversation that still wait for the user.
  int get pendingProposals {
    var n = 0;
    for (final m in messages) {
      for (final b in m.blocks) {
        if (b.proposal?['state'] == 'pending') n++;
      }
    }
    return n;
  }

  void _flash({bool happy = false, bool confused = false}) {
    final until = DateTime.now().add(const Duration(milliseconds: 2400));
    if (happy) _happyUntil = until;
    if (confused) _confusedUntil = until;
    _moodTimer?.cancel();
    _moodTimer = Timer(const Duration(milliseconds: 2500), notifyListeners);
  }

  void setComposerFocused(bool v) {
    if (v == composerFocused) return;
    composerFocused = v;
    notifyListeners();
  }

  void _onAppEvent(Map<String, dynamic> e) {
    if (e['type'] != 'bot_event') return;
    final d = (e['data'] as Map?)?.cast<String, dynamic>() ?? const {};
    switch (d['kind']) {
      case 'consolidating':
        consolidating = true;
      case 'consolidated':
      case 'failed':
        consolidating = false;
        memoryChanged.value++;
        unawaited(loadBot());
      case 'memory_changed':
        memoryChanged.value++;
    }
    notifyListeners();
  }

  Future<void> loadBot({bool openThread = false}) async {
    try {
      bot = (await app.api.get('/agent/bot') as Map).cast<String, dynamic>();
      consolidating = bot['consolidating'] == true;
      notifyListeners();
      final id = bot['session_id'];
      if (openThread &&
          id is String &&
          id.isNotEmpty &&
          _selection == 0 &&
          view == 'bot' &&
          sessionId == null) {
        await openSession(id);
      }
    } catch (_) {
      // Keep the last bot identity until the next agent-ready event.
    }
  }

  Future<void> updateBot(Map<String, dynamic> patch) async {
    bot = (await app.api.put('/agent/bot', patch) as Map).cast<String, dynamic>();
    notifyListeners();
  }

  /// Starts a new bot thread; memory stays.
  Future<void> resetBot() async {
    bot = (await app.api.post('/agent/bot/reset') as Map).cast<String, dynamic>();
    if (view == 'bot') _clear();
    notifyListeners();
  }

  Future<void> consolidateNow() async {
    bot = (await app.api.post('/agent/bot/memory/consolidate') as Map).cast<String, dynamic>();
    consolidating = bot['consolidating'] == true;
    notifyListeners();
  }

  Future<List<Map<String, dynamic>>> memoryFiles() async =>
      jsonList(await app.api.get('/agent/bot/memory'))
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();

  Future<Map<String, dynamic>> readMemory(String path) async =>
      (await app.api.get('/agent/bot/memory/file', {'path': path}) as Map).cast<String, dynamic>();

  Future<void> writeMemory(String path, String content, {String? baseHash}) async {
    await app.api.put('/agent/bot/memory/file', {'path': path, 'content': content, 'base_hash': ?baseHash});
    memoryChanged.value++;
  }

  Future<void> deleteMemory(String path) async {
    await app.api.call('DELETE', '/agent/bot/memory/file?path=${Uri.encodeQueryComponent(path)}');
    memoryChanged.value++;
  }

  Future<List<Map<String, dynamic>>> memoryRuns() async =>
      jsonList(await app.api.get('/agent/bot/memory/runs'))
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();

  Map<String, dynamic>? _appState;

  /// Sends the app preferences the bot may read (PUT /agent/app-state).
  Future<void> pushAppState(Map<String, dynamic> prefs) async {
    _appState = prefs;
    if (!ready) return;
    try {
      await app.api.put('/agent/app-state', prefs);
    } catch (_) {
      // The next connection resends _appState from memory.
    }
  }

  /// Returns to the bot's thread.
  Future<void> showBot() async {
    if (busy || view == 'bot') return;
    recentCourse = course ?? pendingCourse ?? recentCourse;
    view = 'bot';
    pendingCourse = null;
    _clear();
    notifyListeners();
    final id = bot['session_id'];
    if (id is String && id.isNotEmpty) await openSession(id);
  }

  /// An idle course agent follows the course on screen, so the panel never
  /// talks about one course while the page shows another.
  void _followScreen() {
    final id = screen.value['course_id'] ?? '';
    final title = screen.value['course'] ?? '';
    final current = course ?? pendingCourse;
    if (busy || view == 'bot' || current == null) return;
    if (id.isEmpty || title.isEmpty || id == current.id) return;
    unawaited(openCourseAgent(id, title));
  }

  /// Opens the latest conversation of a course's agent, or prepares a new one.
  Future<void> openCourseAgent(String courseId, String title, {bool fresh = false}) async {
    if (busy) return;
    final selection = ++_selection;
    view = 'sessions';
    await refreshSessions();
    if (selection != _selection || _disposed) return;
    final latest = fresh
        ? null
        : sessions.where((s) => s.kind == 'course' && s.courseId == courseId).firstOrNull;
    if (latest != null) {
      pendingCourse = null;
      await openSession(latest.id);
      return;
    }
    _clear();
    pendingCourse = (id: courseId, title: title);
    course = pendingCourse;
    notifyListeners();
  }

  void _clear() {
    _selection++;
    loadingSession = false;
    sessionId = null;
    core.store.restore({});
    references.clear();
    messages = [];
    stats = null;
    course = null;
  }

  Future<Map<String, dynamic>> _proposal(ChatBlock b, String action) async {
    final id = '${b.proposal?['id']}';
    final r = (await app.api.post('/agent/proposals/$id/$action') as Map).cast<String, dynamic>();
    final p = {...?b.proposal, 'state': r['state'], if (r['undoable'] is bool) 'undoable': r['undoable']};
    final result = (r['result'] as Map?)?.cast<String, dynamic>();
    b.details = {...?b.details, 'proposal': p, 'result': ?result};
    notifyListeners();
    if (result?['app'] is Map) {
      _appOps.add({'op': 'prefs', 'set': result!['app'], 'silent': true});
    }
    if (result?['app_op'] is Map) {
      _appOps.add((result!['app_op'] as Map).cast<String, dynamic>());
    }
    return r;
  }

  Future<void> applyProposal(ChatBlock b) async {
    await _proposal(b, 'apply');
    _flash(happy: true);
  }

  Future<void> dismissProposal(ChatBlock b) => _proposal(b, 'dismiss');

  Future<void> undoProposal(ChatBlock b) => _proposal(b, 'undo');

  /// Undoes an operation applied at once (its chip's 撤销).
  Future<void> undoApplied(ChatBlock b) async {
    final id = '${b.appOp?['proposal_id'] ?? ''}';
    if (id.isEmpty) return;
    final r = (await app.api.post('/agent/proposals/$id/undo') as Map).cast<String, dynamic>();
    b.details = {
      ...?b.details,
      'app': {...?b.appOp, 'undone': true},
    };
    final result = (r['result'] as Map?)?.cast<String, dynamic>();
    if (result?['app'] is Map) {
      _appOps.add({'op': 'prefs', 'set': result!['app'], 'silent': true});
    }
    if (result?['app_op'] is Map) {
      _appOps.add((result!['app_op'] as Map).cast<String, dynamic>());
    }
    notifyListeners();
  }

  // ---- sessions ----

  Future<void> refreshSessions() async {
    try {
      final Object? rows = await app.api.get('/agent/sessions');
      if (_disposed || rows is! List<Object?>) return;
      sessions = rows.whereType<Map<String, Object?>>().map(ChatSession.new).toList();
      notifyListeners();
    } catch (_) {
      // Retain the last session list until refresh or reconnect.
    }
  }

  void newChat() {
    if (busy) return;
    if (view == 'bot') view = 'sessions';
    _clear();
    final c = screen.value;
    // A new conversation on a course or lecture page starts as that course's agent.
    pendingCourse = (c['course_id'] ?? '').isNotEmpty
        ? (id: c['course_id']!, title: c['course'] ?? '')
        : null;
    course = pendingCourse;
    notifyListeners();
  }

  /// A new conversation that is not bound to a course.
  void newPlainChat() {
    if (busy) return;
    view = 'sessions';
    _clear();
    pendingCourse = null;
    notifyListeners();
  }

  Future<void> openSession(String id) async {
    if (busy) return;
    if (id != sessionId) references.clear();
    final selection = ++_selection;
    sessionId = id;
    loadingSession = true;
    messages = [];
    notifyListeners();
    try {
      final r = (await app.api.get('/agent/sessions/${Uri.encodeComponent(id)}') as Map)
          .cast<String, dynamic>();
      if (selection != _selection || _disposed) return;
      core.store.restore(r);
      messages = _fromHistory(jsonList(r['messages']));
      stats = (r['stats'] as Map?)?.cast<String, dynamic>();
      view = r['kind'] == 'bot' && id == bot['session_id'] ? 'bot' : 'sessions';
      final cid = '${r['course_id'] ?? ''}';
      course = cid.isEmpty ? null : (id: cid, title: '${r['course'] ?? ''}');
      pendingCourse = null;
    } catch (e) {
      if (selection != _selection || _disposed) return;
      messages = [ChatMessage.assistant()..error = l10n.chatReadFailure];
    }
    loadingSession = false;
    notifyListeners();
  }

  Future<void> deleteSession(String id) async {
    await app.api.delete('/agent/sessions/${Uri.encodeComponent(id)}');
    sessions.removeWhere((s) => s.id == id);
    if (sessionId == id) newPlainChat();
    notifyListeners();
  }

  List<ChatMessage> _fromHistory(List raw) {
    final out = <ChatMessage>[];
    final toolIndex = <String, ChatBlock>{};
    for (final m in raw.whereType<Map>()) {
      switch (m['role']) {
        case 'user':
          final user = ChatMessage.user('${m['text'] ?? ''}')..turnId = m['turnId'] as String?;
          user.files = List<Map>.from(branchOf(user)?['files'] ?? []);
          out.add(user);
        case 'assistant':
          // Consecutive assistant/tool messages render as one turn.
          final turn = out.isNotEmpty && out.last.role == 'assistant'
              ? out.last
              : (ChatMessage.assistant()..also(out.add));
          for (final b in jsonList(m['blocks']).whereType<Map>()) {
            switch (b['type']) {
              case 'text':
                if ('${b['text']}'.trim().isNotEmpty) {
                  turn.blocks.add(ChatBlock.text('${b['text']}'));
                }
              case 'thinking':
                if ('${b['text']}'.trim().isNotEmpty) {
                  turn.blocks.add(ChatBlock.thinking('${b['text']}'));
                }
              case 'tool':
                final tb = ChatBlock.tool(id: '${b['id']}', name: '${b['name']}', args: b['args']);
                toolIndex[tb.id] = tb;
                turn.blocks.add(tb);
            }
          }
          if (m['error'] != null) turn.error = '${m['error']}';
          if (m['usage'] is Map) {
            turn.usage = (m['usage'] as Map).cast<String, dynamic>();
          }
          turn.model = m['model']?.toString();
        case 'tool':
          final tb = toolIndex['${m['id']}'];
          if (tb != null) {
            tb.result = '${m['text'] ?? ''}';
            tb.error = m['error'] == true;
            if (m['details'] is Map) {
              tb.details = (m['details'] as Map).cast<String, dynamic>();
            }
          }
      }
    }
    return out;
  }

  // ---- chat ----

  Map<String, String> _context() {
    final c = <String, String>{...screen.value};
    final p = players.value;
    if (p != null) {
      c['player_lecture_id'] = p.lectureId;
      c['player_position'] = '${fmtClock(p.positionMs)} (${p.positionMs ~/ 1000}s)';
    }
    c['now'] = DateTime.now().toIso8601String().substring(0, 16);
    return c;
  }

  Future<void> send(String text) => submitTurn(text);
  Future<void> submitTurn(String text, {ChatMessage? replace}) async {
    final selection = _selection;
    final msg = text.trim();
    final activity = ActivityTracker.instance;
    await _preferenceWrite;
    if (_disposed || msg.isEmpty || selection != _selection || busy || loadingSession || !ready) {
      return;
    }
    if (_preferenceError != null) {
      final reply = ChatMessage.assistant()..error = l10n.modelPrefsSaveFailed;
      messages = [...messages, reply];
      notifyListeners();
      return;
    }
    activity?.count('ask', lectureId: players.value?.lectureId ?? '');
    final reply = ChatMessage.assistant()..streaming = true;
    final i = replace == null ? messages.length : messages.indexOf(replace);
    if (i < 0) return;
    final fork = replace == null ? null : branchOf(replace)?['id'];
    final user = replace != null && replace.text == msg ? replace : ChatMessage.user(msg);
    user.turnId = null;
    user.runId = ChatCoreController.runId();
    user.files = List.of(replace?.files ?? core.files);
    if (replace == null) core.sentFiles(app.api, thread);
    messages = [...messages.take(i), user, reply];
    notifyListeners();

    final done = _streamDone = Completer<void>();
    _stream = app.api
        .sse(
          '/agent/chat',
          method: 'POST',
          body: {
            'session_id': ?sessionId,
            if (sessionId == null && view == 'bot') 'agent': 'bot',
            if (sessionId == null && view != 'bot') 'course_id': ?pendingCourse?.id,
            if (explicitModelChoice case final choice?)
              'model_choice': {'provider': choice['provider'], 'model': choice['model']},
            'message': msg,
            if (user.files.isNotEmpty) 'files': user.files,
            'context': {
              ..._context(),
              if (references.isNotEmpty)
                'references': references.entries.map((e) => '${e.key} ${e.value}').join('\n'),
            },
            'runId': user.runId,
            if (fork != null) ...{'fork': fork, 'expected': core.store.activeLeafId},
          },
        )
        .listen(
          (e) => _onEvent(reply, e),
          onError: (Object e) {
            reply.error = errorText(e);
            _finish(reply, done);
          },
          onDone: () => _finish(reply, done),
          cancelOnError: true,
        );
    await done.future;
    if (!_disposed) unawaited(refreshSessions());
  }

  void _onEvent(ChatMessage r, Map<String, dynamic> e) {
    switch (e['type']) {
      case 'start':
        final Object? id = e['session_id'];
        if (id is! String || id.isEmpty) return;
        sessionId = id;
        r.model = e['model']?.toString();
        if (e['kind'] == 'bot') bot = {...bot, 'session_id': sessionId};
        if (pendingCourse != null) {
          course = pendingCourse;
          pendingCourse = null;
        }
      case 'block':
        r.error = null;
        r.blocks.add(e['kind'] == 'thinking' ? ChatBlock.thinking() : ChatBlock.text());
        r.status = null;
      case 'text':
        final Object? delta = e['delta'];
        if (delta is! String) return;
        final b = r.lastBlock;
        if (b == null || b.kind != 'text') r.blocks.add(ChatBlock.text());
        r.lastBlock!.text += delta;
      case 'thinking':
        final Object? delta = e['delta'];
        if (delta is! String) return;
        final b = r.lastBlock;
        if (b == null || b.kind != 'thinking') {
          r.blocks.add(ChatBlock.thinking());
        }
        r.lastBlock!.text += delta;
      case 'tool_call':
        r.blocks.add(ChatBlock.tool(id: '${e['id']}', name: '${e['name']}', args: e['args']));
      case 'tool_start':
        final b =
            _tool(r, '${e['id']}') ??
            (ChatBlock.tool(id: '${e['id']}', name: '${e['name']}', args: e['args'])..also(r.blocks.add));
        b.running = true;
      case 'tool_end':
        final b = _tool(r, '${e['id']}');
        if (b != null) {
          b.running = false;
          b.error = e['error'] == true;
          b.result = '${e['text'] ?? ''}';
          final Object? ms = e['ms'];
          b.ms = ms is num && ms.isFinite && ms >= 0 ? ms.toInt() : 0;
          if (e['details'] case final Map<String, Object?> details) {
            b.details = details;
          }
          final op = b.appOp;
          if (op != null && !b.error) _appOps.add(op);
        }
      case 'message_end':
        if (e['usage'] case final Map<String, Object?> usage) {
          num amount(Object? value) => value is num && value.isFinite && value >= 0 ? value : 0;
          final previous = r.usage;
          r.usage = {
            ...?previous,
            ...usage,
            for (final key in ['input', 'output', 'cost'])
              key: amount(previous?[key]) + amount(usage[key]),
          };
        }
        r.error = e['error']?.toString();
      case 'status':
        if (e['retrying'] == true) r.error = null;
        r.status = '${e['text']}';
      case 'error':
        r.error = '${e['message']}';
      case 'done':
        if (e['path'] != null) core.store.restore(e);
        if (e['stats'] case final Map<String, Object?> next) {
          stats = next;
        }
    }
    notifyListeners();
  }

  ChatBlock? _tool(ChatMessage r, String id) {
    for (final b in r.blocks.reversed) {
      if (b.kind == 'tool' && b.id == id) return b;
    }
    return null;
  }

  void _finish(ChatMessage r, Completer<void> done) {
    if (_streamDone != done) return;
    _streamDone = null;
    done.complete();
    if (r.streaming) {
      r.error == null ? _flash(happy: true) : _flash(confused: true);
    }
    r.streaming = false;
    r.status = null;
    for (final b in r.blocks) {
      b.running = false;
    }
    _stream = null;
    notifyListeners();
  }

  Future<void> stop() async {
    final id = sessionId;
    final stream = _stream;
    final done = _streamDone;
    final reply = messages.lastOrNull;
    if (stream == null || done == null || reply == null) return;
    try {
      if (id != null) {
        await app.api.post('/agent/sessions/${Uri.encodeComponent(id)}/abort');
      }
    } catch (error) {
      if (_streamDone == done) reply.error = errorText(error);
    } finally {
      // The abort response can arrive after the next turn has started.
      // Cancelling a subscription suppresses onDone, so settle it here.
      try {
        await stream.cancel();
      } finally {
        _finish(reply, done);
      }
    }
  }

  /// Summarises older turns so the conversation fits the context window again.
  Future<void> compact() async {
    final id = sessionId;
    if (id == null || busy || compacting) return;
    compacting = true;
    notifyListeners();
    try {
      final r = await app.api.post('/agent/sessions/${Uri.encodeComponent(id)}/compact') as Map;
      stats = (r['stats'] as Map?)?.cast<String, dynamic>();
    } finally {
      compacting = false;
      notifyListeners();
    }
  }

  /// Replay from the last question, preserving older paths.
  Future<void> retryLast() async {
    final last = messages.lastWhere((m) => m.role == 'user', orElse: () => ChatMessage.user(''));
    if (last.text.isEmpty) return;
    await submitTurn(last.text, replace: last);
  }

  @override
  void dispose() {
    _disposed = true;
    app.removeListener(_onApp);
    screen.removeListener(_followScreen);
    _stream?.cancel();
    _stream = null;
    _streamDone?.complete();
    _streamDone = null;
    _events?.cancel();
    _moodTimer?.cancel();
    _appOps.close();
    memoryChanged.dispose();
    super.dispose();
  }
}

extension _Also<T> on T {
  void also(void Function(T) f) => f(this);
}
