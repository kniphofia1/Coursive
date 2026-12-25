import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import 'core/shell_navigation.dart';
import 'l10n/l10n.dart';
import 'theme/prefs.dart';
import 'theme/tokens.dart';
import 'widgets/adaptive_sheet.dart';

class ShellDestination {
  const ShellDestination(this.label, this.icon, this.selected, this.screen);
  final String label;
  final IconData icon;
  final IconData selected;
  final String screen;
}

/// The shell's destinations, by tab index.
final shellDestinations = [
  ShellDestination(
    l10n.navCanvas,
    Icons.home_outlined,
    Icons.home_rounded,
    l10n.navCanvas,
  ),
  ShellDestination(
    l10n.canvasMaterials,
    Icons.folder_outlined,
    Icons.folder,
    l10n.canvasMaterials,
  ),
  ShellDestination(
    l10n.commonSchedule,
    Icons.event_note_outlined,
    Icons.event_note,
    l10n.commonSchedule,
  ),
  ShellDestination(
    l10n.commonScheduledTasks,
    Icons.schedule_outlined,
    Icons.schedule,
    l10n.commonScheduledTasks,
  ),
  ShellDestination(
    l10n.commonDownload,
    Icons.download_outlined,
    Icons.download,
    l10n.screenDownloads,
  ),
  ShellDestination(
    l10n.commonPlugins,
    Icons.extension_outlined,
    Icons.extension,
    l10n.commonPlugins,
  ),
  ShellDestination(
    l10n.commonSettings,
    Icons.settings_rounded,
    Icons.settings,
    l10n.commonSettings,
  ),
];

/// Where each destination sits on the desktop rail and the phone dock. The
/// user's order lives in [UiPrefs] by name ([Tabs.names]); whatever it holds,
/// the rail and its editor share Tabs.rail. Settings remains on both rail
/// and dock and links to automation, download history and plugins.
abstract final class NavLayout {
  static const railDefaultMain = 3;
  static const dockDefault = [
    Tabs.home,
    Tabs.materials,
    Tabs.schedule,
    Tabs.settings,
  ];
  static const dockMin = 3, dockMax = 5;

  static List<int> _tabs(List<String>? names) => {
    for (final n in names ?? const <String>[])
      if (Tabs.names.contains(n)) Tabs.names.indexOf(n),
  }.toList();

  /// Every rail destination once, in the user's order, unknown names dropped and
  /// missing ones placed after the destination that precedes them by default.
  static List<int> railOrder(UiPrefs p) {
    final order = _tabs(p.railOrder).where(Tabs.rail.contains).toList();
    for (final i in Tabs.rail) {
      if (order.contains(i)) continue;
      final earlier = Tabs.rail.take(Tabs.rail.indexOf(i));
      order.insert(order.lastIndexWhere(earlier.contains) + 1, i);
    }
    return order;
  }

  /// How many of [railOrder] carry labels.
  static int railMain(UiPrefs p) => p.railOrder == null
      ? railDefaultMain
      : p.railMain.clamp(1, Tabs.rail.length);

  /// The dock's destinations: three to five, Settings among them.
  static List<int> dock(UiPrefs p) {
    var tabs = _tabs(p.dockTabs);
    if (tabs.isEmpty) return dockDefault;
    if (!tabs.take(dockMax).contains(Tabs.settings)) {
      tabs = [...tabs.take(dockMax - 1), Tabs.settings];
    }
    for (final t in dockDefault) {
      if (tabs.length >= dockMin) break;
      if (!tabs.contains(t)) tabs.insert(tabs.length - 1, t);
    }
    return tabs.take(dockMax).toList();
  }

  static void reset(UiPrefs p) => p.update((x) {
    x.railOrder = null;
    x.railMain = railDefaultMain;
    x.dockTabs = null;
  });
}

enum NavTarget { rail, dock }

/// Opens the navigation editor on [target]; edits apply as they are made.
Future<void> showNavEditor(BuildContext context, NavTarget target) {
  HapticFeedback.selectionClick();
  return showAdaptiveSheet<void>(
    context,
    maxWidth: 460,
    builder: (_) => _NavEditor(initial: target),
  );
}

