import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'shell_navigation.dart';

/// Device-local presentation data. Never used to construct a client, decide
/// library ownership, replay actions or restore a writable document.
class HomeSnapshot {
  HomeSnapshot(this._prefs, {String? environment})
    : _active =
          'dashboard.active.${sha256.convert(utf8.encode(environment ?? [Platform.environment['HOME'], Platform.environment['USERPROFILE'], Platform.environment['XDG_DATA_HOME']].join('|')))}' {
    final id = _prefs.get(_active);
    if (id is String) select(id);
  }
  final SharedPreferences _prefs;
  final String _active;
  String library = '';
  String page = 'home';
  List<Course> courses = const [];
  List<Map<String, dynamic>> canvases = const [];
  bool valid = false;
  static const _limit = 256 * 1024;
  String get _key => 'dashboard.library.$library';
  static bool _validId(String value) => value.isNotEmpty && value.length <= 256;

  static Map<String, dynamic> _canvas(Map item) {
    final id = item['id'], title = item['title'];
    if (id is! String ||
        !_validId(id) ||
        title is! String ||
        title.length > 512) {
      throw const FormatException();
    }
    return {
      'id': id,
      'title': title,
      'kind': item['kind'] == 'lecture' ? 'lecture' : 'notebook',
      'pinned': item['pinned'] == true,
      'pack_ids':
          (item['pack_ids'] as List?)
              ?.whereType<String>()
              .where(_validId)
              .take(8)
              .toList() ??
          [],
      for (final k in [
        'card_count',
        'pending_drafts',
        'updated_at',
        'last_opened_at',
      ])
        if (item[k] case final int n when n >= 0 && n < 8640000000000) k: n,
    };
  }

  static Course _display(Course c) {
    if (!_validId(c.id)) throw const FormatException();
    return Course({
      'id': c.id,
      'title': c.title,
      'term': c.term,
      'pinned': c.pinned,
      'hidden': c.hidden,
      'color': c.color,
      'progress': c.progress,
      'lecture_total': c.lectureTotal,
      'last_learn_at': c.lastLearnAt,
    });
  }

  void select(String id) {
    library = _validId(id) ? id : '';
    valid = false;
    page = 'home';
    courses = const [];
    canvases = const [];
    if (library.isEmpty) return;
    try {
      final raw = _prefs.getString(_key);
      if (raw == null || raw.length > _limit) return;
      final data = jsonDecode(raw) as Map;
      if (data['version'] != 1 ||
          data['library'] != id ||
          !Tabs.names.contains(data['page'])) {
        return;
      }
      final rows = (data['canvases'] as List)
          .cast<Map>()
          .take(40)
          .map(_canvas)
          .toList();
      final packs = (data['courses'] as List)
          .cast<Map<String, dynamic>>()
          .take(384)
          .map((m) => _display(Course(m)))
          .toList();
      page = data['page'] as String;
      courses = packs;
      canvases = rows;
      valid = true;
    } catch (_) {
      // A partial or obsolete cache is equivalent to a first launch.
    }
  }

  void activate(String id) {
    if (library != id) select(id);
    unawaited(_remember());
  }

  Future<void> _remember() async {
    try {
      await _prefs.setString(_active, library);
    } catch (_) {}
  }

  Future<void> save({List<Course>? packs, List? rows, String? tab}) async {
    if (library.isEmpty) return;
    try {
      if (packs != null) courses = packs.take(384).map(_display).toList();
      if (rows != null) {
        canvases = rows.cast<Map>().take(40).map(_canvas).toList();
      }
      if (tab != null && Tabs.names.contains(tab)) page = tab;
      final body = jsonEncode({
        'version': 1,
        'library': library,
        'page': page,
        'courses': [for (final c in courses) c.j],
        'canvases': canvases,
      });
      if (utf8.encode(body).length <= _limit && body != _prefs.get(_key)) {
        valid = true;
        await _prefs.setString(_key, body);
      }
    } catch (_) {
      // Rendering live data must not depend on the preferences store.
    }
  }
}
