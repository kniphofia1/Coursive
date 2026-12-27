import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'canvas_card_search.dart';

/// IDs identify the destination within a source. Headers and status messages
/// cannot be activated, even while that source is the only one with results.
class CanvasSearchEntry {
  const CanvasSearchEntry(
    this.id,
    this.title,
    this.icon,
    this.activate, {
    this.detail = '',
    this.shortcut = '',
    this.leading,
    this.trailing,
    this.card,
  });
  const CanvasSearchEntry.header(String label, [String status = '']) : this('', label, null, null, detail: status);
  CanvasSearchEntry.retry(String source, VoidCallback retry)
    : this('retry/$source', l10n.canvasSearchUnavailable, Icons.refresh_rounded, retry);

  final String id, title, detail, shortcut;
  final IconData? icon;
  final VoidCallback? activate;
  final WidgetBuilder? leading, trailing;
  // CanvasCardHit builds its excerpt lazily. Don't read every full note on
  // each keystroke just to populate the keyboard navigation list.
  final CanvasCardHit? card;
  bool get header => id.isEmpty;
}

class CanvasSearchPanel extends StatefulWidget {
  const CanvasSearchPanel({
    super.key,
    required this.fieldKey,
    required this.hint,
    required this.action,
    required this.entries,
    required this.onQuery,
    required this.onClose,
  });
  final Key fieldKey;
  final String hint, action;
  final List<CanvasSearchEntry> entries;
  final ValueChanged<String> onQuery;
  final VoidCallback onClose;
  @override
  State<CanvasSearchPanel> createState() => _CanvasSearchPanelState();
}

class _CanvasSearchPanelState extends State<CanvasSearchPanel> {
  final _scroll = ScrollController();
  final _query = TextEditingController();
  late final _focus = FocusNode(onKeyEvent: _handleKey);
  String? _active;
  List<CanvasSearchEntry> get _entries => widget.entries;
  late List<double> _offsets;

  @override
  void initState() {
    super.initState();
    _selectAvailable();
  }

  @override
  void didUpdateWidget(CanvasSearchPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIndex = oldWidget.entries.indexWhere((row) => row.id == _active);
    _selectAvailable();
    if (_active != null && oldIndex != _index) _revealAfterLayout();
  }

  void _selectAvailable() {
    if (_index < 0) {
      _active = _entries.where((row) => row.activate != null).firstOrNull?.id;
    }
  }

  int get _index => _entries.indexWhere((row) => row.id == _active && row.activate != null);

