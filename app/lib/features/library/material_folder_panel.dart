import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../theme/glass.dart';
import 'material_entry.dart';

/// The canvas folder floating beside a canvas: a glass sheet that says what
/// tapping does, since placing is what the canvas came here for.
class MaterialFolderPanel extends StatelessWidget {
  const MaterialFolderPanel({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: double.infinity,
      height: double.infinity,
      child: GlassSurface(
        depth: GlassDepth.panel,
        radius: Corners.xl,
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(Space.lg, Space.lg, Space.sm, Space.xs),
                child: Row(
                  children: [
                    const MaterialBadge(kind: MaterialKind.folder, size: 40),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(l10n.folderRoot, style: theme.textTheme.titleLarge),
                          Text(
                            l10n.folderCanvasHint,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: l10n.commonClose,
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Expanded(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class MaterialFolderSearch extends StatelessWidget {
  const MaterialFolderSearch({super.key, required this.controller, required this.onChanged});
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.md, 0, Space.md, Space.sm),
      child: TextField(
        key: const ValueKey('material-folder-search'),
        controller: controller,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: cs.surfaceContainerHigh,
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: controller.text.trim().isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.commonClear,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
          hintText: l10n.folderSearch,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Corners.full),
            borderSide: BorderSide.none,
          ),
        ),
        onChanged: onChanged,
      ),
    );
  }
}

class MaterialFolderSection extends StatelessWidget {
  const MaterialFolderSection(this.label, this.count, {super.key});
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.sm),
      sliver: SliverToBoxAdapter(
        child: Text(
          '$label · $count',
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
