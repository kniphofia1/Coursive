import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import 'canvas_card_search.dart';
import 'canvas_dynamics.dart' show centeredCardView;
import 'canvas_ports.dart';
import 'canvas_action_registry.dart';
import '../../core/reference_navigation.dart';
import '../../core/study_reference.dart';
import '../../core/ui_slots.dart';

import 'package:provider/provider.dart';

typedef _Command = ({
  String id,
  String name,
  String shortcut,
  String? reason,
  IconData icon,
  VoidCallback run,
});

Future<void> openCanvasCommands(
  CanvasScope scope, CanvasActionRegistry Function(CanvasScope) registryFor, {
  bool cardsOnly = false,
  bool extensionsOnly = false,
}) async {
  final d = scope.document;
  if (d == null ||
      scope.input.contacts.active ||
      scope.edits.textCard != null ||
      ModalRoute.isCurrentOf(scope.context) != true) {
    return;
  }
  final search = CanvasCardSearch(d, scope.scene.cardHeader);
  final context = scope.context;
  final view = View.of(context);
  final chromeHeight =
      view.physicalSize.height / view.devicePixelRatio -
      scope.viewport.size.height;
  final choice = await showDialog<VoidCallback>(
    context: context,
    builder: (ctx) {
      ctx.watch<UiSlotRegistry?>();
      final registry = registryFor(scope);
      return _Palette(
        [
          if (!cardsOnly)
            for (final a in registry.actions)
              if (!extensionsOnly ||
                  a.extension ||
                  a.id.startsWith('canvas/locate-') ||
                  a.id.startsWith('canvas/download-') ||
                  a.id.startsWith('canvas/remove-'))
                (
                  id: a.id,
                  name: a.label,
                  shortcut: a.shortcut,
                  reason: a.disabled,
                  icon: a.icon,
                  run: () {
                    unawaited(registry.execute(a.id));
                  },
                ),
        ],
        cardsOnly,
        extensionsOnly,
        (query) async {
          final rows = await scope.widget.api.listCanvases(
            query: query,
            limit: 24,
          ) as List;
          return [
            for (final row in rows.whereType<Map>())
              if (row['id'] is String && row['id'] != scope.widget.canvasId)
                (
                  id: 'canvas/jump-${row['id']}',
                  name: '${l10n.canvasJump} · ${row['title']}',
                  shortcut: '',
                  reason: null,
                  icon: Icons.dashboard_outlined,
                  run: () {
                    if (scope.mounted) {
                      openRef(
                        scope.context,
                        LibraryRef(
                          Uri(
                            scheme: 'coursive',
                            host: 'canvas',
                            pathSegments: [row['id']],
                          ),
                        ),
                      );
                    }
                  },
                ),
          ];
        },
        (query) => scope.mounted && identical(scope.document, d)
            ? search.find(query)
            : const [],
        (id) {
          final card = d.cardById(id);
          if (card != null && card.onCanvas && d.visible(card.layer)) {
            scope.viewport.visibility.revealSearchHit(d, card);
            // A dialog can pop before the software keyboard retracts. Restore
            // only height actually lost to that keyboard, never a resized window.
            final height = view.physicalSize.height / view.devicePixelRatio;
            final keyboard = view.viewInsets.bottom / view.devicePixelRatio;
            final lost = (height - chromeHeight - scope.viewport.size.height)
                .clamp(0.0, keyboard);
            if (lost == 0) {
              scope.viewport.centerCard(card);
              return;
            }
            final area = scope.evidence.openArea();
            final target = centeredCardView(
              card.visualBounds,
              Rect.fromLTRB(
                area.left,
                area.top,
                area.right,
                area.bottom + lost,
              ),
            );
            if (target != null) scope.viewport.flyTo(target.$1, target.$2);
          }
        },
      );
    },
  );
  if (scope.mounted &&
      identical(scope.document, d) &&
      !scope.input.contacts.active &&
      context.mounted &&
      ModalRoute.isCurrentOf(context) == true) {
    choice?.call();
  }
}

class _Palette extends StatefulWidget {
  const _Palette(
    this.commands,
    this.cardsOnly,
    this.extensionsOnly,
    this.canvases,
    this.search,
    this.center,
  );
  final bool cardsOnly, extensionsOnly;
  final Future<List<_Command>> Function(String) canvases;
  final List<_Command> commands;
  final List<CanvasCardHit> Function(String) search;
  final ValueChanged<String> center;
  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _scroll = ScrollController();
  final _query = TextEditingController();
  late List<_Command> commands;
  late List<CanvasCardHit> cards;
  int index = 0;
  int get count => commands.length + cards.length;
  bool get cardsOnly => widget.cardsOnly;
  Timer? _debounce;
  int _version = 0;
  @override
  void didUpdateWidget(_Palette oldWidget) {
    super.didUpdateWidget(oldWidget);
    _filter(_query.text);
  }