class _NavEditor extends StatefulWidget {
  const _NavEditor({required this.initial});
  final NavTarget initial;
  @override
  State<_NavEditor> createState() => _NavEditorState();
}

class _NavEditorState extends State<_NavEditor> {
  late NavTarget _target = widget.initial;

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<UiPrefs>();
    final tt = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Space.xl,
          Space.lg,
          Space.xl,
          Space.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.navEditTitle, style: tt.headlineSmall),
            const SizedBox(height: Space.md),
            SegmentedButton<NavTarget>(
              segments: [
                ButtonSegment(
                  value: NavTarget.rail,
                  icon: const Icon(Icons.view_sidebar_outlined),
                  label: Text(l10n.navEditRail),
                ),
                ButtonSegment(
                  value: NavTarget.dock,
                  icon: const Icon(Icons.call_to_action_outlined),
                  label: Text(l10n.navEditDock),
                ),
              ],
              selected: {_target},
              onSelectionChanged: (s) => setState(() => _target = s.first),
            ),
            const SizedBox(height: Space.md),
            Text(
              _target == NavTarget.rail
                  ? l10n.navEditRailHint
                  : l10n.navEditDockHint,
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: Space.md),
            Flexible(
              child: AnimatedSwitcher(
                duration: Motion.medium2,
                switchInCurve: Motion.emphasizedDecelerate,
                switchOutCurve: Motion.emphasizedAccelerate,
                child: _target == NavTarget.rail
                    ? _RailList(key: const ValueKey('rail'), prefs: prefs)
                    : _DockList(key: const ValueKey('dock'), prefs: prefs),
              ),
            ),
            const SizedBox(height: Space.md),
            Row(
              children: [
                TextButton.icon(
                  onPressed: () => NavLayout.reset(prefs),
                  icon: const Icon(Icons.restart_alt_rounded),
                  label: Text(l10n.layoutReset),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.commonFinished),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One reorderable list: the destinations and, among them, the line that
/// separates the labelled ones from the icons at the rail's foot.
class _RailList extends StatelessWidget {
  const _RailList({super.key, required this.prefs});
  final UiPrefs prefs;

  @override
  Widget build(BuildContext context) {
    final order = NavLayout.railOrder(prefs);
    final main = NavLayout.railMain(prefs);
    // -1 is the separator.
    final rows = [...order.take(main), -1, ...order.skip(main)];
    return ReorderableListView.builder(
      shrinkWrap: true,
      buildDefaultDragHandles: false,
      itemCount: rows.length,
      proxyDecorator: _lift,
      onReorderItem: (from, to) {
        final next = [...rows];
        next.insert(to, next.removeAt(from));
        final split = next.indexOf(-1);
        if (split == 0) return; // at least one labelled destination
        prefs.update((p) {
          p.railOrder = [
            for (final i in next)
              if (i >= 0) Tabs.names[i],
          ];
          p.railMain = split;
        });
      },
      itemBuilder: (context, i) {
        final t = rows[i];
        if (t < 0) {
          return _Separator(key: const ValueKey('split'), index: i);
        }
        return _DestRow(key: ValueKey(t), index: i, tab: t, dense: i > main);
      },
    );
  }
}

class _DockList extends StatelessWidget {
  const _DockList({super.key, required this.prefs});
  final UiPrefs prefs;

  void _set(List<int> tabs) =>
      prefs.update((p) => p.dockTabs = [for (final t in tabs) Tabs.names[t]]);

  @override
  Widget build(BuildContext context) {
    final dock = NavLayout.dock(prefs);
    final rest = [
      for (var i = 0; i < Tabs.names.length; i++)
        if (!dock.contains(i)) i,
    ];
    final full = dock.length >= NavLayout.dockMax;
    final cs = Theme.of(context).colorScheme;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _DockPreview(tabs: dock),
          const SizedBox(height: Space.md),
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: dock.length,
            proxyDecorator: _lift,
            onReorderItem: (from, to) {
              final next = [...dock];
              next.insert(to, next.removeAt(from));
              _set(next);
            },
            itemBuilder: (context, i) => _DestRow(
              key: ValueKey(dock[i]),
              index: i,
              tab: dock[i],
              trailing: dock[i] == Tabs.settings
                  ? Tooltip(
                      message: l10n.navEditSettingsStays,
                      child: Icon(
                        Icons.lock_outline_rounded,
                        size: 18,
                        color: cs.outline,
                      ),
                    )
                  : IconButton(
                      tooltip: l10n.commonRemove,
                      onPressed: dock.length <= NavLayout.dockMin
                          ? null
                          : () => _set([...dock]..removeAt(i)),
                      icon: const Icon(Icons.remove_circle_outline_rounded),
                    ),
            ),
          ),
          if (rest.isNotEmpty) ...[
            const SizedBox(height: Space.md),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final t in rest)
                  ActionChip(
                    avatar: Icon(shellDestinations[t].icon, size: 18),
                    label: Text(shellDestinations[t].label),
                    onPressed: full
                        ? null
                        : () => _set([...dock]..insert(dock.length - 1, t)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

Widget _lift(Widget child, int index, Animation<double> a) => AnimatedBuilder(
  animation: a,
  builder: (context, child) => Material(
    elevation: Curves.easeOut.transform(a.value) * 6,
    color: Theme.of(context).colorScheme.surfaceContainerHigh,
    borderRadius: BorderRadius.circular(Corners.lg),
    child: child,
  ),
  child: child,
);

class _DestRow extends StatelessWidget {
  const _DestRow({
    super.key,
    required this.index,
    required this.tab,
    this.dense = false,
    this.trailing,
  });
  final int index, tab;
  final bool dense;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final d = shellDestinations[tab];
    return ReorderableDragStartListener(
      index: index,
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            children: [
              Icon(Icons.drag_indicator_rounded, color: cs.outline),
              const SizedBox(width: Space.sm),
              AnimatedContainer(
                duration: Motion.medium2,
                curve: Motion.emphasized,
                width: dense ? 36 : 56,
                height: 32,
                decoration: BoxDecoration(
                  color: dense
                      ? cs.surfaceContainerHighest
                      : cs.secondaryContainer,
                  borderRadius: BorderRadius.circular(Corners.full),
                ),
                child: Icon(
                  d.icon,
                  size: 20,
                  color: dense ? cs.onSurfaceVariant : cs.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: Space.md),
              Expanded(child: Text(d.label)),
              SizedBox(height: 48, child: Center(child: trailing)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Separator extends StatelessWidget {
  const _Separator({super.key, required this.index});
  final int index;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return ReorderableDragStartListener(
      index: index,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeRow,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: Row(
            children: [
              Expanded(
                child: Divider(color: cs.primary.withValues(alpha: 0.5)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                child: Text(
                  l10n.navEditFoot,
                  style: tt.labelMedium?.copyWith(color: cs.primary),
                ),
              ),
              Expanded(
                child: Divider(color: cs.primary.withValues(alpha: 0.5)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The dock as it will look, with the same pills and order.
class _DockPreview extends StatelessWidget {
  const _DockPreview({required this.tabs});
  final List<int> tabs;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.sm,
        vertical: Space.sm,
      ),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(Corners.full),
      ),
      child: Row(
        children: [
          for (final (i, t) in tabs.indexed)
            Expanded(
              child: AnimatedContainer(
                duration: Motion.medium2,
                curve: Motion.emphasized,
                padding: const EdgeInsets.symmetric(vertical: Space.xs),
                decoration: BoxDecoration(
                  color: i == 0 ? cs.secondaryContainer : null,
                  borderRadius: BorderRadius.circular(Corners.full),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      i == 0
                          ? shellDestinations[t].selected
                          : shellDestinations[t].icon,
                      size: 20,
                      color: i == 0
                          ? cs.onSecondaryContainer
                          : cs.onSurfaceVariant,
                    ),
                    Text(
                      shellDestinations[t].label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.labelSmall,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
