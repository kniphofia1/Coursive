import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/heatmap.dart';
import '../../widgets/organic_shapes.dart';
import '../activity/activity_page.dart';
import 'home_layout.dart';
import 'home_tile_frame.dart';

void _openActivity(BuildContext context) =>
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const ActivityPage()));

/// A figure over its label.
class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, this.large = false});
  final String value, label;
  final bool large;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: (large ? tt.headlineMedium : tt.titleLarge)?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
      ],
    );
  }
}

/// Study activity: this week's time on a small square; on a strip the week
/// beside a heatmap as high as the row; on a large tile the figures over
/// the heatmap; on a hero the figures in a column beside a year of it.
class HomeActivityTile extends StatelessWidget {
  const HomeActivityTile({super.key, required this.form});
  final TileForm form;

  @override
  Widget build(BuildContext context) => ActivityCard(
    builder: (context, a) {
      final cs = Theme.of(context).colorScheme;
      final tt = Theme.of(context).textTheme;
      // The heatmap at the cell size its height allows, against the right edge.
      Widget heatmap({double max = 12}) => LayoutBuilder(
        builder: (context, c) => Align(
          alignment: Alignment.topRight,
          child: a.heatmap(
            context,
            width: c.maxWidth,
            cell: ActivitySnapshot.cellFor(c.maxHeight, max: max),
          ),
        ),
      );
      final link = HomeLink(
        label: l10n.homeStatistics,
        onTap: () => _openActivity(context),
      );
      switch (form) {
        case TileForm.small:
          return HomeGlance(
            icon: Icons.local_fire_department_rounded,
            shape: OrganicShape.sunny,
            markColor: cs.tertiaryContainer,
            onMark: cs.onTertiaryContainer,
            value: a.week,
            label: l10n.activityThisWeek,
            corner: a.data == null || a.data!.current == 0
                ? null
                : HomePill(
                    icon: Icons.bolt_rounded,
                    text: a.streak,
                    color: cs.tertiaryContainer,
                    onColor: cs.onTertiaryContainer,
                  ),
            onTap: () => _openActivity(context),
          );
        case TileForm.wide || TileForm.banner:
          final banner = form == TileForm.banner;
          return Material(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(Corners.xl),
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xs,
                Space.xs,
                Space.lg,
                Space.md,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: banner ? 196 : 124,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(Corners.lg),
                      onTap: () => _openActivity(context),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Space.sm,
                          Space.sm,
                          Space.sm,
                          0,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                const HomeMark(
                                  icon: Icons.insights_rounded,
                                  size: 24,
                                ),
                                const SizedBox(width: Space.xs + 2),
                                Expanded(
                                  child: Text(
                                    HomeModule.activity.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: tt.titleSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const Spacer(),
                            if (banner)
                              Row(
                                children: [
                                  Expanded(
                                    child: _Stat(
                                      value: a.week,
                                      label: l10n.activityThisWeek,
                                    ),
                                  ),
                                  Expanded(
                                    child: _Stat(
                                      value: a.streak,
                                      label: l10n.activityStreak,
                                    ),
                                  ),
                                ],
                              )
                            else
                              _Stat(
                                value: a.week,
                                label: l10n.activityThisWeek,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: Space.sm),
                      child: heatmap(),
                    ),
                  ),
                ],
              ),
            ),
          );
        case TileForm.hero:
          return HomeTileFrame(
            module: HomeModule.activity,
            action: link,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 188,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Stat(
                        value: a.week,
                        label: l10n.activityThisWeek,
                        large: true,
                      ),
                      const SizedBox(height: Space.md),
                      Row(
                        children: [
                          Expanded(
                            child: _Stat(
                              value: a.streak,
                              label: l10n.activityStreak,
                            ),
                          ),
                          Expanded(
                            child: _Stat(
                              value: a.longest,
                              label: l10n.activityLongestStreak,
                            ),
                          ),
                        ],
                      ),
                      const Spacer(),
                      const HeatLegend(),
                    ],
                  ),
                ),
                const SizedBox(width: Space.xl),
                Expanded(child: heatmap(max: 16)),
              ],
            ),
          );
        default:
          return HomeTileFrame(
            module: HomeModule.activity,
            action: link,
            child: LayoutBuilder(
              builder: (context, c) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: _Stat(
                          value: a.week,
                          label: l10n.activityThisWeek,
                        ),
                      ),
                      Expanded(
                        child: _Stat(
                          value: a.streak,
                          label: l10n.activityStreak,
                        ),
                      ),
                      if (c.maxWidth >= 440) const HeatLegend(),
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  Expanded(child: heatmap()),
                ],
              ),
            ),
          );
      }
    },
  );
}

/// This term's courses, most recently studied first: how many on a small
/// square, a row of them on a strip, a grid on a large tile, and on a hero
/// banners of their art with the latest one wide.
