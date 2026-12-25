import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import 'settings_tiles.dart';

class SettingsPlayerSettings extends StatelessWidget {
  const SettingsPlayerSettings({super.key});
  @override
  Widget build(BuildContext context) {
    final p = context.watch<UiPrefs>();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.sm),
          child: Row(
            children: [
              Expanded(child: Text(l10n.settingsLectureView)),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: true,
                    label: Text(l10n.settingsLectureViewCanvas),
                  ),
                  ButtonSegment(
                    value: false,
                    label: Text(l10n.settingsLectureViewPlayer),
                  ),
                ],
                selected: {p.lectureCanvas},
                onSelectionChanged: (s) =>
                    p.update((x) => x.lectureCanvas = s.single),
              ),
            ],
          ),
        ),
        SettingsSliderTile(
          title: l10n.settingsDefaultSpeed,
          value: p.defaultSpeed,
          min: 0.5,
          max: 3,
          divisions: 10,
          label: '${p.defaultSpeed}×',
          onChanged: (v) =>
              p.update((x) => x.defaultSpeed = (v * 4).round() / 4),
        ),
        SettingsSliderTile(
          title: l10n.settingsBoostSpeed,
          subtitle: l10n.settingsBoostSpeedHint,
          value: p.boostSpeed,
          min: 1.5,
          max: 4,
          divisions: 10,
          label: '${p.boostSpeed}×',
          onChanged: (v) => p.update((x) => x.boostSpeed = (v * 4).round() / 4),
        ),
        SettingsSliderTile(
          title: l10n.settingsSeekStep,
          value: p.seekStepSec.toDouble(),
          min: 5,
          max: 30,
          divisions: 5,
          label: l10n.commonSecondsValue(p.seekStepSec),
          onChanged: (v) => p.update((x) => x.seekStepSec = v.round()),
        ),
        SettingsSliderTile(
          title: l10n.settingsSubtitleSize,
          value: p.subtitleScale,
          min: 0.8,
          max: 1.6,
          divisions: 8,
          label: '${(p.subtitleScale * 100).round()}%',
          onChanged: (v) => p.update((x) => x.subtitleScale = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.autoResume,
          onChanged: (v) => p.update((x) => x.autoResume = v),
          title: Text(l10n.settingsResume),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.showSubtitles,
          onChanged: (v) => p.update((x) => x.showSubtitles = v),
          title: Text(l10n.settingsShowSubtitlesHint),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: p.slideFollow,
          onChanged: (v) => p.update((x) => x.slideFollow = v),
          title: Text(l10n.settingsSlidesFollowHint),
        ),
        const SizedBox(height: Space.sm),
        Text(
          l10n.settingsShortcutsBody,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            height: 1.6,
          ),
        ),
      ],
    );
  }
}
