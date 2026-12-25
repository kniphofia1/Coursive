import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import '../states.dart';
import 'fabric_chrome.dart';
import 'fabric_context.dart';
import 'fabric_parser.dart';

Widget fabricTier0(BuildContext context, FabricBinding view) {
  final b = view.block;
  if (b.kind == 'task') {
    final checked = b.value('checked').isNotEmpty;
    final done = view.flag('checked', checked);
    // Its own ink layer: a host card or glass pane may paint between this
    // tile and the nearest Material.
    return Material(
      type: MaterialType.transparency,
      child: CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
        controlAffinity: ListTileControlAffinity.leading,
        shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.sm)),
        value: done,
        title: view.markdown(
          b.items.first,
          style: done
              ? TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  decoration: TextDecoration.lineThrough,
                )
              : null,
        ),
        onChanged: (_) => view.toggle('checked', checked),
      ),
    );
  }
  if (b.kind == 'table') return _Table(view);
  if (b.kind == 'details') return _Details(view);
  return _Callout(view);
}

class _Details extends StatefulWidget {
  const _Details(this.view);
  final FabricBinding view;
  @override
  State<_Details> createState() => _DetailsState();
}

class _DetailsState extends State<_Details> {
  var _open = false;
  @override
  Widget build(BuildContext context) {
    final b = widget.view.block;
    final title = b.title.trim();
    return FabricDisclosure(
      open: _open,
      onToggle: () => setState(() => _open = !_open),
      title: title.isEmpty
          ? Text(l10n.fabricDetails, style: fabricTitleStyle(context))
          : widget.view.markdown(title, style: fabricTitleStyle(context)),
      child: widget.view.markdown(b.items.first),
    );
  }
}

/// Semantic callouts: a tinted container whose glyph and label carry the
/// accent. Opening one is a moment of reading, so it is not saved.
class _Callout extends StatefulWidget {
  const _Callout(this.view);
  final FabricBinding view;
  @override
  State<_Callout> createState() => _CalloutState();
}

class _CalloutState extends State<_Callout> {
  late var _open = widget.view.block.value('collapsed') != '-';

  @override
  Widget build(BuildContext context) {
    final view = widget.view, b = view.block;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final (icon, label, accent) = switch (b.kind) {
      'theorem' => (Icons.functions_rounded, l10n.fabricTheorem, cs.primary),
      'proof' => (Icons.rule_rounded, l10n.fabricProof, cs.secondary),
      'pitfall' => (Icons.error_outline_rounded, l10n.fabricPitfall, cs.error),
      'warning' => (Icons.warning_amber_rounded, l10n.fabricWarning, cs.error),
      'tip' => (Icons.lightbulb_outline_rounded, l10n.fabricTip, cs.tertiary),
      'example' => (Icons.menu_book_rounded, l10n.fabricExample, cs.secondary),
      _ => (Icons.notes_rounded, l10n.fabricDetails, cs.secondary),
    };
    final shape = RoundedSuperellipseBorder(
      borderRadius: Corners.all(Corners.lg),
    );
    final title = b.title.trim();
    return Material(
      color: accent.withValues(alpha: dark ? .13 : .075),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.sm + Space.xxs,
                Space.sm,
                Space.sm + Space.xxs,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xxs),
                    child: Icon(icon, size: 20, color: accent),
                  ),
                  const SizedBox(width: Space.sm),
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xxs),
                    child: Text(
                      label,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: title.isEmpty
                        ? const SizedBox.shrink()
                        : view.markdown(
                            title,
                            style: fabricTitleStyle(context),
                          ),
                  ),
                  AnimatedRotation(
                    turns: _open ? .5 : 0,
                    duration: Motion.durationOf(context, Motion.medium2),
                    curve: Motion.emphasized,
                    child: Icon(
                      Icons.expand_more_rounded,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          FabricReveal(
            open: _open,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md + 20 + Space.sm,
                0,
                Space.lg,
                Space.md,
              ),
              child: view.markdown(b.items.first),
            ),
          ),
        ],
      ),
    );
  }
}

final _markup = RegExp(r'[*_`$\\]|\[\[[^\]]*\]\]');

/// GFM tables keep their reading order unless a reader sorts them. Filtering
/// appears only when a table is long enough to need it; neither is saved.
class _Table extends StatefulWidget {
  const _Table(this.view);
  final FabricBinding view;
  @override
  State<_Table> createState() => _TableState();
}

class _TableState extends State<_Table> {
  int? _sort;
  var _descending = false, _filter = '';
  final _hover = ValueNotifier<int?>(null);

  @override
  void dispose() {
    _hover.dispose();
    super.dispose();
  }

