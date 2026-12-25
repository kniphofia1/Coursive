import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../theme/tokens.dart';
import '../../../l10n/l10n.dart';
import '../fabric_chrome.dart';
import '../fabric_context.dart';
import '../fabric_parser.dart';

class FabricFlip extends StatelessWidget {
  const FabricFlip({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: reduced ? Motion.short2 : Motion.medium2,
      transitionBuilder: (child, animation) {
        if (reduced) return FadeTransition(opacity: animation, child: child);
        return AnimatedBuilder(
          animation: animation,
          child: child,
          builder: (_, face) {
            final angle = (1 - animation.value) * math.pi;
            return Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, .001)
                ..rotateY(angle),
              child: Opacity(
                opacity: animation.value < .5 ? 0 : 1,
                child: face,
              ),
            );
          },
        );
      },
      child: child,
    );
  }
}

class FabricCards extends StatefulWidget {
  const FabricCards(this.view, {super.key});
  final FabricBinding view;
  @override
  State<FabricCards> createState() => _CardsState();
}

class _CardsState extends State<FabricCards> {
  final _focus = FocusNode();
  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final items = view.block.items;
    if (items.isEmpty) return view.markdown(view.block.body);
    final index = (int.tryParse(view.read('index') ?? '') ?? 0).clamp(
      0,
      items.length - 1,
    );
    final parts = fabricCells(items[index], table: false);
    final front = parts.removeAt(0);
    final back = view.flag('back') && parts.isNotEmpty;
    void move(int d) {
      _focus.requestFocus();
      if (index + d < 0 || index + d >= items.length) return;
      view.set('index', '${index + d}');
      view.set('back', '0');
    }

    final text = (back ? parts.join('|') : front).trim();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final face = back
        ? cs.tertiaryContainer
        : dark
        ? cs.onSurface.withValues(alpha: .08)
        : cs.surfaceContainerLowest;
    final ink = back ? cs.onTertiaryContainer : cs.onSurface;
    return Focus(
      focusNode: _focus,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
          move(-1);
        } else if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
          move(1);
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: parts.isNotEmpty,
            label: l10n.fabricFlip,
            child: FabricFlip(
              child: Material(
                key: ValueKey((index, back)),
                color: face,
                shape: RoundedSuperellipseBorder(
                  borderRadius: Corners.all(Corners.lg),
                  side: BorderSide(
                    color: back
                        ? Colors.transparent
                        : cs.outlineVariant.withValues(alpha: .7),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: parts.isEmpty
                      ? null
                      : () {
                          _focus.requestFocus();
                          view.toggle('back');
                        },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 148),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            Space.xl,
                            Space.xl,
                            Space.xl,
                            Space.xxl,
                          ),
                          child: Center(
                            child: view.markdown(
                              _display(text),
                              selectable: _display(text) == text,
                              style: back
                                  ? TextStyle(height: 1.5, color: ink)
                                  : fabricTitleStyle(context, ink).copyWith(
                                      fontSize:
                                          (fabricTitleStyle(context).fontSize ??
                                              14) +
                                          2,
                                      height: 1.45,
                                    ),
                            ),
                          ),
                        ),
                        if (parts.isNotEmpty)
                          PositionedDirectional(
                            end: Space.md,
                            bottom: Space.sm,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.flip_rounded,
                                  size: 14,
                                  color: ink.withValues(alpha: .6),
                                ),
                                const SizedBox(width: Space.xs),
                                Text(
                                  l10n.fabricFlip,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: ink.withValues(alpha: .6),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              IconButton(
                tooltip: l10n.fabricPrevious,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: index == 0 ? null : () => move(-1),
              ),
              Expanded(
                child: items.length <= 12
                    ? Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (var i = 0; i < items.length; i++)
                            AnimatedContainer(
                              duration: Motion.durationOf(
                                context,
                                Motion.medium2,
                              ),
                              curve: Motion.emphasized,
                              margin: const EdgeInsets.symmetric(
                                horizontal: Space.xxs + 1,
                              ),
                              width: i == index ? 18 : 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: i == index
                                    ? cs.primary
                                    : cs.outlineVariant,
                                borderRadius: Corners.all(Corners.full),
                              ),
                            ),
                        ],
                      )
                    : Text(
                        '${index + 1} / ${items.length}',
                        textAlign: TextAlign.center,
                        style: fabricFigures(
                          theme.textTheme.labelMedium!.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
              ),
              IconButton(
                tooltip: l10n.fabricNext,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: index == items.length - 1 ? null : () => move(1),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A face that is one inline formula reads better as display math.
String _display(String face) =>
    RegExp(r'^\$[^$\n]+\$$').hasMatch(face) ? '\$$face\$' : face;
