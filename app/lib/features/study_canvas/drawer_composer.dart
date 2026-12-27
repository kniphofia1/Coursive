import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import '../assistant/attachment_composer.dart';

/// The editor and the controls use independent lines. Only the mode name
/// yields space to the counter, so the send target never moves sideways.
class DrawerComposer extends StatefulWidget {
  const DrawerComposer({
    super.key,
    required this.input,
    required this.tray,
    required this.mode,
    required this.voice,
    required this.onChanged,
    required this.submit,
    required this.busy,
    this.cancel,
  });

  final TextEditingController input;
  final Widget tray, mode, voice;
  final ValueChanged<String> onChanged;
  final VoidCallback? submit, cancel;
  final bool busy;

  static const limit = 4000;

  @override
  State<DrawerComposer> createState() => _DrawerComposerState();
}

class _DrawerComposerState extends State<DrawerComposer> {
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  VoidCallback? get _send {
    final value = widget.input.value;
    if (widget.busy ||
        value.text.trim().isEmpty ||
        value.text.characters.length > DrawerComposer.limit ||
        value.composing.isValid && !value.composing.isCollapsed) {
      return null;
    }
    return widget.submit;
  }

  Widget _editor(BuildContext context) {
    final field = CallbackShortcuts(
      bindings: {
        // The IME owns Return until a candidate has been committed.
        const SingleActivator(LogicalKeyboardKey.enter): () => _send?.call(),
        const SingleActivator(LogicalKeyboardKey.numpadEnter): () => _send?.call(),
      },
      child: TextField(
        key: const ValueKey('drawer-input'),
        focusNode: _focus,
        controller: widget.input,
        maxLines: 5,
        minLines: 1,
        maxLength: DrawerComposer.limit,
        maxLengthEnforcement: MaxLengthEnforcement.truncateAfterCompositionEnds,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.5),
        textInputAction: TextInputAction.newline,
        onChanged: widget.onChanged,
        decoration: InputDecoration(
          hintText: l10n.drawerCompactAsk,
          counterText: '',
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          isDense: true,
          visualDensity: VisualDensity.standard,
          hintMaxLines: 1,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
        ),
      ),
    );
    final duration = Motion.durationOf(context, Motion.short4);
    return duration == Duration.zero
        ? field
        : AnimatedSize(
            duration: duration,
            curve: Motion.emphasized,
            alignment: Alignment.topLeft,
            child: field,
          );
  }

  Widget _controls(BuildContext context) {
    final theme = Theme.of(context);
    final action = IconButton.styleFrom(
      fixedSize: const Size.square(28),
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.zero,
      shape: const CircleBorder(),
      iconSize: 18,
    );
    return SizedBox(
      key: const ValueKey('drawer-controls'),
      height: 36,
      child: Row(
        spacing: Space.xs,
        children: [
          AttachmentButton(
            style: IconButton.styleFrom(
              minimumSize: Size.zero,
              fixedSize: const Size.square(36),
              visualDensity: VisualDensity.standard,
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              iconSize: 18,
            ),
          ),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: widget.mode),
          ),
          ListenableBuilder(
            listenable: widget.input,
            builder: (_, _) {
              final left = DrawerComposer.limit - widget.input.text.characters.length;
              if (left > 200) return const SizedBox.shrink();
              return Tooltip(
                message: l10n.drawerRemaining(left),
                child: Text(
                  '$left',
                  key: const ValueKey('drawer-counter'),
                  style: fabricFigures(
                    theme.textTheme.labelSmall!.copyWith(
                      color: left <= 0 ? theme.colorScheme.error : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              );
            },
          ),
          SizedBox.square(dimension: 36, child: widget.voice),
          SizedBox.square(
            dimension: 36,
            child: Center(
              child: ListenableBuilder(
                listenable: widget.input,
                builder: (_, _) => widget.busy
                    ? IconButton.filledTonal(
                        key: const ValueKey('drawer-stop'),
                        style: action,
                        tooltip: l10n.commonStop,
                        onPressed: widget.cancel,
                        icon: const Icon(Icons.stop_rounded),
                      )
                    : IconButton.filled(
                        key: const ValueKey('drawer-send'),
                        style: action,
                        tooltip: l10n.drawerSend,
                        onPressed: _send,
                        icon: const Icon(Icons.arrow_upward_rounded),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: _focus,
      builder: (context, child) => AnimatedContainer(
        key: const ValueKey('drawer-composer'),
        duration: Motion.durationOf(context, Motion.short3),
        curve: Motion.standard,
        decoration: ShapeDecoration(
          color: fabricSurface(context, tint: 1.4).color,
          shape: RoundedSuperellipseBorder(
            borderRadius: Corners.all(Corners.lgIncreased),
            side: BorderSide(color: _focus.hasFocus ? cs.primary.withValues(alpha: .7) : cs.outlineVariant),
          ),
        ),
        padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xs),
        child: child,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [widget.tray, _editor(context), _controls(context)],
      ),
    );
  }
}