  @override
  void initState() {
    super.initState();
    _filter('');
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String _compact(String input) =>
      input.toLowerCase().replaceAll('−', '-').replaceAll(RegExp(r'\s+'), '');

  void _filter(String input) {
    final needle = _compact(input);
    commands = widget.commands
        .where(
          (item) =>
              _compact(item.name).contains(needle) ||
              item.shortcut.split('/').any((key) => _compact(key) == needle),
        )
        .toList();
    cards = !widget.extensionsOnly && (cardsOnly || needle.isNotEmpty)
        ? widget.search(input)
        : const [];
    final token = ++_version;
    _debounce?.cancel();
    if (!cardsOnly && !widget.extensionsOnly && needle.isNotEmpty) {
      _debounce = Timer(const Duration(milliseconds: 140), () async {
        try {
          final rows = await widget.canvases(input);
          if (mounted && token == _version) {
            setState(() => commands = [...commands, ...rows]);
          }
        } catch (_) {
          /* Local matches remain usable offline. */
        }
      });
    }
    index = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _pick(int i) {
    if (i < 0 || i >= count) return;
    if (i < commands.length) {
      if (commands[i].reason == null) Navigator.pop(context, commands[i].run);
    } else {
      final id = cards[i - commands.length].id;
      final center = widget.center;
      Navigator.pop(context, () => center(id));
    }
  }

  void _move(int delta, double height) {
    if (count == 0 || !_query.value.composing.isCollapsed) return;
    setState(() => index = (index + delta) % count);
    if (!_scroll.hasClients) return;
    final view = _scroll.position;
    final top = index * height;
    final bottom = top + height - view.viewportDimension;
    if (top < view.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > view.pixels) {
      _scroll.jumpTo(bottom.clamp(0.0, view.maxScrollExtent));
    }
  }

  @override
  Widget build(BuildContext context) {
    final height = 24 + MediaQuery.textScalerOf(context).scale(16) * 2.5;
    final compact =
        MediaQuery.sizeOf(context).width < 600 ||
        MediaQuery.sizeOf(context).height -
                MediaQuery.viewInsetsOf(context).bottom <
            360;
    return Dialog(
      insetPadding: compact
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 8)
          : null,
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 456,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                _move(-1, height),
            const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                _move(1, height),
          },
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('canvas-command-search'),
                controller: _query,
                autofocus: true,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _query.text.isEmpty
                      ? IconButton(
                          tooltip: l10n.commonClose,
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.pop(context),
                        )
                      : IconButton(
                          tooltip: l10n.commonClear,
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _query.clear();
                            setState(() => _filter(''));
                          },
                        ),
                  hintText: cardsOnly
                      ? l10n.studyCanvasFindCards
                      : l10n.studyCanvasCommands,
                ),
                onChanged: (value) => setState(() => _filter(value)),
                onSubmitted: (_) => _pick(index),
              ),
              if (count == 0)
                Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(compact ? 8 : 16),
                    child: Text(l10n.readerNoMatches),
                  ),
                )
              else
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: height * 7),
                    child: ListView.builder(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemExtent: height,
                      itemCount: count,
                      itemBuilder: (context, i) {
                        final item = i < commands.length ? commands[i] : null;
                        final hit = item == null
                            ? cards[i - commands.length]
                            : null;
                        final title = item?.name ?? hit!.title;
                        return ListTile(
                          key: item == null ? null : ValueKey(item.id),
                          enabled: item?.reason == null,
                          dense: true,
                          selected: i == index,
                          selectedTileColor: Theme.of(context)
                              .colorScheme
                              .secondaryContainer,
                          leading: Icon(
                            item?.icon ?? Icons.article_outlined,
                            size: 18,
                          ),
                          title: Text(
                            title.isEmpty ? l10n.commonUntitled : title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: item?.reason != null
                              ? Text(
                                  item!.reason!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                )
                              : hit == null || hit.snippet.isEmpty
                              ? null
                              : Text(
                                  hit.snippet,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                          trailing: item == null ? null : Text(item.shortcut),
                          onTap: () => _pick(i),
                        );
                      },
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
