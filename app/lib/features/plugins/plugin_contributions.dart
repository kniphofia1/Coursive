import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/plugin_navigation.dart';
import '../../core/plugins.dart';
import '../../core/ui_slots.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'declarative_renderer.dart';
import 'plugin_actions.dart';
import 'speech.dart';
import '../../widgets/states.dart';

/// Installable slot targets and composition modes from the v3 manifest schema.
const uiSlotCatalog = {
  'course.detail.sections': UiSlotMode.list,
  'canvas.toolbar.tools': UiSlotMode.list,
  'selection.actions': UiSlotMode.list,
  'canvas.card.actions': UiSlotMode.list,
  'canvas.card.renderer': UiSlotMode.keyed,
  'canvas.overlay': UiSlotMode.list,
};

/// A host surface that takes view patches from the plugin views inside it, such
/// as the study canvas committing a `canvas` batch. A view outside one ignores
/// its view patches.
class PluginViewPatchScope extends InheritedWidget {
  const PluginViewPatchScope({
    super.key,
    required this.onPatch,
    this.inkPreview,
    this.current,
    this.onFailure,
    required super.child,
  });

  final bool Function()? current;
  final VoidCallback? onFailure;
  final Future<Uint8List?> Function()? inkPreview;
  final Future<void> Function(String pluginId, PluginViewPatch patch) onPatch;

  static PluginViewPatchScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PluginViewPatchScope>();

  @override
  bool updateShouldNotify(PluginViewPatchScope oldWidget) =>
      onPatch != oldWidget.onPatch;
}

/// Keeps a broken renderer from hiding the stored object.
class PluginRenderFallback extends InheritedWidget {
  const PluginRenderFallback({
    super.key,
    required this.fallback,
    required super.child,
  });
  final Widget fallback;
  @override
  bool updateShouldNotify(PluginRenderFallback oldWidget) =>
      fallback != oldWidget.fallback;
}

/// Feeds the pages and slots of active plugins from [store] into the host
/// registries on every change of the plugin list, so disabling or removing a
/// plugin revokes them. A plugin whose route or keyed slot collides with one
/// already taken is left out whole and named in [skipped]; the others stay.
class PluginContributionBinder {
  PluginContributionBinder({
    required this.store,
    required this.pages,
    required this.slots,
  }) {
    store.addListener(sync);
    sync();
  }

  final PluginStore store;
  final PluginNavigationRegistry pages;
  final UiSlotRegistry slots;

  /// Plugins left out at the last sync, with the colliding route or slot key.
  final skipped = <String, String>{};

  void sync() {
    final nextPages = <PluginPageContribution>[];
    final nextSlots = <UiSlotContribution>[];
    final routes = <String>{};
    final keys = <String>{};
    skipped.clear();
    for (final plugin in store.active) {
      final id = '${plugin['id']}';
      try {
      final ownPages = [
        for (final e in _entries(plugin, 'pages'))
          if (e.raw['document'] is Map || e.renderer == 'web-ui')
            PluginPageContribution.fromEntry(e),
      ];
      final ownSlots = [
        for (final e in _entries(plugin, 'slots')) ?grantedSlotContribution(e),
      ];
      final ownRoutes = {for (final p in ownPages) p.routeId};
      final ownKeys = {
        for (final s in ownSlots)
          if (s.mode == UiSlotMode.keyed) '${s.target}/${s.slotKey}',
      };
      final clash = [
        ...ownRoutes.where(routes.contains),
        ...ownKeys.where(keys.contains),
      ];
      if (ownRoutes.length!=ownPages.length ||
          ownKeys.length!=ownSlots.where((c)=>c.mode==UiSlotMode.keyed).length ||
          ownSlots.map((c)=>'${c.target}/${c.id}').toSet().length!=ownSlots.length) {
        skipped[id]='duplicate contribution';
        continue;
      }
      if (clash.isNotEmpty) {
        skipped[id] = clash.first;
        continue;
      }
      routes.addAll(ownRoutes);
      keys.addAll(ownKeys);
      nextPages.addAll(ownPages);
      nextSlots.addAll(ownSlots);
      } catch (_) {
        skipped[id]='invalid contribution';
      }
    }
    pages.replaceAll(nextPages);
    slots.replaceAll(nextSlots,invalid:skipped.keys);
  }

  void dispose() => store.removeListener(sync);

  static Iterable<PluginEntry> _entries(
    Map<String, dynamic> plugin,
    String kind,
  ) sync* {
    for (final e in jsonList((plugin['contributes'] as Map?)?[kind])) {
      if (e is Map) yield PluginEntry(plugin, kind, e);
    }
  }
}

