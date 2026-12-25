import 'dart:async';

import 'package:flutter/material.dart';

import 'api.dart';
import 'app_state.dart';
import '../l10n/l10n.dart';

/// One place a plugin appears outside the chat: an action on a surface, a
/// note view, an exporter or a page (docs/specs/0004-plugin-platform.md).
class PluginEntry {
  PluginEntry(this.plugin, this.kind, Map e)
      : raw = e.cast<String, dynamic>(),
        id = '${e['id']}',
        title = '${e['title']}',
        icon = '${e['icon'] ?? 'extension'}',
        action = '${e['action']}',
        surface = '${e['surface'] ?? ''}',
        scope = '${e['scope'] ?? ''}';
  final Map<String, dynamic> plugin;

  /// actions, noteViews, exporters, pages or slots.
  final String kind;
  final Map<String, dynamic> raw;
  final String id, title, icon, action, surface, scope;
  String get pluginId => '${plugin['id']}';
  String get pluginTitle => '${plugin['title']}';
  String get target => '${raw['target'] ?? ''}';
  String get renderer => '${raw['renderer'] ?? 'declarative'}';
  String get route => '${raw['route'] ?? 'plugin:$pluginId:$id'}';
  int get order => raw['order'] is num ? (raw['order'] as num).toInt() : 100;
  int get priority => raw['priority'] is num ? (raw['priority'] as num).toInt() : 0;
  String get mode => '${raw['mode'] ?? 'list'}';
  String get slotKey => '${raw['key'] ?? id}';
  List<String> get requiredServices => [for (final x in jsonList(raw['required_services'])) '$x'];
  List<String> get requiredPermissions => [for (final x in jsonList(raw['required_permissions'])) '$x'];
  List<String> get availableOn => [for (final x in jsonList(raw['available_on'])) '$x'];
  String get minHostVersion => '${raw['min_host_version'] ?? ''}';
  String get fallbackRoute => '${raw['fallback_route'] ?? ''}';
}

/// Installed plugins and the plugin routes of the agent host.
class PluginStore extends ChangeNotifier {
  PluginStore(this.app) {
    app.addListener(_onApp);
    _onApp();
  }
  final AppState app;

  List<Map<String, dynamic>> installed = [];
  bool allowThirdParty = false;
  bool loaded = false;
  Object? error;
  StreamSubscription? _sub;
  final _notices = StreamController<String>.broadcast();

  /// Short messages from plugins (`coursive.notify`), shown as snackbars.
  Stream<String> get notices => _notices.stream;

  bool get ready => app.agentReady;

  void _onApp() {
    if (_sub != null || !app.agentReady) return;
    _sub = app.events.listen((e) {
      if (e['type'] != 'plugin_event') return;
      final Object? d = e['data'];
      if (d is! Map<String, Object?> || d['plugin'] is! String) return;
      switch (d['kind']) {
        case 'status':
          setStatus('${d['plugin']}', d['status']);
        case 'notify':
          final p = byId('${d['plugin']}');
          final text = d['text'];
          if (text is! String) return;
          _notices.add(p == null ? text : l10n.pluginContextLine('${p['title']}', text));
      }
    });
    load();
  }

  @override
  void dispose() {
    ++_generation;
    app.removeListener(_onApp);
    _sub?.cancel();
    _notices.close();
    super.dispose();
  }

  Map<String, dynamic>? byId(String id) {
    for (final p in installed) {
      if (p['id'] == id) return p;
    }
    return null;
  }

  /// Plugins that are loaded and working.
  Iterable<Map<String, dynamic>> get active => installed.where((p) => p['state'] == 'enabled');

  /// Plugins waiting for consent or failing to load.
  int get attention => installed.where((p) => p['state'] == 'needs_consent' || p['state'] == 'error').length;

  void setStatus(String id, Object? status) {
    final p = byId(id);
    if (p == null) return;
    p['status'] = status;
    notifyListeners();
  }

  int _generation = 0;
  List<Map<String, dynamic>> services = [];

  Future<void> load() async {
    final generation = ++_generation;
    try {
      final Object? r = await app.api.get('/api/plugins/resolved');
      if (generation != _generation) return;
      if (r is! Map<String, Object?>) throw FormatException(l10n.commonTryAgain);
      services = jsonList(r['services']).whereType<Map<String, Object?>>().toList();
      installed = jsonList(r['plugins']).whereType<Map<String, Object?>>().toList();
      allowThirdParty = r['allow_third_party'] == true;
      error = null;
    } catch (e) {
      if (generation != _generation) return;
      installed = [];
      services = [];
      error = e;
    }
    loaded = true;
    notifyListeners();
  }

