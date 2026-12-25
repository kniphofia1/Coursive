import 'fabric_parser.dart';

const transientFabricKeys = {'raw', 'expanded', 'filter', 'sort', 'desc'};
final fabricStateKey = RegExp(r'^_ui\.[0-9a-f]{16}\.[a-z][a-z0-9_]{0,31}$');

Map<String, String> savedFabricResponses(
  Map<String, String> values,
  Iterable<String> sources,
) {
  if (!values.keys.any((k) => k.startsWith('_ui.'))) return values;
  final counts = <String, int>{};
  final hashes = {
    for (final text in sources)
      for (final block in fabricBlocks(text, tier0: true, counts: counts))
        if (!block.fallback) block.hash,
  };
  return {
    for (final e in values.entries)
      if (!e.key.startsWith('_ui.') ||
          fabricStateKey.hasMatch(e.key) &&
              !transientFabricKeys.contains(e.key.split('.').last) &&
              hashes.contains(e.key.split('.')[1]))
        e.key: e.value,
  };
}

abstract class UiFabricStateStore {
  Map<String, String> snapshot(String scope, String hash);
  void write(String scope, String hash, String key, String value);
  void bind(String scope, FabricBlock block) {}
}

/// A bounded session cache. Only append-only growth of the same streaming
/// block inherits picks. A replacement answer does not inherit stale answers.
class UiFabricSessionStore extends UiFabricStateStore {
  final _states = <(String, String), Map<String, String>>{};
  final _live = <(String, int), FabricBlock>{};
  @override
  void bind(String scope, FabricBlock block) {
    if (block.tier0 || block.fallback) return;
    final slot = (scope, block.index);
    final previous = _live.remove(slot);
    if (previous != null &&
        block.kind == previous.kind &&
        block.source.startsWith(previous.source) &&
        previous.hash != block.hash) {
      final values = _states.remove((scope, previous.hash));
      if (values != null) _states[(scope, block.hash)] = values;
    }
    if (!block.closed) _live[slot] = block;
    if (_live.length > 64) _live.remove(_live.keys.first);
  }

  @override
  Map<String, String> snapshot(String scope, String hash) =>
      Map.unmodifiable(_states[(scope, hash)] ?? const <String, String>{});
  @override
  void write(String scope, String hash, String key, String value) {
    final id = (scope, hash);
    final values = _states.remove(id) ?? {};
    values[key] = value;
    _states[id] = values;
    if (_states.length > 512) _states.remove(_states.keys.first);
  }
}