/// The live binder additionally requires the host's granted permissions.
/// Raw manifest validation alone cannot establish runtime consent.
UiSlotContribution? grantedSlotContribution(PluginEntry e) {
  if (jsonList(e.plugin['needs_permissions']).isNotEmpty) return null;
  return slotContribution(e);
}

/// A slot entry the host can render: a declarative document on a catalog
/// target, in the target's mode. Anything else is left out.
UiSlotContribution? slotContribution(PluginEntry e) {
  if (const {'selection.actions', 'canvas.card.actions', 'canvas.card.renderer'}.contains(e.target)) {
    final permissions = e.plugin['permissions'];
    if (permissions is! List || !permissions.any((p) => p is Map && p['id'] == 'library.read')) return null;
  }
  final mode = uiSlotCatalog[e.target];
  final document = e.raw['document'];
  if (mode == null || mode.name != e.mode || document is! Map) return null;
  final renderer = e.target == 'canvas.card.renderer';
  if (renderer &&
      e.raw['key'] != null &&
      e.slotKey != '${e.pluginId}/${e.id}') {
    return null;
  }
  return UiSlotContribution(
    target: e.target,
    id: e.id,
    pluginId: e.pluginId,
    mode: mode,
    order: e.order,
    priority: e.priority,
    key: renderer
        ? '${e.pluginId}/${e.id}'
        : e.raw['key'] == null
        ? null
        : e.slotKey,
    builder: (context, slotContext) => PluginDeclarativeView(
      key: ValueKey('${e.pluginId}/${e.id}'),
      pluginId: e.pluginId,
      viewId: e.id,
      document: document.cast<String, dynamic>(),
      hostContext: slotContext,
    ),
  );
}

/// The `declarative` page renderer: the page document wired to the action
/// bridge.
Widget declarativePageBuilder(
  BuildContext context,
  PluginPageContribution page,
) {
  final document = page.view['document'];
  if (document is! Map) {
    return DeclarativeErrorView(message: 'missing document');
  }
  return SingleChildScrollView(
    padding: const EdgeInsets.all(Space.md),
    child: PluginDeclarativeView(
      pluginId: page.pluginId,
      viewId: page.id,
      document: document.cast<String, dynamic>(),
    ),
  );
}

/// A plugin's declarative document bound to its view state in the daemon. It
/// reads the state and revision when it mounts, sends each button through the
/// action bridge, applies a state patch, opens a page of the same plugin for a
/// navigation result, hands a view patch to the enclosing [PluginViewPatchScope]
/// and shows a notification or a refusal as a snackbar. The host context of a
/// slot (such as `course_id`) is readable as `context.*`.
class PluginDeclarativeView extends StatefulWidget {
  const PluginDeclarativeView({
    super.key,
    required this.pluginId,
    required this.viewId,
    required this.document,
    this.hostContext = const {},
    this.call,
  });

  final String pluginId, viewId;
  final Map<String, dynamic> document;
  final Map<String, dynamic> hostContext;

  /// The daemon call; null uses the app's API.
  final ApiCall? call;

  @override
  State<PluginDeclarativeView> createState() => _PluginDeclarativeViewState();
}

class _PluginDeclarativeViewState extends State<PluginDeclarativeView> {
  late final PluginActionClient _client;
  Map<String, dynamic> _state = const {};

  @override
  void initState() {
    super.initState();
    _client = PluginActionClient(
      call: widget.call ?? context.read<AppState>().api.call,
      current: () => mounted && (PluginViewPatchScope.maybeOf(context)?.current?.call() ?? true),
      onStatePatch: (patch) {
        if (mounted) setState(() => _state = patch.state);
      },
      onNavigation: _open,
      onViewPatch: (patch) {
        if (mounted && patch.patch['speech'] is Map) {
          final voice = OfflineSpeech(
            widget.call ?? context.read<AppState>().api.call,
          );
          voice.speak(patch.patch['speech']).then((ok) {
            if (!ok && mounted) _say(l10n.studyVoiceUnavailable);
          });
        }
        if (mounted) {
          PluginViewPatchScope.maybeOf(context)
              ?.onPatch(widget.pluginId, patch);
        }
      },
      onNotification: (n) => _say(n.text),
      onProposal: _confirm,
    );
    _reload();
  }

  Future<void> _reload() async {
    try {
      final view = await _client.readState(widget.pluginId, widget.viewId);
      if (mounted) setState(() => _state = view.state);
    } catch (_) {
      // The document still renders; its bindings stay empty until an action.
    }
  }

