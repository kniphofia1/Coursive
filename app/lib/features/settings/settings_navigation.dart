import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import 'settings_common.dart';
import '../../l10n/l10n.dart';

class SettingsWidePane extends StatefulWidget {
  const SettingsWidePane({
    super.key,
    required this.storageKey,
    required this.child,
  });
  final Key storageKey;
  final Widget child;

  @override
  State<SettingsWidePane> createState() => _WidePaneState();
}

class _WidePaneState extends State<SettingsWidePane> {
  /// How far below the pane's top a group's top counts as being read.
  static const _readLine = Space.huge;

  final _outline = SettingsOutline();
  final _scroll = ScrollController();
  final _list = GlobalKey();
  List<(String, BuildContext)> _groups = const [];
  int _active = 0;
  int? _jumping;

  @override
  void initState() {
    super.initState();
    _outline.addListener(_track);
    _scroll.addListener(_track);
  }

  @override
  void dispose() {
    _outline.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Orders the groups as laid out and marks the one being read: the last
  /// whose top has passed [_readLine], or the last group once the pane is
  /// scrolled to its end.
  void _track() {
    final list = _list.currentContext?.findRenderObject() as RenderBox?;
    if (list == null || !list.hasSize) return;
    final placed = <(double, String, BuildContext)>[];
    for (final (title, group) in _outline.groups) {
      final box = group.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      placed.add((
        box.localToGlobal(Offset.zero, ancestor: list).dy,
        title,
        group,
      ));
    }
    placed.sort((a, b) => a.$1.compareTo(b.$1));
    var active = 0;
    for (var i = 0; i < placed.length; i++) {
      if (placed[i].$1 <= _readLine) active = i;
    }
    final p = _scroll.hasClients ? _scroll.position : null;
    if (p != null && p.maxScrollExtent > 0 && p.extentAfter < 1) {
      active = placed.length - 1;
    }
    active = _jumping ?? active;
    final groups = [for (final (_, title, group) in placed) (title, group)];
    if (active == _active && listEquals(groups, _groups)) return;
    setState(() {
      _groups = groups;
      _active = active;
    });
  }

  Future<void> _jump(int i) async {
    final group = _groups[i].$2;
    if (!group.mounted) return;
    setState(() => _active = _jumping = i);
    await Scrollable.ensureVisible(
      group,
      duration: context.read<UiPrefs>().reduceMotion
          ? Duration.zero
          : Motion.medium4,
      curve: Motion.emphasized,
    );
    _jumping = null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final outline =
            box.maxWidth >=
            settingsColumnWidth +
                settingsOutlineGap +
                settingsOutlineWidth +
                2 * Space.xl;
        final rail = outline ? settingsOutlineGap + settingsOutlineWidth : 0.0;
        final column = math.min(
          settingsColumnWidth,
          box.maxWidth - rail - Space.lg - Space.xl,
        );
        final side = (box.maxWidth - rail - column) / 2;
        return Stack(
          children: [
            SettingsOutlineScope(
              outline: _outline,
              // Groups that open or close change where the others are
              // without a scroll.
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _track();
                  return false;
                },
                child: KeyedSubtree(
                  key: _list,
                  child: ListView(
                    key: widget.storageKey,
                    controller: _scroll,
                    padding: EdgeInsetsDirectional.fromSTEB(
                      side,
                      Space.xxl,
                      side + rail,
                      Space.huge + MediaQuery.paddingOf(context).bottom,
                    ),
                    children: [widget.child],
                  ),
                ),
              ),
            ),
            if (outline && _groups.length > 1)
              PositionedDirectional(
                top: Space.xxl,
                bottom: Space.xl,
                end: side,
                width: settingsOutlineWidth,
                // The wheel over the outline still scrolls the pane.
                child: Listener(
                  onPointerSignal: (e) {
                    if (e is PointerScrollEvent && _scroll.hasClients) {
                      _scroll.position.pointerScroll(e.scrollDelta.dy);
                    }
                  },
                  child: _Outline(
                    titles: [for (final (title, _) in _groups) title],
                    active: _active,
                    onTap: _jump,
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 本页内容: a pane's groups on a track, the one being read marked.
class _Outline extends StatelessWidget {
  const _Outline({
    required this.titles,
    required this.active,
    required this.onTap,
  });
  final List<String> titles;
  final int active;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(
              start: Space.md + 2,
              top: Space.sm,
              bottom: Space.md,
            ),
            child: Semantics(
              header: true,
              child: Text(
                l10n.settingsOnThisPage,
                style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
          ),
          for (var i = 0; i < titles.length; i++)
            _OutlineItem(
              title: titles[i],
              active: i == active,
              onTap: () => onTap(i),
            ),
        ],
      ),
    );
  }
}

class _OutlineItem extends StatelessWidget {
  const _OutlineItem({
    required this.title,
    required this.active,
    required this.onTap,
  });
  final String title;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Semantics(
      button: true,
      selected: active,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Corners.xs),
        child: AnimatedContainer(
          duration: Motion.short4,
          curve: Motion.standard,
          constraints: const BoxConstraints(minHeight: 36),
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsetsDirectional.fromSTEB(
            Space.md,
            Space.xs + 2,
            Space.sm,
            Space.xs + 2,
          ),
          decoration: BoxDecoration(
            border: BorderDirectional(
              start: BorderSide(
                color: active ? cs.primary : cs.outlineVariant,
                width: 2,
              ),
            ),
          ),
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: tt.bodyMedium?.copyWith(
              color: active ? cs.primary : cs.onSurfaceVariant,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}

const double settingsColumnWidth = 760;

/// The outline beside a wide pane and the gap before it.
const double settingsOutlineWidth = 200, settingsOutlineGap = Space.xxxl;
