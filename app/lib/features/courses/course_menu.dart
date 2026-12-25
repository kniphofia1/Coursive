import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../assistant/tasks_page.dart';

Future<void> showCourseMenu(BuildContext context, Course c, Offset pos) async {
  final app = context.read<AppState>();
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final v = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      pos & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: [
      PopupMenuItem(
        value: 'pin',
        child: ListTile(
          leading: Icon(
            c.pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded,
          ),
          title: Text(c.pinned ? l10n.coursesUnpin : l10n.coursesPin),
        ),
      ),
      PopupMenuItem(
        value: 'rename',
        child: ListTile(
          leading: Icon(Icons.edit_outlined),
          title: Text(l10n.commonRename),
        ),
      ),
      PopupMenuItem(
        value: 'color',
        child: ListTile(
          leading: Icon(Icons.palette_outlined),
          title: Text(l10n.coursesColor),
        ),
      ),
      PopupMenuItem(
        value: 'hide',
        child: ListTile(
          leading: Icon(
            c.hidden
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
          ),
          title: Text(c.hidden ? l10n.coursesUnhide : l10n.commonHide),
        ),
      ),
      PopupMenuItem(
        value: 'automation',
        child: ListTile(
          leading: const Icon(Icons.schedule),
          title: Text(l10n.spaceAutomation),
        ),
      ),
    ],
  );
  if (!context.mounted || v == null) return;
  switch (v) {
    case 'pin':
      await app.patchCourse(c.id, {'pinned': !c.pinned});
    case 'hide':
      await app.patchCourse(c.id, {'hidden': !c.hidden});
    case 'rename':
      final name = await _renameDialog(context, c);
      if (name != null) await app.patchCourse(c.id, {'alias': name});
    case 'color':
      final color = await _colorDialog(context, c);
      if (color != null) await app.patchCourse(c.id, {'color': color});
    case 'automation':
      await showTaskEditor(
        context,
        api: app.api.call,
        template: {
          'name': '${c.title} · ${l10n.spaceAutomation}',
          'prompt': '${c.title} ',
        },
      );
  }
}

Future<String?> _renameDialog(BuildContext context, Course c) {
  var name = c.alias;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      icon: const Icon(Icons.edit_outlined),
      title: Text(l10n.coursesRenameTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.coursesOriginalName(c.rawTitle),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: Space.md),
          TextFormField(
            initialValue: c.alias,
            onChanged: (value) => name = value,
            autofocus: true,
            decoration: InputDecoration(
              labelText: l10n.coursesDisplayName,
              helperText: l10n.coursesDisplayNameHelper,
            ),
            onFieldSubmitted: (v) => Navigator.pop(context, v.trim()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, name.trim()),
          child: Text(l10n.commonSave),
        ),
      ],
    ),
  );
}

Future<String?> _colorDialog(BuildContext context, Course c) {
  String hex(Color col) =>
      '#${(col.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.coursesColor),
      content: Wrap(
        spacing: Space.md,
        runSpacing: Space.md,
        children: [
          _Swatch(
            color: null,
            selected: c.color.isEmpty,
            onTap: () => Navigator.pop(context, ''),
          ),
          for (final (_, col) in kSeedPalette)
            _Swatch(
              color: col,
              selected: c.color.toUpperCase() == hex(col),
              onTap: () => Navigator.pop(context, hex(col)),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
      ],
    ),
  );
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.color,
    required this.selected,
    required this.onTap,
  });
  final Color? color;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: AnimatedContainer(
        duration: Motion.durationOf(context, Motion.short4),
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color ?? cs.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(selected ? Corners.md : 22),
          border: Border.all(
            color: selected ? cs.onSurface : Colors.transparent,
            width: 2,
          ),
        ),
        child: color == null
            ? Icon(
                Icons.auto_awesome_outlined,
                size: 18,
                color: cs.onSurfaceVariant,
              )
            : (selected
                  ? const Icon(Icons.check_rounded, color: Colors.white)
                  : null),
      ),
    );
  }
}
