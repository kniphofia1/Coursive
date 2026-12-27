import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';
import '../core/study_reference.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';

class MarkdownLink {
  const MarkdownLink(this.label, this.url);
  final String label, url;
  String get source =>
      '[${label.replaceAll(RegExp(r'[\[\]\r\n\\]'), ' ')}](${url.replaceAll('(', '%28').replaceAll(')', '%29')})';
  static MarkdownLink? clipboard(String? text) {
    final raw = text?.trim() ?? '';
    final match = RegExp(r'^\[([^\]\n]+)\]\(([^)\s]+)\)$').firstMatch(raw);
    final url = match?[2] ?? raw;
    final ref = CoursiveRef.parse(url);
    if (ref == null) return null;
    return MarkdownLink(match?[1] ?? (ref is CanvasRef ? ref.cardId : l10n.mdReference), url);
  }
}

enum MarkdownOp { bold, italic, code, highlight, strike, link, h1, h2, h3, indent, outdent, newline, paste, undo, redo }

int _heading(TextEditingValue value) {
  if (!value.selection.isValid) return 0;
  final start = value.selection.textBefore(value.text).lastIndexOf('\n') + 1;
  return RegExp(r'(#{1,6}) ').matchAsPrefix(value.text, start)?[1]?.length ?? 0;
}

// Match a complete pair on the caret's own line. A single '*' must not
// accidentally light up (or strip half of) a '**' pair.
final _pairs = {
  MarkdownOp.bold: RegExp(r'\*\*(.+?)\*\*'),
  MarkdownOp.italic: RegExp(r'(?<!\*)\*(?!\*)(.+?)(?<!\*)\*(?!\*)'),
  MarkdownOp.highlight: RegExp(r'==(.+?)=='),
  MarkdownOp.strike: RegExp(r'~~(.+?)~~'),
  MarkdownOp.code: RegExp(r'`([^`]+)`'),
  MarkdownOp.link: RegExp(r'\[([^\]]+)\]\([^)]+\)'),
};

bool _activeFormat(TextEditingValue value, MarkdownOp op) {
  final s = value.selection;
  if (!s.isValid) return false;
  final raw = value.text;
  final start = s.textBefore(raw).lastIndexOf('\n') + 1;
  final end = raw.indexOf('\n', s.start);
  final line = raw.substring(start, end < 0 ? raw.length : end);
  bool within(RegExpMatch match) => start + match.start < s.start && start + match.end > s.end;
  if (op != MarkdownOp.code && _pairs[MarkdownOp.code]!.allMatches(line).any(within)) return false;
  if (op == MarkdownOp.italic && RegExp(r'\*\*\*(.+?)\*\*\*').allMatches(line).any(within)) return true;
  return _pairs[op]!.allMatches(line).any(within);
}

TextEditingValue? markdownEdit(TextEditingValue v, MarkdownOp op, {MarkdownLink? link}) {
  if (!v.composing.isCollapsed || !v.selection.isValid) return null;
  final s = v.selection, raw = v.text;
  final selected = s.textInside(raw);
  TextEditingValue replace(int start, int end, String str, int skip, int len) => TextEditingValue(
    text: raw.replaceRange(start, end, str),
    selection: TextSelection(baseOffset: start + skip, extentOffset: start + skip + len),
  );
  if (link != null) {
    final code = MarkdownLink(selected.isEmpty ? link.label : selected, link.url).source;
    return replace(s.start, s.end, code, code.length, 0);
  }
  const tags = {
    MarkdownOp.bold: '**',
    MarkdownOp.italic: '*',
    MarkdownOp.code: '`',
    MarkdownOp.highlight: '==',
    MarkdownOp.strike: '~~',
  };
  final tag = tags[op];
  if (tag != null) {
    final before = s.textBefore(raw), after = s.textAfter(raw);
    final insideBold =
        op == MarkdownOp.italic && before.endsWith('**') && after.startsWith('**') && !before.endsWith('***');
    if (!insideBold && before.endsWith(tag) && after.startsWith(tag)) {
      return replace(s.start - tag.length, s.end + tag.length, selected, 0, selected.length);
    }
    return replace(s.start, s.end, '$tag$selected$tag', tag.length, selected.length);
  }
  final start = s.textBefore(raw).lastIndexOf('\n') + 1;
  if (op == MarkdownOp.newline) {
    if (!s.isCollapsed) return null;
    final m = RegExp(r'^(\s*)(?:([-+*])|(\d{1,8})([.)]))[ \t]+(\[[ xX]\] )?(.*)$')
        .firstMatch(raw.substring(start, s.start));
    if (m == null) return null;
    if (m[6]!.trim().isEmpty) return replace(start, s.start, '', 0, 0);
    final bullet = m[2] ?? '${int.parse(m[3]!) + 1}${m[4]}';
    final next = '\n${m[1]}$bullet ${m[5] == null ? '' : '[ ] '}';
    return replace(s.start, s.end, next, next.length, 0);
  }
  if (![MarkdownOp.h1, MarkdownOp.h2, MarkdownOp.h3, MarkdownOp.indent, MarkdownOp.outdent].contains(op)) return null;
  final lines = raw.substring(start, s.end).split('\n');
  final result = lines.indexed
      .map((entry) {
        final (i, line) = entry;
        if (i > 0 && i == lines.length - 1 && line.isEmpty) return '';
        if (op == MarkdownOp.indent) return '  $line';
        if (op == MarkdownOp.outdent) return line.replaceFirst(RegExp(r'^( {1,2}|\t)'), '');
        return '${'#' * (op.index - MarkdownOp.h1.index + 1)} ${line.replaceFirst(RegExp(r'^#{1,6} '), '')}';
      })
      .join('\n');
  return replace(start, s.end, result, s.isCollapsed ? result.length : 0, s.isCollapsed ? 0 : result.length);
}

