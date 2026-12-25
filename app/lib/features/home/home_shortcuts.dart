import 'package:flutter/material.dart';

import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../assistant/assistant_presentation.dart';
import '../library/notebooks.dart';
import 'home_layout.dart';
import 'canvas_start.dart';

import 'package:file_selector/file_selector.dart';

import 'home_tile_frame.dart';

class HomeQuickTile extends StatelessWidget {
  const HomeQuickTile({super.key, required this.form});
  final TileForm form;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final actions = [
      (
        Icons.add_rounded,
        l10n.canvasStartNew,
        () => createDocument(context, ''),
      ),
      (
        Icons.upload_file_rounded,
        l10n.homeImportFiles,
        () => pickCanvasFiles(context),
      ),
      (
        Icons.auto_awesome_rounded,
        l10n.commonAssistant,
        () => openAssistantPanel(context),
      ),
      (
        Icons.event_note_rounded,
        l10n.commonSchedule,
        () => homeGo(Tabs.schedule),
      ),
    ];
    final labelled = form != TileForm.small;
    final beside = form == TileForm.banner;
    Widget button(int i) {
      final a = actions[i];
      final colors = [
        (cs.primaryContainer, cs.onPrimaryContainer),
        (cs.secondaryContainer, cs.onSecondaryContainer),
        (cs.tertiaryContainer, cs.onTertiaryContainer),
        (cs.surfaceContainerHighest, cs.onSurfaceVariant),
      ][i];
      return _QuickButton(
        icon: a.$1,
        label: a.$2,
        showLabel: labelled,
        beside: beside,
        color: colors.$1,
        onColor: colors.$2,
        onTap: a.$3,
        labelStyle: beside ? tt.labelLarge : tt.labelMedium,
      );
    }

    final inRow = form == TileForm.wide || form == TileForm.banner;
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(Corners.xl),
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: inRow
            ? Row(
                children: [
                  for (var i = 0; i < 4; i++) Expanded(child: button(i)),
                ],
              )
            : Column(
                children: [
                  for (final r in [0, 2])
                    Expanded(
                      child: Row(
                        children: [
                          for (final i in [r, r + 1])
                            Expanded(child: button(i)),
                        ],
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

class _QuickButton extends StatefulWidget {
  const _QuickButton({
    required this.icon,
    required this.label,
    required this.showLabel,
    this.beside = false,
    required this.color,
    required this.onColor,
    required this.onTap,
    required this.labelStyle,
  });
  final IconData icon;
  final String label;
  final bool showLabel;

  /// The label beside the icon rather than under it.
  final bool beside;
  final Color color, onColor;
  final VoidCallback onTap;
  final TextStyle? labelStyle;
  @override
  State<_QuickButton> createState() => _QuickButtonState();
}

class _QuickButtonState extends State<_QuickButton> {
  bool _hover = false, _down = false;

  @override
  Widget build(BuildContext context) {
    // Pressed, the shape rounds into a circle (M3 expressive shape morph).
    final radius = _down
        ? 40.0
        : _hover
        ? 20.0
        : 14.0;
    return Padding(
      padding: const EdgeInsets.all(Space.xxs),
      child: Tooltip(
        // A shown label says it already.
        message: widget.showLabel ? '' : widget.label,
        excludeFromSemantics: widget.showLabel,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            onTapDown: (_) => setState(() => _down = true),
            onTapCancel: () => setState(() => _down = false),
            onTapUp: (_) => setState(() => _down = false),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: radius),
              duration: Motion.medium2,
              curve: Motion.emphasized,
              builder: (context, r, child) => Material(
                color: widget.color,
                borderRadius: BorderRadius.circular(r),
                clipBehavior: Clip.antiAlias,
                child: child,
              ),
              child: InkWell(
                onTap: widget.onTap,
                child: Center(
                  child: Flex(
                    direction: widget.beside ? Axis.horizontal : Axis.vertical,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(widget.icon, color: widget.onColor),
                      if (widget.showLabel) ...[
                        SizedBox.square(
                          dimension: widget.beside ? Space.sm : Space.xxs,
                        ),
                        Flexible(
                          child: Text(
                            widget.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: widget.labelStyle?.copyWith(
                              color: widget.onColor,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the file picker and starts a canvas from the chosen files.
Future<void> pickCanvasFiles(BuildContext context) async {
  final files = await openFiles();
  if (!context.mounted || files.isEmpty) return;
  await importCanvasFiles(context, files);
}
