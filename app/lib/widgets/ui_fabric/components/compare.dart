import 'package:flutter/material.dart';

import '../../../theme/tokens.dart';
import '../fabric_chrome.dart';
import '../fabric_context.dart';
import '../fabric_parser.dart';

Widget fabricCompare(BuildContext context, FabricBinding view) {
  final b = view.block;
  final cols = fabricCells(b.value('cols'));
  final rows = b.items.map(fabricCells).toList();
  final verdict = b.value('verdict');
  final cs = Theme.of(context).colorScheme;
  if (cols.length < 2 || rows.isEmpty) return view.markdown(b.body);
  // The verdict joins selection only where the source also puts it last.
  final verdictLast =
      b.fields.indexWhere((f) => f.$1 == 'verdict') >
      b.fields.lastIndexWhere((f) => f.$1 == '');
  final picked = view.read('row');
  void pick(int i) => view.set('row', picked == '$i' ? '' : '$i');
  String cell(List<String> r, int i) => r.elementAtOrNull(i) ?? '';
  const strong = TextStyle(fontWeight: FontWeight.w600, height: 1.45);
  const plain = TextStyle(height: 1.45);
  final muted = TextStyle(
    fontWeight: FontWeight.w600,
    height: 1.4,
    color: cs.onSurfaceVariant,
  );
  final highlight = cs.secondary.withValues(alpha: .1);
  return LayoutBuilder(
    builder: (context, size) {
      final narrow = size.maxWidth <= 420;
      final Widget grid;
      if (narrow) {
        grid = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < rows.length; i++)
              Padding(
                padding: EdgeInsets.only(top: i == 0 ? 0 : Space.sm),
                child: Material(
                  color: picked == '$i'
                      ? highlight
                      : cs.onSurface.withValues(alpha: .035),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: Corners.all(Corners.md),
                    side: BorderSide(
                      color: picked == '$i'
                          ? cs.secondary
                          : cs.outlineVariant.withValues(alpha: .6),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => pick(i),
                    child: Padding(
                      padding: const EdgeInsets.all(Space.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          view.markdown(cell(rows[i], 0), style: strong),
                          for (var c = 1; c < cols.length; c++) ...[
                            const SizedBox(height: Space.sm),
                            // The column name repeats per row, so it is a
                            // label outside the selection.
                            view.markdown(
                              cols[c],
                              selectable: false,
                              style: Theme.of(context).textTheme.labelMedium!
                                  .copyWith(color: cs.onSurfaceVariant),
                            ),
                            view.markdown(cell(rows[i], c), style: plain),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      } else {
        // Share the same weights across rows. Bound the influence of a long
        // explanation so a short heading still has room for its padding.
        final weights = [
          for (var c = 0; c < cols.length; c++)
            8 +
                ([cols, ...rows].fold<int>(
                          0,
                          (n, r) => n + cell(r, c).characters.length,
                        ) ~/
                        (rows.length + 1))
                    .clamp(0, 24),
        ];
        Widget line(List<String> values, int? index) {
          final cells = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var c = 0; c < cols.length; c++)
                Expanded(
                  flex: weights[c],
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.md,
                      vertical: Space.sm + Space.xxs,
                    ),
                    child: view.markdown(
                      cell(values, c),
                      style: index == null ? muted : (c == 0 ? strong : plain),
                    ),
                  ),
                ),
            ],
          );
          if (index == null) {
            return ColoredBox(
              color: cs.onSurface.withValues(alpha: .05),
              child: cells,
            );
          }
          return Material(
            color: picked == '$index' ? highlight : Colors.transparent,
            child: InkWell(onTap: () => pick(index), child: cells),
          );
        }

        grid = DecoratedBox(
          decoration: fabricSurface(context, radius: Corners.md, tint: .6),
          child: Material(
            type: MaterialType.transparency,
            shape: RoundedSuperellipseBorder(
              borderRadius: Corners.all(Corners.md),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                line(cols, null),
                for (var i = 0; i < rows.length; i++) ...[
                  Divider(
                    height: 1,
                    thickness: 1,
                    color: cs.outlineVariant.withValues(alpha: .6),
                  ),
                  line(rows[i], i),
                ],
              ],
            ),
          ),
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          grid,
          if (verdict.isNotEmpty) ...[
            const SizedBox(height: Space.md),
            DecoratedBox(
              decoration: ShapeDecoration(
                color: cs.tertiaryContainer,
                shape: RoundedSuperellipseBorder(
                  borderRadius: Corners.all(Corners.md),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(Space.md),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: Space.xxs),
                      child: Icon(
                        Icons.balance_rounded,
                        size: 18,
                        color: cs.onTertiaryContainer,
                      ),
                    ),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: view.markdown(
                        verdict,
                        selectable: verdictLast,
                        style: TextStyle(
                          height: 1.45,
                          color: cs.onTertiaryContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      );
    },
  );
}