class MarkdownEditing extends StatefulWidget {
  const MarkdownEditing({
    super.key,
    required this.controller,
    required this.pick,
    required this.builder,
    this.changed,
    this.readOnly = false,
  });
  final TextEditingController controller;
  final Future<MarkdownLink?> Function() pick;
  final Widget Function(EditableTextContextMenuBuilder menu, ValueChanged<String> changed) builder;
  final VoidCallback? changed;
  final bool readOnly;
  @override
  State<MarkdownEditing> createState() => _MarkdownEditingState();
}

class _MarkdownEditingState extends State<MarkdownEditing> {
  TextEditingController get c => widget.controller;
  bool pending = false;
  final undo = <({TextEditingValue before, TextEditingValue after})>[];
  final redo = <({TextEditingValue before, TextEditingValue after})>[];
  void apply(TextEditingValue value) {
    if (value.text == c.text) return;
    undo.add((before: c.value, after: value));
    if (undo.length > 20) undo.removeAt(0);
    redo.clear();
    c.value = value;
    widget.changed?.call();
  }

  Future<void> run(MarkdownOp op, {int trigger = 0, MarkdownLink? dropped}) async {
    final value = c.value;
    if (widget.readOnly || pending || !value.composing.isCollapsed || !value.selection.isValid) return;
    if (op == MarkdownOp.redo || op == MarkdownOp.undo) {
      final back = op == MarkdownOp.undo;
      final item = (back ? undo : redo).removeLast();
      (back ? redo : undo).add(item);
      c.value = back ? item.before : item.after;
      widget.changed?.call();
      return;
    }
    if (op == MarkdownOp.link || op == MarkdownOp.paste) {
      pending = true;
      MarkdownLink? link;
      String? pasted;
      try {
        link =
            dropped ??
            (op == MarkdownOp.paste
                ? MarkdownLink.clipboard(pasted = (await Clipboard.getData(Clipboard.kTextPlain))?.text)
                : await widget.pick());
      } finally {
        pending = false;
      }
      if (!mounted || widget.readOnly || c.text != value.text || !c.value.composing.isCollapsed) return;
      if (link == null) {
        if (pasted != null && pasted.isNotEmpty) {
          apply(value.replaced(value.selection, pasted));
        }
        return;
      }
      final at = value.selection.start - trigger;
      final v = trigger == 0
          ? value
          : TextEditingValue(
              text: value.text.replaceRange(at, value.selection.start, ''),
              selection: TextSelection.collapsed(offset: at),
            );
      apply(markdownEdit(v, op, link: link)!);
    } else if (markdownEdit(value, op) case final next?) {
      apply(next);
    }
  }

