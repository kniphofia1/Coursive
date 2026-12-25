import 'dart:convert';
import 'dart:io';

import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/plugins/selection_context.dart';
import 'package:coursive/features/plugins/plugin_contributions.dart';
import 'package:flutter_test/flutter_test.dart';

/// The canonical plugin-manifest fixtures (docs/schemas/plugin-manifest.v3.schema.json).
/// The daemon and the assistant host validate the same files, so a manifest the
/// app can read is a manifest they accepted.
Directory fixturesDir() {
  for (final candidate in [
    '${Directory.current.path}/../daemon/internal/pluginfabric/testdata',
    '${Directory.current.path}/daemon/internal/pluginfabric/testdata',
  ]) {
    final dir = Directory(candidate);
    if (dir.existsSync()) return dir;
  }
  fail('找不到 daemon/internal/pluginfabric/testdata：请从仓库根目录或 app/ 运行 flutter test');
}

const _groups = {'navigation', 'pages', 'slots', 'tools', 'views', 'actions', 'settings', 'sources'};

List<Map<String, dynamic>> _cases(Directory dir) {
  final index = jsonDecode(File('${dir.path}/cases.json').readAsStringSync()) as Map;
  expect(index['schema'], 'coursive/plugin-manifest@3');
  return [for (final c in index['cases'] as List) (c as Map).cast<String, dynamic>()];
}

Map<String, dynamic> _manifest(Directory dir, String file) =>
    (jsonDecode(File('${dir.path}/$file').readAsStringSync()) as Map).cast<String, dynamic>();

bool _insidePackage(Object? path) {
  if (path is! String) return false;
  var p = path;
  while (p.startsWith('./')) {
    p = p.substring(2);
  }
  if (p.isEmpty || p.startsWith('/') || p.contains(r'\')) return false;
  if (p.length > 1 && p[1] == ':') return false;
  return p.split('/').every((s) => s.isNotEmpty && s != '.' && s != '..');
}

void main() {
  test('the app reads every shared manifest fixture', () {
    final dir = fixturesDir();
    final cases = _cases(dir);
    expect(cases.where((c) => c['code'] == null), isNotEmpty, reason: '至少有一个通过的清单');
    expect(cases.where((c) => c['code'] != null), isNotEmpty, reason: '至少有一个被拒绝的清单');
    for (final c in cases) {
      final manifest = _manifest(dir, '${c['file']}');
      expect(manifest.containsKey('coursive') || c['code'] == 'manifest-missing', isTrue, reason: '${c['file']}');
    }
  });

  test('a valid canonical manifest keeps the shape the plugin store consumes', () {
    final dir = fixturesDir();
    for (final c in _cases(dir).where((c) => c['code'] == null)) {
      final file = '${c['file']}';
      final manifest = _manifest(dir, file);
      final plugin = (manifest['coursive'] as Map).cast<String, dynamic>();
      expect(plugin['id'], isA<String>(), reason: file);
      expect(plugin['api'], isA<String>(), reason: file);
      expect(manifest['version'], isA<String>(), reason: file);

      for (final runtime in (plugin['runtime'] as List? ?? const [])) {
        final entry = (runtime as Map)['entry'];
        final paths = entry is Map ? entry.values : [entry];
        for (final path in paths) {
          expect(_insidePackage(path), isTrue, reason: '$file: $path');
        }
      }

      final contributes = (plugin['contributes'] as Map?)?.cast<String, dynamic>() ?? const {};
      expect(contributes.keys.toSet().difference(_groups), isEmpty, reason: file);

      final pluginMap = {'id': plugin['id'], 'title': plugin['title']};
      for (final e in (contributes['actions'] as List? ?? const [])) {
        final entry = PluginEntry(pluginMap, 'actions', (e as Map));
        expect(entry.id, isNotEmpty, reason: file);
        expect(entry.action, isNotEmpty, reason: file);
      }
    }
  });

  test('the app catalog follows the schema exactly', () {
    final file = File('${fixturesDir().path}/../../../../docs/schemas/plugin-manifest.v3.schema.json');
    final slot = jsonDecode(file.readAsStringSync())[r'$defs']['slot']['allOf'][1];
    expect(uiSlotCatalog.keys, slot['properties']['target']['enum']);
    for (final e in uiSlotCatalog.entries) {
      final keyed = e.key == slot['if']['properties']['target']['const'];
      expect(e.value.name, slot[keyed ? 'then' : 'else']['properties']['mode']['const']);
    }
  });

  test('learning slots and modes agree with the host catalog', () {
    final dir = fixturesDir();
    for (final file in ['valid-learning.json', 'invalid-slot-mode.json', 'invalid-slot-target.json']) {
      final plugin = _manifest(dir, file)['coursive'] as Map<String, dynamic>;
      for (final slot in plugin['contributes']['slots'] as List) {
        final public = {...plugin, 'permissions': [for (final p in plugin['permissions'] ?? []) {'id': p}]};
        final entry = PluginEntry(public, 'slots', slot as Map);
        if (file == 'valid-learning.json' && entry.target != 'canvas.overlay') {
          expect(slotContribution(PluginEntry({...public, 'permissions': []}, 'slots', slot)), isNull);
        }
        expect(uiSlotCatalog[entry.target]?.name == entry.mode, file == 'valid-learning.json', reason: file);
        expect(slotContribution(entry) != null, file == 'valid-learning.json', reason: file);
      }
    }
  });

  test('selection contexts round trip only the selected passage', () {
    final data = File('${fixturesDir().path}/selection/cases.json').readAsStringSync();
    for (final c in jsonDecode(data) as List) {
      final value = c['value'] as Map<String, dynamic>;
      final selection = SelectionContext.parse(value);
      expect(selection != null, c['valid'], reason: c['name'] as String);
      if (selection == null) continue;
      expect(selection.toJson(), value);
      expect(() => selection.toJson()['quote'] = 'changed', throwsUnsupportedError);
    }
  });
}
