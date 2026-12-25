import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import 'fabric_chrome.dart';
import 'fabric_context.dart';
import 'fabric_gate.dart';
import 'fabric_parser.dart';
import 'tier0_widgets.dart';
import 'components/steps.dart';
import 'components/check.dart';
import 'components/compare.dart';
import 'components/actions.dart';
import 'components/formula.dart';
import 'components/cards.dart';
import 'components/flow.dart';
import 'components/ref.dart';

class FabricRegistry extends StatelessWidget {
  const FabricRegistry(this.host, this.block, this.markdown, {super.key});
  final UiFabricContext host;
  final FabricBlock block;
  final FabricText markdown;
  @override
  Widget build(BuildContext context) {
    if (block.kind == 'actions' && (!host.allows('actions') || !block.closed)) {
      return const SizedBox.shrink();
    }
    host.store.bind(host.scopeId, block);
    final changes = host.viewport;
    if (changes == null) return _build(context);
    // Pan and zoom tick on every frame. Rebuild the expensive subtree only
    // when crossing a visibility or interaction boundary.
    var policy = (host.interactive, host.overview);
    var child = _build(context);
    return ListenableBuilder(
      listenable: changes,
      builder: (context, _) {
        final next = (host.interactive, host.overview);
        if (policy != next) {
          policy = next;
          child = _build(context);
        }
        return child;
      },
    );
  }

  Widget _build(BuildContext context) {
    return FabricGate(
      host: host,
      // Chrome and generated text stay out of the host's selection. Fields
      // rejoin it through [markdown] when they keep their source order.
      child: SelectionContainer.disabled(
        child: Padding(
          // A run of task lines reads as one list.
          padding: EdgeInsets.symmetric(
            vertical: block.kind == 'task' ? 0 : Space.sm,
          ),
          child: StatefulBuilder(
            builder: (context, update) {
              final view = FabricBinding(
                host,
                block,
                // Completed lines can expand while streaming. Embedded links
                // become live only once the block is final.
                block.closed
                    ? markdown
                    : (field, {style, selectable = true}) => ExcludeFocus(
                        child: IgnorePointer(
                          child: markdown(
                            field,
                            style: style,
                            selectable: selectable,
                          ),
                        ),
                      ),
                () => update(() {}),
              );
              if (block.tier0) return fabricTier0(context, view);
              if (block.fallback || !host.allows(block.kind)) {
                return _Fallback(view);
              }
              return switch (block.kind) {
                'actions' => fabricActions(context, view),
                'ref' => fabricRef(context, view),
                _ => _Shell(view),
              };
            },
          ),
        ),
      ),
    );
  }
}

class _Fallback extends StatefulWidget {
  const _Fallback(this.view);
  final FabricBinding view;
  @override
  State<_Fallback> createState() => _FallbackState();
}

class _FallbackState extends State<_Fallback> {
  var _open = false;
  @override
  Widget build(BuildContext context) {
    final block = widget.view.block;
    final title = block.fallbackTitle;
    return FabricDisclosure(
      open: _open,
      onToggle: () => setState(() => _open = !_open),
      leading: Icon(
        Icons.code_rounded,
        size: 18,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      title: Text(
        title.isEmpty ? l10n.fabricDetails : title,
        style: fabricTitleStyle(context),
      ),
      child: FabricRaw(block.body),
    );
  }
}

/// One frame for every Tier 1 component. Viewing the source and expanding a
/// compact plot are moments, not answers, so they never reach the store.
class _Shell extends StatefulWidget {
  const _Shell(this.view);
  final FabricBinding view;
  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> {
  var _raw = false, _expanded = false;

  @override
  void didUpdateWidget(_Shell old) {
    super.didUpdateWidget(old);
    // Another conversation or an edited block starts from its rendered form.
    if (old.view.host.scopeId != widget.view.host.scopeId ||
        (old.view.block.closed && old.view.block.hash != widget.view.block.hash)) {
      _raw = false;
      _expanded = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view, host = view.host, block = view.block;
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final kind = block.kind;
    final (icon, label, fill, ink) = fabricKind(context, kind);
    final heavy = kind == 'plot' || kind == 'flow';
    final compact = heavy && host.surface == UiFabricSurface.aside;
    final summary = heavy && host.overview;
    final reveal = !summary && (!compact || _expanded);
    final pin = host.onPinBlock;
    final titled = block.title.isNotEmpty && block.title != host.displayedTitle;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(
        Space.md,
        Space.md,
        Space.xs,
        Space.md,
      ),
      child: Row(
        children: [
          FabricBadge(icon, fill, ink),
          const SizedBox(width: Space.md),
          Expanded(
            child: titled
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        style: tt.labelSmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          letterSpacing: .4,
                        ),
                      ),
                      view.markdown(
                        block.title,
                        style: fabricTitleStyle(context),
                      ),
                    ],
                  )
                : Text(label, style: fabricTitleStyle(context)),
          ),
          if (!summary) ...[
            if (compact)
              IconButton(
                tooltip: l10n.fabricExpand,
                visualDensity: VisualDensity.compact,
                color: cs.onSurfaceVariant,
                icon: AnimatedRotation(
                  turns: _expanded ? .5 : 0,
                  duration: Motion.durationOf(context, Motion.medium2),
                  curve: Motion.emphasized,
                  child: const Icon(Icons.expand_more_rounded),
                ),
                onPressed: () => setState(() => _expanded = !_expanded),
              ),
            // Pinning is the reason to keep a block, so it stays in view.
            // Viewing the source is occasional and waits in the menu.
            if (pin != null && block.closed)
              IconButton(
                tooltip: l10n.fabricPin,
                visualDensity: VisualDensity.compact,
                color: cs.onSurfaceVariant,
                icon: const Icon(Icons.push_pin_rounded, size: 20),
                onPressed: () => pin(block, view.state),
              ),
            MenuAnchor(
              menuChildren: [
                MenuItemButton(
                  leadingIcon: const Icon(Icons.code_rounded),
                  trailingIcon: _raw ? const Icon(Icons.check_rounded) : null,
                  onPressed: () => setState(() => _raw = !_raw),
                  child: Text(l10n.fabricSource),
                ),
              ],
              builder: (context, menu, _) => IconButton(
                tooltip: l10n.commonMore,
                visualDensity: VisualDensity.compact,
                color: cs.onSurfaceVariant,
                onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                icon: const Icon(Icons.more_horiz_rounded),
              ),
            ),
          ],
        ],
      ),
    );
    final Widget body;
    if (_raw) {
      body = FabricRaw(block.source);
    } else if (block.fields.isEmpty) {
      body = const SizedBox(width: double.infinity);
    } else {
      body = switch (kind) {
        'steps' => fabricSteps(context, view),
        'cards' => FabricCards(view),
        'flow' => FabricFlow(view),
        'formula' || 'plot' => FabricFormula(view),
        'check' => fabricCheck(context, view),
        'compare' => fabricCompare(context, view),
        _ => Text(block.body),
      };
    }
    return DecoratedBox(
      decoration: fabricSurface(context),
      child: Material(
        type: MaterialType.transparency,
        shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.lg)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            if (!block.closed)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.md,
                  0,
                  Space.md,
                  Space.sm,
                ),
                child: LinearProgressIndicator(
                  minHeight: Space.xs,
                  borderRadius: Corners.all(Corners.full),
                ),
              ),
            FabricReveal(
              open: reveal,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  Space.md,
                  0,
                  Space.md,
                  Space.md,
                ),
                child: body,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