  KeyEventResult key(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || widget.readOnly || !c.value.composing.isCollapsed) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final key = e.logicalKey;
    MarkdownOp? op;
    if (keys.isMetaPressed || keys.isControlPressed) {
      op = keys.isAltPressed
          ? {
              LogicalKeyboardKey.digit1: MarkdownOp.h1,
              LogicalKeyboardKey.digit2: MarkdownOp.h2,
              LogicalKeyboardKey.digit3: MarkdownOp.h3,
            }[key]
          : keys.isShiftPressed
          ? {
              LogicalKeyboardKey.keyH: MarkdownOp.highlight,
              LogicalKeyboardKey.keyS: MarkdownOp.strike,
              LogicalKeyboardKey.keyZ: MarkdownOp.redo,
            }[key]
          : {
              LogicalKeyboardKey.keyB: MarkdownOp.bold,
              LogicalKeyboardKey.keyI: MarkdownOp.italic,
              LogicalKeyboardKey.keyE: MarkdownOp.code,
              LogicalKeyboardKey.keyK: MarkdownOp.link,
              LogicalKeyboardKey.keyV: MarkdownOp.paste,
              LogicalKeyboardKey.keyZ: MarkdownOp.undo,
              LogicalKeyboardKey.keyY: MarkdownOp.redo,
            }[key];
      if (op == MarkdownOp.undo && (undo.isEmpty || undo.last.after.text != c.text)) return KeyEventResult.ignored;
      if (op == MarkdownOp.redo && (redo.isEmpty || redo.last.before.text != c.text)) return KeyEventResult.ignored;
    } else if (key == LogicalKeyboardKey.tab) {
      op = keys.isShiftPressed ? MarkdownOp.outdent : MarkdownOp.indent;
    } else if (key == LogicalKeyboardKey.enter &&
        !keys.isShiftPressed &&
        markdownEdit(c.value, MarkdownOp.newline) != null) {
      op = MarkdownOp.newline;
    }
    if (op == null) return KeyEventResult.ignored;
    run(op);
    return KeyEventResult.handled;
  }

  void changed(String value) {
    widget.changed?.call();
    if (!c.value.composing.isCollapsed || !c.selection.isValid || !c.selection.isCollapsed) return;
    final prefix = c.selection.textBefore(value);
    if (prefix.endsWith('[[') || prefix.endsWith('@')) run(MarkdownOp.link, trigger: prefix.endsWith('@') ? 1 : 2);
  }

  Widget menu(BuildContext context, EditableTextState state) {
    if (widget.readOnly || state.widget.readOnly) {
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: state.contextMenuAnchors,
        buttonItems: state.contextMenuButtonItems
            .where(
              (item) =>
                  item.type == ContextMenuButtonType.copy ||
                  item.type == ContextMenuButtonType.selectAll ||
                  item.type == ContextMenuButtonType.share,
            )
            .toList(),
      );
    }
    final apple = {TargetPlatform.iOS, TargetPlatform.macOS}.contains(Theme.of(context).platform);
    final modifier = apple ? '⌘' : 'Ctrl+';
    final shift = apple ? '⇧' : 'Shift+';
    final alt = apple ? '⌥' : 'Alt+';
    final cs = Theme.of(context).colorScheme;
    final touch = {TargetPlatform.android, TargetPlatform.iOS}.contains(Theme.of(context).platform);
    final side = touch ? 44.0 : 36.0;

    void perform(MarkdownOp op) {
      state.hideToolbar();
      run(op);
    }

    Widget button(MarkdownOp op, IconData icon, String label, String shortcut) {
      final selected = _activeFormat(c.value, op);
      return IconButton(
        key: ValueKey(op),
        tooltip: '$label  $modifier$shortcut',
        isSelected: selected,
        style: IconButton.styleFrom(
          padding: EdgeInsets.zero,
          fixedSize: Size.square(side),
          minimumSize: Size.square(side),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.sm)),
          backgroundColor: selected ? cs.secondaryContainer : null,
          foregroundColor: selected ? cs.onSecondaryContainer : cs.onSurface,
        ),
        icon: Icon(icon, size: 18),
        onPressed: () => perform(op),
      );
    }

    Future<void> headingMenu(BuildContext button) async {
      // Freeze the anchor before the transient selection overlay is rebuilt
      // by the new menu route. A live anchor can disappear mid-layout.
      final overlay = Navigator.of(button).overlay!.context.findRenderObject() as RenderBox;
      final box = button.findRenderObject() as RenderBox;
      const rowHeight = 44.0;
      const menuHeight = 3 * rowHeight + 2 * Space.sm;
      final top = box.localToGlobal(Offset.zero, ancestor: overlay);
      final above = top.dy > menuHeight + Space.xl && top.dy < state.contextMenuAnchors.primaryAnchor.dy;
      final offset = top.translate(0, above ? -menuHeight - Space.md : box.size.height + Space.md);
      final value = c.value;
      final action = await showMenu<MarkdownOp>(
        menuPadding: const EdgeInsets.symmetric(vertical: Space.sm),
        context: button,
        requestFocus: false,
        position: RelativeRect.fromRect(offset & Size.zero, Offset.zero & overlay.size),
        elevation: 0,
        color: cs.surfaceContainerHigh,
        shape: RoundedSuperellipseBorder(
          borderRadius: Corners.all(Corners.lg),
          side: BorderSide(color: cs.outlineVariant),
        ),
        items: [
          for (final (index, op) in [MarkdownOp.h1, MarkdownOp.h2, MarkdownOp.h3].indexed)
            PopupMenuItem(
              value: op,
              height: rowHeight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('${l10n.mdFormatHeading} ${index + 1}'),
                  const SizedBox(width: Space.lg),
                  Text('$modifier$alt${index + 1}', style: Theme.of(context).textTheme.labelSmall),
                ],
              ),
            ),
        ],
      );
      if (action != null && mounted && state.mounted && c.value == value) perform(action);
    }

    final level = _heading(c.value);
    final divider = SizedBox(
      height: Space.lg,
      child: VerticalDivider(width: Space.sm, color: cs.outlineVariant),
    );
    return MarkdownToolbar(
      anchors: state.contextMenuAnchors,
      actions: state.contextMenuButtonItems,
      tools: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            button(MarkdownOp.bold, Icons.format_bold, l10n.mdFormatBold, 'B'),
            button(MarkdownOp.italic, Icons.format_italic, l10n.mdFormatItalic, 'I'),
            button(MarkdownOp.strike, Icons.strikethrough_s, l10n.mdFormatStrike, '${shift}S'),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            divider,
            button(MarkdownOp.highlight, Icons.highlight, l10n.mdHighlight, '${shift}H'),
            button(MarkdownOp.code, Icons.code, l10n.mdFormatCode, 'E'),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            divider,
            Builder(
              builder: (button) => Tooltip(
                message: '${l10n.mdFormatHeading}  $modifier${alt}1–3',
                child: InkWell(
                  key: const ValueKey('md-heading'),
                  onTap: () => headingMenu(button),
                  borderRadius: Corners.all(Corners.sm),
                  child: Container(
                    height: side,
                    decoration: ShapeDecoration(
                      color: level == 0 ? Colors.transparent : cs.secondaryContainer,
                      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.sm)),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          level == 0 ? l10n.mdFormatHeading : 'H$level',
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(color: level == 0 ? cs.onSurface : cs.onSecondaryContainer),
                        ),
                        const Icon(Icons.arrow_drop_down_rounded, size: 16),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [divider, button(MarkdownOp.link, Icons.link, l10n.mdReference, 'K')],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onKeyEvent: key,
    child: DragTarget<MarkdownLink>(
      onWillAcceptWithDetails: (_) => !widget.readOnly && c.value.composing.isCollapsed,
      onAcceptWithDetails: (d) {
        final selected = c.selection;
        final prefix = selected.isValid && selected.isCollapsed ? selected.textBefore(c.text) : '';
        run(
          MarkdownOp.link,
          dropped: d.data,
          trigger: prefix.endsWith('[[')
              ? 2
              : prefix.endsWith('@')
              ? 1
              : 0,
        );
      },
      builder: (_, _, _) => widget.builder(menu, changed),
    ),
  );
}

/// Keep formatting controls together when Flutter moves excess selection
/// actions into the overflow menu. Reading and editing use the same surface.
class MarkdownToolbar extends StatelessWidget {
  const MarkdownToolbar({
    super.key,
    required this.anchors,
    required this.tools,
    this.actions = const [],
    this.extensions = const [],
  });
  final TextSelectionToolbarAnchors anchors;
  final List<Widget> tools, extensions;
  final List<ContextMenuButtonItem> actions;

  @override
  Widget build(BuildContext context) => TextSelectionToolbar(
    anchorAbove: anchors.primaryAnchor,
    anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
    toolbarBuilder: (_, child) => GlassSurface(
      radius: Corners.lg,
      depth: GlassDepth.float,
      padding: const EdgeInsets.all(Space.xs),
      child: child,
    ),
    children: [
      ...tools,
      for (final item in actions)
        TextButton(
          onPressed: item.onPressed,
          child: Text(
            AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ...extensions,
    ],
  );
}