  void _copy(List<String> row) {
    Clipboard.setData(ClipboardData(text: row.join('\t')));
    showToast(context, l10n.commonCopied, kind: ToastKind.success);
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final cols = fabricCells(view.block.value('cols'));
    final all = view.block.items.map(fabricCells).toList();
    String cell(List<String> r, int i) => r.elementAtOrNull(i) ?? '';
    final numeric = [
      for (var i = 0; i < cols.length; i++)
        all.isNotEmpty &&
            all.every(
              (r) => num.tryParse(cell(r, i).replaceAll(',', '')) != null,
            ),
    ];
    final needle = _filter.trim().toLowerCase();
    final rows = [
      for (final r in all)
        if (needle.isEmpty || r.join(' ').toLowerCase().contains(needle)) r,
    ];
    final sort = _sort;
    if (sort != null && sort < cols.length) {
      rows.sort((a, b) {
        final x = cell(a, sort), y = cell(b, sort);
        final l = num.tryParse(x.replaceAll(',', ''));
        final r = num.tryParse(y.replaceAll(',', ''));
        return (_descending ? -1 : 1) *
            (l != null && r != null ? l.compareTo(r) : x.compareTo(y));
      });
    }
    // A sorted table no longer follows its source, so it leaves selection.
    final selectable = sort == null;
    final base = DefaultTextStyle.of(context).style;
    final measure = TextPainter(textDirection: TextDirection.ltr);
    double width(String text, TextStyle style) {
      measure.text = TextSpan(text: text.replaceAll(_markup, ''), style: style);
      measure.layout();
      return measure.width;
    }

    final header = base.copyWith(fontWeight: FontWeight.w600);
    final widths = [
      for (var i = 0; i < cols.length; i++)
        (all
                    .take(40)
                    .map((r) => width(cell(r, i), base))
                    .fold<double>(
                      width(cols[i], header) + (sort == i ? 20 : 0),
                      math.max,
                    ) +
                Space.md * 2)
            .clamp(72.0, 280.0),
    ];
    measure.dispose();
    final touch = {
      TargetPlatform.android,
      TargetPlatform.iOS,
    }.contains(theme.platform);
    const copyWidth = 36.0;
    return LayoutBuilder(
      builder: (context, size) {
        final natural = widths.fold<double>(copyWidth, (a, b) => a + b);
        final fits = natural <= size.maxWidth;
        final scale = fits
            ? (size.maxWidth - copyWidth) / (natural - copyWidth)
            : 1.0;
        Widget line(List<String> values, {int? index}) {
          final head = index == null;
          final cells = <Widget>[
            for (var i = 0; i < cols.length; i++)
              SizedBox(
                width: widths[i] * scale,
                child: head
                    ? _HeaderCell(
                        sorted: sort == i,
                        descending: _descending,
                        numeric: numeric[i],
                        onTap: () => setState(() {
                          _descending = sort == i && !_descending;
                          _sort = sort == i && !_descending ? null : i;
                          if (_sort == null) _descending = false;
                        }),
                        child: view.markdown(
                          cols[i],
                          selectable: selectable,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            height: 1.4,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                          vertical: Space.sm,
                        ),
                        child: Align(
                          alignment: numeric[i]
                              ? AlignmentDirectional.centerEnd
                              : AlignmentDirectional.centerStart,
                          child: view.markdown(
                            cell(values, i),
                            selectable: selectable,
                            style: TextStyle(
                              height: 1.45,
                              fontFeatures: numeric[i]
                                  ? const [FontFeature.tabularFigures()]
                                  : null,
                            ),
                          ),
                        ),
                      ),
              ),
            SizedBox(
              width: copyWidth,
              child: head
                  ? null
                  : ValueListenableBuilder(
                      valueListenable: _hover,
                      builder: (context, hover, button) => AnimatedOpacity(
                        opacity: touch || hover == index ? 1 : 0,
                        duration: Motion.durationOf(context, Motion.short3),
                        child: button,
                      ),
                      child: IconButton(
                        tooltip: l10n.fabricCopyRow,
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        color: cs.onSurfaceVariant,
                        onPressed: () => _copy(values),
                        icon: const Icon(Icons.content_copy_rounded),
                      ),
                    ),
            ),
          ];
          final row = Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: cells,
          );
          if (head) {
            return ColoredBox(
              color: cs.onSurface.withValues(alpha: .05),
              child: row,
            );
          }
          return MouseRegion(
            onEnter: (_) => _hover.value = index,
            onExit: (_) {
              if (_hover.value == index) _hover.value = null;
            },
            child: row,
          );
        }

        final rule = Divider(
          height: 1,
          thickness: 1,
          color: cs.outlineVariant.withValues(alpha: .6),
        );
        Widget table = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            line(cols),
            for (final (i, r) in rows.indexed) ...[
              SizedBox(width: fits ? size.maxWidth : natural, child: rule),
              line(r, index: i),
            ],
          ],
        );
        if (!fits) table = FabricSideScroll(child: table);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (all.length >= 8) ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SizedBox(
                  width: math.min(260, size.maxWidth),
                  height: 36,
                  child: TextField(
                    maxLength: 100,
                    style: theme.textTheme.bodyMedium,
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: cs.onSurface.withValues(alpha: .05),
                      hintText: l10n.fabricFilter,
                      counterText: '',
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: Space.md,
                      ),
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      prefixIconConstraints: const BoxConstraints(minWidth: 36),
                      border: OutlineInputBorder(
                        borderRadius: Corners.all(Corners.full),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (s) => setState(() => _filter = s),
                  ),
                ),
              ),
              const SizedBox(height: Space.sm),
            ],
            DecoratedBox(
              decoration: fabricSurface(context, radius: Corners.md, tint: .6),
              child: Material(
                type: MaterialType.transparency,
                shape: RoundedSuperellipseBorder(
                  borderRadius: Corners.all(Corners.md),
                ),
                clipBehavior: Clip.antiAlias,
                child: table,
              ),
            ),
          ],
        );
      },
    );
  }
}

class _HeaderCell extends StatelessWidget {
  const _HeaderCell({
    required this.sorted,
    required this.descending,
    required this.numeric,
    required this.onTap,
    required this.child,
  });
  final bool sorted, descending, numeric;
  final VoidCallback onTap;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.md,
          vertical: Space.sm + Space.xxs,
        ),
        child: Row(
          mainAxisAlignment: numeric
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: [
            Flexible(child: child),
            if (sorted) ...[
              const SizedBox(width: Space.xs),
              Icon(
                descending
                    ? Icons.arrow_downward_rounded
                    : Icons.arrow_upward_rounded,
                size: 16,
                color: cs.primary,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
