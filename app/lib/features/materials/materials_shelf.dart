part of 'materials_page.dart';

class _ShelfHeader extends StatelessWidget {
  const _ShelfHeader({required this.summary, this.actions});
  final String summary;
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.md),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.lg,
        runSpacing: Space.md,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.panelMaterials, style: context.pageTitleStyle),
              const SizedBox(height: Space.xs),
              Text(
                summary,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          ?actions,
        ],
      ),
    );
  }
}

class _ShelfActions extends StatelessWidget {
  const _ShelfActions({
    required this.onImport,
    required this.onCreate,
    required this.centered,
  });
  final VoidCallback? onImport, onCreate;

  /// Centers the buttons in the empty shelf's card.
  final bool centered;

  @override
  Widget build(BuildContext context) {
    const target = Size(48, 48);
    final padding = EdgeInsets.symmetric(
      horizontal: context.isCompact ? Space.md : Space.lg,
    );
    return Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.icon(
          style: FilledButton.styleFrom(minimumSize: target, padding: padding),
          onPressed: onImport,
          icon: const Icon(Icons.add),
          label: Text(l10n.spaceImport),
        ),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: target,
            padding: padding,
          ),
          onPressed: onCreate,
          child: Text(l10n.localCourseCreate),
        ),
        IconButton(
          key: const ValueKey('materials-index'),
          tooltip: l10n.spaceStorageIndex,
          style: IconButton.styleFrom(minimumSize: target),
          onPressed: () {
            final api = context.read<AppState>().api;
            showDialog<void>(
              context: context,
              builder: (_) => _LibraryIndex(api: api),
            );
          },
          icon: const Icon(Icons.inventory_2_outlined),
        ),
      ],
    );
  }
}

class _EmptyShelf extends StatelessWidget {
  const _EmptyShelf({required this.actions});
  final Widget actions;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ContentWidth(
      max: 640,
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Card.filled(
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.lg,
              vertical: Space.xxl,
            ),
            child: Column(
              children: [
                Icon(
                  Icons.library_books_outlined,
                  size: 48,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(height: Space.lg),
                Text(
                  l10n.coursesEmptyTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: Space.sm),
                Text(
                  l10n.coursesEmptyBody,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: Space.xl),
                actions,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Loose materials sit under the courses with their own heading and the
/// way into the full folder.
class _UnfiledHeader extends StatelessWidget {
  const _UnfiledHeader({required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.shelfUnfiled,
                style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
              Text(
                l10n.shelfUnfiledHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: Space.sm),
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: onOpen,
          icon: const Icon(Icons.folder_open_rounded),
          label: Text(l10n.shelfOpenFolder),
        ),
      ],
    );
  }
}

class _UnfiledList extends StatelessWidget {
  const _UnfiledList({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: ShapeDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(Corners.xl)),
    ),
    child: Padding(
      padding: const EdgeInsets.all(Space.xs),
      child: Column(children: children),
    ),
  );
}

class _UnfiledItem extends StatelessWidget {
  const _UnfiledItem({
    this.path,
    this.title,
    required this.kind,
    required this.meta,
    required this.onOpen,
    required this.onMove,
  });
  final String? path, title;
  final MaterialKind kind;
  final String meta;
  final VoidCallback onOpen;
  final VoidCallback? onMove;

  @override
  Widget build(BuildContext context) => MaterialEntryRow(
    kind: kind,
    title: title ?? materialDisplayName(path!),
    meta: meta,
    onTap: onOpen,
    trailing: [
      if (onMove == null)
        const Padding(
          padding: EdgeInsets.all(Space.md),
          child: Icon(Icons.chevron_right_rounded),
        )
      else
        TextButton.icon(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: onMove,
          icon: const Icon(Icons.drive_file_move_rounded, size: 18),
          label: Text(l10n.shelfMove),
        ),
    ],
  );
}