  /// Contributions of active plugins. [kind] is a key of `contributes`.
  List<PluginEntry> entries(String kind, {String? surface, String? scope}) => [
        for (final p in active)
          if (p['contributes'] case final Map<String, Object?> contributions)
          for (final e in jsonList(contributions[kind]))
            if (e is Map && (surface == null || e['surface'] == surface) && (scope == null || e['scope'] == scope)) PluginEntry(p, kind, e),
      ];

  /// The plugin owning a prefixed tool name (`<id>__<tool>`).
  Map<String, dynamic>? toolPlugin(String name) {
    final i = name.indexOf('__');
    return i <= 0 ? null : byId(name.substring(0, i));
  }

  String? toolLabel(String name) {
    for (final t in jsonList(toolPlugin(name)?['tools'])) {
      if (t is Map && t['name'] == name) return '${t['label']}';
    }
    return null;
  }

  /// Whether an active plugin renders `coursive-view` blocks of [kind] in Markdown.
  bool rendersBlock(String kind) => active.any((p) {
    final Object? contributions = p['contributes'];
    return contributions is Map<String, Object?> && jsonList(contributions['blocks']).contains(kind);
  });

  Future<Map<String, dynamic>> catalog() async => (await app.api.get('/agent/plugins/catalog') as Map).cast<String, dynamic>();

  /// Fetches and validates a package; nothing is installed until [confirm].
  Future<Map<String, dynamic>> preview(String source) async =>
      (await app.api.post('/agent/plugins/install', {'source': source}, const Duration(minutes: 5)) as Map).cast<String, dynamic>();

  Future<Map<String, dynamic>> confirm(String token, {List<String> added = const []}) async {
    final r = (await app.api.post('/agent/plugins/install/confirm', {'token': token, 'added_permissions': added}, const Duration(minutes: 6)) as Map).cast<String, dynamic>();
    await load();
    return byId('${r['id']}') ?? r;
  }

  Future<Map<String, dynamic>> update(String id, Map<String, dynamic> body) async {
    final r = (await app.api.put('/agent/plugins/$id', body) as Map).cast<String, dynamic>();
    await load();
    return byId('${r['id']}') ?? r;
  }

  Future<void> uninstall(String id) async {
    await app.api.delete('/agent/plugins/$id');
    await load();
  }

  Future<void> setThirdParty(bool allow) async {
    final r = await app.api.put('/agent/plugins/third-party', {'allow': allow}) as Map;
    allowThirdParty = r['allow_third_party'] == true;
    notifyListeners();
  }

  Future<void> addCatalog(String url) => app.api.post('/agent/plugins/catalogs', {'url': url});
  Future<void> removeCatalog(String url) => app.api.post('/agent/plugins/catalogs/remove', {'url': url});

  /// Runs a contributed action; the result holds one of view, prompt, open
  /// or toast (and optionally a new status).
  Future<Map<String, dynamic>> run(PluginEntry e, Map<String, dynamic> context) async {
    final r = (await app.api.post('/agent/plugins/${e.pluginId}/actions/${e.action}', {'context': context}, const Duration(seconds: 75)) as Map).cast<String, dynamic>();
    if (r['state'] is Map) setStatus(e.pluginId, r['state']);
    return r;
  }
}

final pluginCategories = {
  'notes': l10n.commonNotes,
  'visualize': l10n.pluginCategoryVisualize,
  'review': l10n.pluginCategoryReview,
  'programming': l10n.pluginCategoryProgramming,
  'connector': l10n.pluginCategoryConnector,
  'tutor': l10n.pluginCategoryTutor,
  'assignment': l10n.commonAssignments,
};

const permissionIcons = <String, IconData>{
  'library.read': Icons.local_library_outlined,
  'library.write': Icons.edit_note_rounded,
  'views': Icons.dashboard_customize_outlined,
  'localhost': Icons.lan_outlined,
  'exec': Icons.terminal_rounded,
  'workspace': Icons.create_new_folder_outlined,
  'network': Icons.public_rounded,
  'folder': Icons.folder_open_outlined,
};

/// Permissions that reach outside the app are shown with emphasis.
const sensitivePermissions = {'exec', 'network', 'folder', 'localhost'};
