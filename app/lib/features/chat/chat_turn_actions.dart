import 'package:flutter/material.dart';

import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';

class ChatBranch {
  const ChatBranch({
    required this.versions,
    required this.index,
    required this.select,
    this.edit,
    this.retry,
    this.busy = false,
  });
  final List<String> versions;
  final int index;
  final ValueChanged<String> select;
  final VoidCallback? edit, retry;
  final bool busy;
}

class ChatTurnActions extends StatelessWidget {
  const ChatTurnActions({
    super.key,
    required this.versions,
    required this.index,
    required this.select,
    this.copy,
    this.trailing = const [],
    this.batch = const [],
    this.edit,
    this.retry,
    this.busy = false,
  });
  factory ChatTurnActions.branch(ChatBranch branch) => ChatTurnActions(
    versions: branch.versions,
    index: branch.index,
    select: branch.select,
    busy: branch.busy,
    edit: branch.edit,
    retry: branch.retry,
  );
  final List<String> versions;
  final int index;
  final ValueChanged<String> select;
  final VoidCallback? copy, edit, retry;
  final List<Widget> trailing;

  /// Consent controls for several changes at once. They wrap on their own
  /// line so a narrow panel never scrolls them out of view.
  final List<Widget> batch;
  final bool busy;
  @override
  Widget build(BuildContext context) {
    Widget action(IconData icon, String label, VoidCallback? fn) => IconButton(
      tooltip: label,
      visualDensity: VisualDensity.compact,
      iconSize: 17,
      onPressed: busy ? null : fn,
      icon: Icon(icon),
    );
    final row = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (copy != null)
            IconButton(
              tooltip: l10n.commonCopy,
              onPressed: copy,
              visualDensity: VisualDensity.compact,
              iconSize: 17,
              icon: const Icon(Icons.copy_rounded),
            ),
          if (edit != null) action(Icons.edit_outlined, l10n.chatEdit, edit),
          if (retry != null) action(Icons.refresh, l10n.commonRegenerate, retry),
          if (versions.length > 1 && index >= 0 && index < versions.length) ...[
            action(
              Icons.chevron_left,
              l10n.chatPrevious,
              index == 0 ? null : () => select(versions[index - 1]),
            ),
            Text('${index + 1}/${versions.length}'),
            action(
              Icons.chevron_right,
              l10n.chatNext,
              index + 1 >= versions.length ? null : () => select(versions[index + 1]),
            ),
          ],
          ...trailing,
        ],
      ),
    );
    if (batch.isEmpty) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Wrap(spacing: Space.xs, children: batch),
      ],
    );
  }
}