  @override
  void dispose() {
    _scroll.dispose();
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _filter(String input) {
    _active = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    widget.onQuery(input);
  }

  void _revealAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final index = _index;
      if (index < 0) return;
      final view = _scroll.position;
      final top = _offsets[index];
      final bottom = _offsets[index + 1] - view.viewportDimension;
      if (top < view.pixels || bottom > view.pixels) {
        final target = top < view.pixels ? top : bottom;
        _scroll.jumpTo(target.clamp(0.0, view.maxScrollExtent));
      }
    });
  }

  void _submit() {
    if (!_query.value.composing.isCollapsed) return;
    final index = _index;
    if (index >= 0) _entries[index].activate?.call();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_query.value.composing.isCollapsed) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _submit();
      return KeyEventResult.handled;
    }
    final delta = switch (key) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    var i = _index;
    for (var step = 0; step < _entries.length; step++) {
      i = (i + delta) % _entries.length;
      if (_entries[i].activate == null) continue;
      setState(() => _active = _entries[i].id);
      _revealAfterLayout();
      break;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tt = theme.textTheme;
    final usable = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom;
    final short = usable < 280;
    final scaler = MediaQuery.textScalerOf(context);
    final text = scaler.scale(tt.bodyMedium!.fontSize!) * tt.bodyMedium!.height!;
    final small = scaler.scale(tt.bodySmall!.fontSize!) * tt.bodySmall!.height!;
    _offsets = [0];
    for (final row in _entries) {
      final height = row.header
          ? small + Space.lg
          : row.card != null || row.detail.isNotEmpty
          ? text + small + Space.md
          : (text + Space.lg).clamp(44.0, double.infinity);
      _offsets.add(_offsets.last + height);
    }

    // Keep the last visible row intact at rest. A fixed height can cut the
    // keyboard hint or the second line of a disabled command in half.
    final pageEnd = _offsets.lastWhere((offset) => offset <= 416);
    final cap = pageEnd == 0 ? 416.0 : pageEnd;
    final padding = short ? Space.xxs : Space.sm;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: EdgeInsets.symmetric(
        horizontal: context.isCompact ? Space.md : Space.xl,
        vertical: short ? Space.xs : Space.lg,
      ),
      child: GlassSurface(
        depth: GlassDepth.float,
        radius: Corners.lgIncreased,
        child: SizedBox(
          width: 560,
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): widget.onClose},
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  key: widget.fieldKey,
                  controller: _query,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  style: tt.bodyLarge,
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: Space.md),
                    prefixIcon: Icon(Icons.search_rounded, size: 20, color: cs.primary),
                    suffixIcon: IconButton(
                      tooltip: _query.text.isEmpty ? l10n.commonClose : l10n.commonClear,
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: _query.text.isEmpty
                          ? widget.onClose
                          : () {
                              _query.clear();
                              _filter('');
                              _focus.requestFocus();
                            },
                    ),
                    hintText: widget.hint,
                    hintStyle: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                  ),
                  onChanged: _filter,
                  onEditingComplete: () {},
                  onSubmitted: (_) => _submit(),
                ),
                const Divider(height: 1),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: cap + 2 * padding),
                    child: Padding(
                      padding: EdgeInsets.all(padding),
                      child: _entries.isEmpty
                          ? Center(heightFactor: 2, child: Text(l10n.readerNoMatches, style: tt.bodyMedium))
                          : ListView.builder(
                              controller: _scroll,
                              shrinkWrap: true,
                              padding: EdgeInsets.zero,
                              itemCount: _entries.length,
                              itemExtentBuilder: (i, _) => i >= _entries.length ? null : _offsets[i + 1] - _offsets[i],
                              itemBuilder: (ctx, i) {
                                final row = _entries[i];
                                if (row.header) {
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(horizontal: Space.md),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            row.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
                                          ),
                                        ),
                                        if (row.detail.isNotEmpty)
                                          Flexible(
                                            child: Text(
                                              row.detail,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                            ),
                                          ),
                                      ],
                                    ),
                                  );
                                }
                                return CanvasSearchResult(key: ValueKey(row.id), row: row, selected: row.id == _active);
                              },
                            ),
                    ),
                  ),
                ),
                if (!short) ...[
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
                    child: Wrap(
                      spacing: Space.lg,
                      runSpacing: Space.xs,
                      children: [
                        for (final (key, label) in [
                          ('↑↓', l10n.commonChoose),
                          ('↵', widget.action),
                          ('Esc', l10n.commonClose),
                        ])
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _Keycap(key),
                              const SizedBox(width: Space.xs),
                              Text(label, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class CanvasSearchResult extends StatelessWidget {
  const CanvasSearchResult({super.key, required this.row, required this.selected});
  final CanvasSearchEntry row;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final enabled = row.activate != null;
    final title = row.card?.title ?? row.title;
    final detail = row.card?.snippet ?? row.detail;
    final shape = RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.md));
    final ink = selected
        ? cs.onSecondaryContainer
        : enabled
        ? cs.onSurface
        : cs.onSurfaceVariant;
    return Semantics(
      selected: selected,
      enabled: enabled,
      button: true,
      child: Material(
        color: selected ? cs.secondaryContainer : Colors.transparent,
        shape: shape,
        child: InkWell(
          customBorder: shape,
          onTap: row.activate,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.md),
            child: Row(
              children: [
                row.leading?.call(context) ??
                    Icon(
                      row.icon,
                      size: 18,
                      color: enabled ? (selected ? cs.onSecondaryContainer : cs.onSurfaceVariant) : theme.disabledColor,
                    ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Tooltip(
                    message: enabled ? title : detail,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title.isEmpty ? l10n.commonUntitled : title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(color: ink),
                        ),
                        if (detail.isNotEmpty)
                          Text(
                            detail,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(color: selected ? ink : cs.onSurfaceVariant),
                          ),
                      ],
                    ),
                  ),
                ),
                if (row.shortcut.isNotEmpty) ...[
                  const SizedBox(width: Space.sm),
                  ConstrainedBox(constraints: const BoxConstraints(maxWidth: 120), child: _Keycap(row.shortcut)),
                ],
                if (row.trailing != null) row.trailing!(context),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Keycap extends StatelessWidget {
  const _Keycap(this.value);
  final String value;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: fabricSurface(context, radius: Corners.xs),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.xxs),
        child: value == '↵'
            ? Icon(Icons.keyboard_return_rounded, size: 16, color: theme.colorScheme.onSurfaceVariant)
            : Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: fabricFigures(theme.textTheme.labelSmall!.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              ),
      ),
    );
  }
}
