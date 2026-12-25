import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../courseware/courseware.dart';
import 'lecture_player.dart';
import '../../core/reference_navigation.dart';
import '../../l10n/l10n.dart';

import 'player_slides.dart';

class PlayerMaterialsTab extends StatefulWidget {
  const PlayerMaterialsTab({super.key, required this.ctl});
  final LecturePlayer ctl;
  @override
  State<PlayerMaterialsTab> createState() => _MaterialsTabState();
}

class _MaterialsTabState extends State<PlayerMaterialsTab>
    with AutomaticKeepAliveClientMixin {
  bool? _slides;

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ctl = widget.ctl;
    final slides = _slides ?? (ctl.slides.isNotEmpty || ctl.courseware.isEmpty);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, 0),
          child: SizedBox(
            width: double.infinity,
            child: SegmentedButton<bool>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity(vertical: -2),
              ),
              segments: [
                ButtonSegment(
                  value: true,
                  icon: const Icon(Icons.slideshow_outlined, size: 18),
                  label: Text(
                    ctl.slides.isEmpty
                        ? l10n.assetSlides
                        : l10n.panelSlidesCount(ctl.slides.length),
                  ),
                ),
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.description_outlined, size: 18),
                  label: Text(
                    ctl.courseware.isEmpty
                        ? l10n.assetCourseware
                        : l10n.panelCoursewareCount(ctl.courseware.length),
                  ),
                ),
              ],
              selected: {slides},
              onSelectionChanged: (v) => setState(() => _slides = v.first),
            ),
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: Motion.durationOf(context, Motion.medium2),
            switchInCurve: Motion.emphasizedDecelerate,
            child: slides
                ? PlayerSlidesTab(key: const ValueKey('ppt'), ctl: ctl)
                : CoursewareList(
                    key: const ValueKey('cw'),
                    lectureId: ctl.lectureId,
                    files: ctl.courseware,
                    onChanged: ctl.reloadCourseware,
                    onRef: openRef,
                  ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- slides
