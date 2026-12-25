import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../l10n/l10n.dart';
import '../theme/tokens.dart';
import 'states.dart';

// Multi-select on list pages (docs/decisions/0121-list-multi-select.md):
// 选择 in the header or a long press starts it, rows show a mark and a tap
// picks, and a floating bar acts on what is picked.

/// What is picked on one list page, and whether picking is on.
class SelectionController extends ChangeNotifier {
  final _ids = <String>{};
  bool _active = false;

  bool get active => _active;
  int get count => _ids.length;
  Set<String> get ids => Set.unmodifiable(_ids);
  bool contains(String id) => _ids.contains(id);

  /// Turns picking on, picking [id] when given.
  void start([String? id]) {
    _active = true;
    if (id != null) _ids.add(id);
    notifyListeners();
  }

  void toggle(String id) {
    _active = true;
    if (!_ids.remove(id)) _ids.add(id);
    notifyListeners();
  }

  /// Picks all of [ids], or none when they are all picked already.
  void toggleAll(Iterable<String> ids) {
    final all = ids.toSet();
    if (all.isNotEmpty && _ids.containsAll(all)) {
      _ids.removeAll(all);
    } else {
      _ids.addAll(all);
    }
    notifyListeners();
  }

  /// Forgets picks whose rows are gone.
  void retain(Iterable<String> present) {
    final keep = present.toSet();
    if (_ids.every(keep.contains)) return;
    _ids.retainWhere(keep.contains);
    notifyListeners();
  }

  void end() {
    if (!_active && _ids.isEmpty) return;
    _active = false;
    _ids.clear();
    notifyListeners();
  }
}

/// Gives rows deep in a list the page's [SelectionController].
class SelectionScope extends InheritedNotifier<SelectionController> {
  const SelectionScope({
    super.key,
    required SelectionController controller,
    required super.child,
  }) : super(notifier: controller);

  static SelectionController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SelectionScope>()?.notifier;
}

/// One action of a [SelectionBar]; a null [onPressed] keeps it visible but
/// disabled because none of the picked rows allows it.
class SelectionAction {
  const SelectionAction({
    required this.icon,
    required this.label,
    this.onPressed,
    this.destructive = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool destructive;
}

/// 选择 in a page header.
class SelectionStartButton extends StatelessWidget {
  const SelectionStartButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onPressed,
    icon: const Icon(Icons.checklist_rounded, size: 18),
    label: Text(l10n.selectionStart),
  );
}

/// The mark that replaces a row's leading icon while picking.
class SelectionMark extends StatelessWidget {
  const SelectionMark({super.key, required this.selected, this.size = 44});
  final bool selected;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: Motion.durationOf(context, Motion.short4),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: selected ? cs.primary : Colors.transparent,
        borderRadius: BorderRadius.circular(
          selected ? Corners.md : Corners.full,
        ),
        border: selected ? null : Border.all(color: cs.outline, width: 2),
      ),
      child: selected ? Icon(Icons.check_rounded, color: cs.onPrimary) : null,
    );
  }
}

/// Floating toolbar for the picked rows (M3 Expressive floating toolbar).
/// Labels show when there is room; Escape leaves picking.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.count,
    required this.allSelected,
    required this.onClose,
    required this.onToggleAll,
    required this.actions,
  });
  final int count;
  final bool allSelected;
  final VoidCallback onClose, onToggleAll;
  final List<SelectionAction> actions;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): onClose},
      child: Focus(
        autofocus: true,
        child: Material(
          color: cs.secondaryContainer,
          elevation: 3,
          shadowColor: cs.shadow,
          surfaceTintColor: Colors.transparent,
          shape: const StadiumBorder(),
          child: Padding(
            padding: const EdgeInsets.all(Space.xs),
            child: LayoutBuilder(
              builder: (context, box) {
                final labels = box.maxWidth >= 640;
                Widget act(SelectionAction a) {
                  final fg = a.destructive ? cs.error : cs.onSecondaryContainer;
                  return labels
                      ? TextButton.icon(
                          onPressed: a.onPressed,
                          style: TextButton.styleFrom(foregroundColor: fg),
                          icon: Icon(a.icon, size: 20),
                          label: Text(a.label),
                        )
                      : IconButton(
                          tooltip: a.label,
                          onPressed: a.onPressed,
                          color: fg,
                          icon: Icon(a.icon),
                        );
                }

                return Row(
                  children: [
                    IconButton(
                      tooltip: l10n.selectionExit,
                      onPressed: onClose,
                      color: cs.onSecondaryContainer,
                      icon: const Icon(Icons.close_rounded),
                    ),
                    const SizedBox(width: Space.xs),
                    Expanded(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          l10n.selectionCount(count),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: tt.titleSmall?.copyWith(
                            color: cs.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: allSelected
                          ? l10n.selectionNone
                          : l10n.commonSelectAll,
                      onPressed: onToggleAll,
                      color: cs.onSecondaryContainer,
                      icon: Icon(
                        allSelected
                            ? Icons.deselect_rounded
                            : Icons.select_all_rounded,
                      ),
                    ),
                    for (final a in actions) act(a),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Runs [action] on each id and reports how many succeeded; the first
/// failure's message is kept for the summary.
Future<({int ok, int failed, Object? error})> runForEach(
  Iterable<String> ids,
  Future<void> Function(String id) action,
) async {
  var ok = 0, failed = 0;
  Object? error;
  for (final id in ids) {
    try {
      await action(id);
      ok++;
    } catch (e) {
      failed++;
      error ??= e;
    }
  }
  return (ok: ok, failed: failed, error: error);
}

/// Asks before deleting [count] picked rows.
Future<bool> confirmBulkDelete(
  BuildContext context,
  int count,
  String body, {
  String? action,
}) async {
  final cs = Theme.of(context).colorScheme;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.delete_outline_rounded),
      title: Text(l10n.selectionDeleteTitle(count)),
      content: Text(body),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: cs.error,
            foregroundColor: cs.onError,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(action ?? l10n.commonDelete),
        ),
      ],
    ),
  );
  return ok == true;
}

/// One snack for a bulk action: how many it changed, and why any failed.
void showBulkResult(
  BuildContext context,
  String verb,
  ({int ok, int failed, Object? error}) r, {
  String? action,
  VoidCallback? onAction,
}) {
  if (!context.mounted) return;
  showToast(
    context,
    r.failed == 0
        ? l10n.selectionDone(verb, r.ok)
        : l10n.selectionPartial(verb, r.ok, r.failed, errorText(r.error!)),
    kind: r.failed == 0 ? ToastKind.success : ToastKind.warning,
    action: action,
    onAction: onAction,
  );
}
