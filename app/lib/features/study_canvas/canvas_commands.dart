import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/reference_navigation.dart';
import '../../core/study_reference.dart';
import '../../core/ui_slots.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'canvas_action_registry.dart';
import 'canvas_card_search.dart';
import 'canvas_dynamics.dart' show centeredCardView;
import 'canvas_ports.dart';
import 'canvas_search_panel.dart';

typedef _Command = ({
  String id,
  String name,
  String shortcut,
  String? reason,
  IconData icon,
  VoidCallback run,
});

Future<void> openCanvasCommands(
  CanvasScope scope,
  CanvasActionRegistry Function(CanvasScope) registryFor, {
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
  String _query = '';
  late List<CanvasCardHit> _cards;
  List<_Command> _remote = [];
  bool _loading = false, _failed = false;
  Timer? _debounce;
  int _version = 0;

  @override
  void initState() {
    super.initState();
    _filter('');
  }

  @override
  void didUpdateWidget(_Palette oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A plugin registry refresh can change command availability. Keep the
    // current remote query and let the panel reconcile the highlighted ID.
    _searchCards();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  String _compact(String input) =>
      input.toLowerCase().replaceAll('−', '-').replaceAll(RegExp(r'\s+'), '');

  void _searchCards() {
    _cards =
        !widget.extensionsOnly && (widget.cardsOnly || _query.trim().isNotEmpty)
        ? widget.search(_query)
        : const [];
  }

  void _filter(String input) {
    _query = input;
    _searchCards();
    _remote = [];
    _failed = false;
    _loading =
        !widget.cardsOnly && !widget.extensionsOnly && input.trim().isNotEmpty;
    _debounce?.cancel();
    final version = ++_version;
    if (_loading) _debounce = Timer(Motion.short3, () => _load(version));
  }

  Future<void> _load(int version) async {
    if (_failed) {
      setState(() {
        _failed = false;
        _loading = true;
      });
    }
    try {
      final rows = await widget.canvases(_query);
      if (!mounted || version != _version) return;
      setState(() {
        _loading = false;
        _remote = rows;
      });
    } catch (_) {
      if (!mounted || version != _version) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  CanvasSearchEntry _command(_Command command) => CanvasSearchEntry(
    command.id,
    command.name,
    command.icon,
    command.reason == null ? () => Navigator.pop(context, command.run) : null,
    detail: command.reason ?? '',
    shortcut: command.shortcut,
  );

  @override
  Widget build(BuildContext context) {
    final needle = _compact(_query);
    final center = widget.center;
    final commands = widget.commands.where(
      (item) =>
          _compact(item.name).contains(needle) ||
          item.shortcut.split('/').any((key) => _compact(key) == needle),
    );
    return CanvasSearchPanel(
      fieldKey: const ValueKey('canvas-command-search'),
      hint: widget.cardsOnly
          ? l10n.studyCanvasFindCards
          : l10n.studyCanvasCommands,
      action: l10n.canvasSearchRun,
      onClose: () => Navigator.pop(context),
      onQuery: (value) => setState(() => _filter(value)),
      entries: [
        if (commands.isNotEmpty) ...[
          CanvasSearchEntry.header(l10n.canvasSearchCommands),
          for (final command in commands) _command(command),
        ],
        if (_cards.isNotEmpty) ...[
          if (!widget.cardsOnly)
            CanvasSearchEntry.header(l10n.canvasSearchHere),
          for (final hit in _cards)
            CanvasSearchEntry(
              'card/${hit.id}',
              '',
              Icons.article_outlined,
              () => Navigator.pop(context, () => center(hit.id)),
              card: hit,
            ),
        ],
        if (!widget.cardsOnly &&
            !widget.extensionsOnly &&
            needle.isNotEmpty) ...[
          CanvasSearchEntry.header(
            l10n.canvasSearchOther,
            _loading
                ? l10n.commonLoading
                : !_failed && _remote.isEmpty
                ? l10n.readerNoMatches
                : '',
          ),
          for (final command in _remote) _command(command),
          if (_failed)
            CanvasSearchEntry.retry('canvases', () => _load(_version)),
        ],
      ],
    );
  }
}
