import 'package:flutter/widgets.dart';

import 'fabric_parser.dart';
import 'fabric_state.dart';

enum UiFabricSurface { sidebar, assistant, canvas, aside, reader }

typedef FabricPin = void Function(
  FabricBlock block,
  Map<String, String> localState,
);
typedef FabricResolver = Widget? Function(String kind, String id);

/// Renders one field. A selectable field joins the host's selection, so it
/// must appear in source order; generated or reordered text must not.
typedef FabricText = Widget Function(
  String text, {
  TextStyle? style,
  bool selectable,
});

class UiFabricContext {
  UiFabricContext(
    this.surface, {
    required this.scopeId,
    required this.store,
    this._interactive = true,
    this._lodScale = 1,
    this.viewport,
    this.scale,
    this.canInteract,
    this.onAskStep,
    this.allowed = fabricKinds,
    this.onPinBlock,
    this.onAskFollowup,
    this.onFollowEvidence,
    this.onSeek,
    this.resolveRef,
    this.prepareEvidence,
    this.blockKey,
    this.displayedTitle,
  });
  final UiFabricSurface surface;
  final String scopeId;
  final String? displayedTitle;
  final UiFabricStateStore store;
  final bool _interactive;
  final double _lodScale;
  final Listenable? viewport;
  final bool Function()? canInteract;
  final double Function()? scale;
  final void Function(FabricBlock, int)? onAskStep;
  bool get interactive => _interactive && (canInteract?.call() ?? true);
  double get lodScale => scale?.call() ?? _lodScale;
  final Set<String> allowed;
  final FabricPin? onPinBlock;
  final ValueChanged<String>? onAskFollowup, onFollowEvidence;
  final ValueChanged<int>? onSeek;
  final FabricResolver? resolveRef;
  final String Function(String text)? prepareEvidence;
  final Key? Function(FabricBlock)? blockKey;
  bool get chat =>
      surface == UiFabricSurface.sidebar ||
      surface == UiFabricSurface.assistant;
  bool allows(String kind) =>
      allowed.contains(kind) && (kind != 'actions' || chat);
  bool get overview =>
      lodScale < 0.45 &&
      (surface == UiFabricSurface.canvas || surface == UiFabricSurface.aside);
}

/// Thin binding shared by inline controls. Rebuild only the affected block.
class FabricBinding {
  FabricBinding(this.host, this.block, this.markdown, this.refresh);
  final UiFabricContext host;
  final FabricBlock block;
  final FabricText markdown;
  final VoidCallback refresh;
  Map<String, String> get state =>
      host.store.snapshot(host.scopeId, block.hash);
  String? read(String key) => state[key];
  void set(String key, String value) {
    if (!host.interactive) return;
    host.store.write(host.scopeId, block.hash, key, value);
    refresh();
  }

  bool flag(String key, [bool initial = false]) =>
      read(key) == null ? initial : read(key) == '1';
  void toggle(String key, [bool initial = false]) =>
      set(key, flag(key, initial) ? '0' : '1');
}