  Future<void> _act(String action, Map<String, dynamic> args) async {
    try {
      if (args['study_request'] case final Map request) {
        final instruction = request['prompt'], subject = request['subject'];
        if (instruction is! String || subject != null && subject is! String) {
          return;
        }
        final prompt = subject == null ? instruction : '$instruction\n$subject';
        if (prompt.trim().isEmpty || prompt.length > 1500) {
          return;
        }
        final image = request['ink'] == true
            ? await PluginViewPatchScope.maybeOf(context)?.inkPreview?.call()
            : null;
        if (!mounted) return;
        if (request['ink'] == true &&
            (image == null || image.length > 150000)) {
          _say(l10n.studyInkMissing);
          return;
        }
        final allow = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(l10n.studyAskModel),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(prompt),
                  if (image != null) Image.memory(image, width: 320),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l10n.commonCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l10n.studyAskContinue),
              ),
            ],
          ),
        );
        if (!mounted || allow != true) return;
        args = {
          ...args,
          'study_request': {
            'prompt': prompt,
            if (image != null) 'png': base64Encode(image),
          },
        };
      }
      final outcome = await _client.invoke(
        PluginActionRequest(
          pluginId: widget.pluginId,
          actionId: action,
          deadlineMs: args.containsKey('study_request')
              ? 60000
              : PluginActionRequest.defaultDeadlineMs,
          viewId: widget.viewId,
          args: args,
          contextRevision: _client.revisionOf(widget.pluginId, widget.viewId),
        ),
      );
      final failure = outcome.failure;
      if (failure == null) return;
      if (!mounted) return;
      if (failure.code == 'deadline_exceeded') PluginViewPatchScope.maybeOf(context)?.onFailure?.call();
      if (failure.code == 'revision_conflict') await _reload();
      _say(l10n.pluginActionFailed(_title(action), failure.message));
    } catch (e) {
      if (!mounted) return;
      PluginViewPatchScope.maybeOf(context)?.onFailure?.call();
      _say(l10n.pluginActionFailed(_title(action), errorText(e)));
    }
  }

  /// Asks before a plugin writes to the library; nothing is written unless
  /// the user approves.
  Future<void> _confirm(PluginProposal proposal) async {
    final plugin = context.read<PluginStore>().byId(widget.pluginId);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.pluginProposalTitle(proposal.summary)),
        content: Text(
          l10n.pluginProposalBody('${plugin?['title'] ?? widget.pluginId}'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l10n.pluginProposalReject),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l10n.pluginProposalApply),
          ),
        ],
      ),
    );
    try {
      if (!mounted || PluginViewPatchScope.maybeOf(context)?.current?.call() == false) return;
      final outcome = approved == true
          ? await _client.apply(proposal)
          : await _client.reject(proposal);
      if (outcome.failure case final failure?) {
        _say(l10n.pluginActionFailed(proposal.summary, failure.message));
      }
    } catch (e) {
      _say(l10n.pluginActionFailed(proposal.summary, errorText(e)));
    }
  }

  void _open(PluginNavigation navigation) {
    final registry = context.read<PluginNavigationRegistry>();
    final page =
        registry.byRoute(navigation.route) ??
        registry.byRoute('plugin:${widget.pluginId}:${navigation.route}');
    if (page == null) {
      _say(
        l10n.pluginRouteMissing(
          navigation.title.isEmpty ? navigation.route : navigation.title,
        ),
      );
      return;
    }
    final scope = PluginViewPatchScope.maybeOf(context);
    final route = MaterialPageRoute<void>(
      builder: (reader) => scope == null
          ? PluginPageOutlet(page: page)
          : PluginViewPatchScope(
              onPatch: (id, patch) async {
                if (patch.patch['jump'] != null && reader.mounted) {
                  Navigator.of(reader).pop();
                }
                await scope.onPatch(id, patch);
              },
              child: PluginPageOutlet(page: page),
            ),
    );
    final navigator = Navigator.of(context, rootNavigator: true);
    navigation.replace
        ? navigator.pushReplacement(route)
        : navigator.push(route);
  }

  String _title(String action) {
    final plugin = context.read<PluginStore>().byId(widget.pluginId);
    for (final a in jsonList((plugin?['contributes'] as Map?)?['actions'])) {
      if (a is Map && a['id'] == action) return '${a['title']}';
    }
    return action;
  }

  void _say(String text) {
    if (!mounted || text.isEmpty) return;
    showToast(context, text);
  }

  @override
  Widget build(BuildContext context) => DeclarativeRenderer(
    document: widget.document,
    state: {..._state, 'context': widget.hostContext},
    fallback: context
        .dependOnInheritedWidgetOfExactType<PluginRenderFallback>()
        ?.fallback,
    onAction: _act,
  );
}
