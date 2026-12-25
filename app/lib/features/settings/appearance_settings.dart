import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import 'settings_tiles.dart';

class SettingsAppearance extends StatelessWidget {
  const SettingsAppearance({super.key});
  @override
  Widget build(BuildContext context) {
    final p = context.watch<UiPrefs>();
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return FutureBuilder(
      future: DynamicColorPlugin.getAccentColor(),
      builder: (context, snap) {
        final hasSystem = snap.data != null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: Space.sm),
            SegmentedButton<ThemeMode>(
              segments: [
                ButtonSegment(
                  value: ThemeMode.system,
                  icon: Icon(Icons.brightness_auto_outlined),
                  label: Text(l10n.themeSystem),
                ),
                ButtonSegment(
                  value: ThemeMode.light,
                  icon: Icon(Icons.light_mode_outlined),
                  label: Text(l10n.themeLight),
                ),
                ButtonSegment(
                  value: ThemeMode.dark,
                  icon: Icon(Icons.dark_mode_outlined),
                  label: Text(l10n.themeDark),
                ),
              ],
              selected: {p.themeMode},
              onSelectionChanged: (s) => p.update((x) => x.themeMode = s.first),
            ),
            const SizedBox(height: Space.md),
            if (hasSystem)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: p.dynamicColor,
                onChanged: (v) => p.update((x) => x.dynamicColor = v),
                title: Text(l10n.settingsUseSystemAccent),
                subtitle: Text(l10n.settingsUseSystemAccentHint),
              ),
            AnimatedOpacity(
              opacity: hasSystem && p.dynamicColor ? 0.4 : 1,
              duration: Motion.durationOf(context, Motion.medium1),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.settingsThemeColor, style: tt.titleSmall),
                  const SizedBox(height: Space.sm),
                  Wrap(
                    spacing: Space.md,
                    runSpacing: Space.md,
                    children: [
                      for (final (name, c) in kSeedPalette)
                        Tooltip(
                          message: name,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => p.update((x) {
                              x.seed = c;
                              x.dynamicColor = false;
                            }),
                            child: AnimatedContainer(
                              duration: Motion.durationOf(
                                context,
                                Motion.medium1,
                              ),
                              curve: Motion.emphasized,
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                color: c,
                                borderRadius: BorderRadius.circular(
                                  p.seed.toARGB32() == c.toARGB32()
                                      ? Corners.md
                                      : 22,
                                ),
                                border: Border.all(
                                  color: p.seed.toARGB32() == c.toARGB32()
                                      ? cs.onSurface
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                              child: p.seed.toARGB32() == c.toARGB32()
                                  ? const Icon(
                                      Icons.check_rounded,
                                      color: Colors.white,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: Space.lg),
            Text(l10n.settingsSchemeStyle, style: tt.titleSmall),
            const SizedBox(height: Space.sm),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final e in kVariantLabels.entries)
                  ChoiceChip(
                    label: Text(e.value),
                    selected: p.variant == e.key,
                    onSelected: (_) => p.update((x) => x.variant = e.key),
                  ),
              ],
            ),
            const SizedBox(height: Space.lg),
            Text(l10n.settingsContrast, style: tt.titleSmall),
            const SizedBox(height: Space.sm),
            SegmentedButton<ContrastLevel>(
              segments: [
                for (final c in ContrastLevel.values)
                  ButtonSegment(value: c, label: Text(c.label)),
              ],
              selected: {p.contrast},
              onSelectionChanged: (s) => p.update((x) => x.contrast = s.first),
            ),
            const SizedBox(height: Space.lg),
            DropdownMenu<String?>(
              label: Text(l10n.settingsFont),
              initialSelection: p.fontFamily,
              expandedInsets: EdgeInsets.zero,
              dropdownMenuEntries: [
                for (final (l, f) in kFontChoices)
                  DropdownMenuEntry(value: f, label: l),
              ],
              onSelected: (v) => p.update((x) => x.fontFamily = v),
            ),
            SettingsSliderTile(
              title: l10n.settingsTextSize,
              value: p.textScale,
              min: 0.85,
              max: 1.3,
              divisions: 9,
              label: '${(p.textScale * 100).round()}%',
              onChanged: (v) => p.update((x) => x.textScale = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: p.compactDensity,
              onChanged: (v) => p.update((x) => x.compactDensity = v),
              title: Text(l10n.settingsCompact),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: p.reduceMotion,
              onChanged: (v) => p.update((x) => x.reduceMotion = v),
              title: Text(l10n.settingsReduceMotion),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: p.glass,
              onChanged: p.contrast == ContrastLevel.high
                  ? null
                  : (v) => p.update((x) => x.glass = v),
              title: Text(l10n.settingsGlass),
              subtitle: Text(
                p.contrast == ContrastLevel.high
                    ? l10n.settingsGlassHighContrast
                    : l10n.settingsGlassHint,
              ),
            ),
          ],
        );
      },
    );
  }
}
