import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/coursive_markdown.dart' show RefChip;
import '../../widgets/timestamp_links.dart';
import '../../widgets/ui_fabric/components/cards.dart';
import '../../widgets/ui_fabric/components/formula.dart';
import '../../widgets/ui_fabric/components/plot.dart';

/// A versioned, host-owned renderer for plugin data trees. Plugins submit
/// JSON; the host maps the whitelisted node types to native widgets and never
/// evaluates plugin expressions or Dart code.
class DeclarativeRenderer extends StatefulWidget {
  const DeclarativeRenderer({
    super.key,
    required this.document,
    this.state = const {},
    this.onAction,
    this.fallback,
    this.maxDepth = 24,
    this.maxNodes = 2000,
    this.maxText = 20000,
  });

  final Map<String, dynamic> document;
  final Widget? fallback;
  final Map<String, dynamic> state;
  final void Function(String action, Map<String, dynamic> args)? onAction;
  final int maxDepth, maxNodes, maxText;

  @override
  State<DeclarativeRenderer> createState() => _DeclarativeRendererState();
}

class _DeclarativeRendererState extends State<DeclarativeRenderer> {
  final _values = <String, dynamic>{};
  final _controllers = <String, TextEditingController>{};

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    try {
      final version = widget.document['schemaVersion'];
      if (version != null && version != 1) {
        throw const DeclarativeError('unsupported schemaVersion');
      }
      final body = widget.document['body'];
      if (body is! Map) throw const DeclarativeError('missing body');
      final count = _countNodes(body);
      if (count > widget.maxNodes) {
        throw DeclarativeError('too many nodes: $count');
      }
      final renderer = _NodeRenderer(
        state: {...widget.state, ..._values},
        maxDepth: widget.maxDepth,
        maxText: widget.maxText,
        onAction: widget.onAction,
        controllers: _controllers,
        values: _values,
        onChanged: () => setState(() {}),
      );
      final child = renderer.build(context, body.cast<String, dynamic>(), 0);
      final keys = widget.document['shortcuts'];
      if (keys is! Map) return child;
      // Only explicit, visible buttons participate. Never intercept a key
      // while typing, or on a different route.
      return Focus(
        autofocus: true,
        onKeyEvent: (focus, event) {
          final target = FocusManager.instance.primaryFocus?.context;
          if (event is! KeyDownEvent ||
              event.logicalKey.keyLabel.length != 1 ||
              HardwareKeyboard.instance.isControlPressed ||
              HardwareKeyboard.instance.isMetaPressed ||
              HardwareKeyboard.instance.isAltPressed ||
              ModalRoute.of(context)?.isCurrent != true ||
              target?.findAncestorWidgetOfExactType<EditableText>() != null) {
            return KeyEventResult.ignored;
          }
          final label = event.logicalKey.keyLabel;
          if (!const {'1', '2', '3', '4', 'F'}.contains(label)) {
            return KeyEventResult.ignored;
          }
          final handler = renderer.buttons[keys[label]];
          if (handler == null) return KeyEventResult.ignored;
          handler();
          return KeyEventResult.handled;
        },
        child: child,
      );
    } on DeclarativeError catch (e) {
      return widget.fallback ?? DeclarativeErrorView(message: e.message);
    } catch (_) {
      return widget.fallback ??
          const DeclarativeErrorView(message: 'invalid document');
    }
  }

  int _countNodes(Object? node, [int depth = 0]) {
    if (depth > widget.maxDepth) throw DeclarativeError('document is too deep');
    if (node is List) {
      var n = 0;
      for (final x in node) {
        n += _countNodes(x, depth + 1);
      }
      return n;
    }
    if (node is Map) {
      var n = 1;
      for (final key in const ['children', 'items', 'tabs']) {
        n += _countNodes(node[key], depth + 1);
      }
      return n;
    }
    return 0;
  }
}

class DeclarativeError implements Exception {
  const DeclarativeError(this.message);
  final String message;
}

class DeclarativeErrorView extends StatelessWidget {
  const DeclarativeErrorView({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(Space.lg),
      decoration: BoxDecoration(
        color: cs.errorContainer,
        borderRadius: BorderRadius.circular(Corners.lg),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: cs.onErrorContainer),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(
              l10n.pluginViewUnsupported,
              style: TextStyle(color: cs.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _NodeRenderer {
  _NodeRenderer({
    required this.state,
    required this.maxDepth,
    required this.maxText,
    required this.onAction,
    required this.controllers,
    required this.values,
    required this.onChanged,
  });

  final Map<String, dynamic> state;
  final buttons = <String, VoidCallback>{};
  final int maxDepth, maxText;
  final void Function(String action, Map<String, dynamic> args)? onAction;
  final Map<String, TextEditingController> controllers;
  final Map<String, dynamic> values;
  final VoidCallback onChanged;

  Widget build(BuildContext context, Map<String, dynamic> node, int depth) {
    if (depth > maxDepth) throw const DeclarativeError('document is too deep');
    final type = '${node['type'] ?? ''}';
    final children = _children(node);
    switch (type) {
      case 'column':
        return Column(
          crossAxisAlignment: _cross(node['align']),
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final child in children) build(context, child, depth + 1),
          ],
        );
      case 'row':
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final child in children)
              Flexible(child: build(context, child, depth + 1)),
          ],
        );
      case 'card':
        final face = _display(node['flipKey']);
        final card = Card(
          key: face.isEmpty ? null : ValueKey(face),
          margin: const EdgeInsets.symmetric(vertical: Space.xs),
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: children.isEmpty
                ? const SizedBox.shrink()
                : build(context, children.first, depth + 1),
          ),
        );
        return face.isEmpty ? card : FabricFlip(child: card);
      case 'text':
        return _text(context, node);
      case 'button':
        return _button(context, node);
      case 'input':
        return _input(context, node);
      case 'list':
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final child in children) build(context, child, depth + 1),
          ],
        );
      case 'table':
        return _table(context, node, depth);
      case 'timeline':
        return _timeline(context, node, depth);
      case 'tabs':
        return _tabs(context, node, depth);
      case 'spacer':
        return const SizedBox(height: Space.md);
      case 'divider':
        return const Divider();
      case 'chart':
        final source =
            node['values'] ?? node['data'] ?? node['points'] ?? node['items'];
        // Check the series length before resolving any of its samples.
        final raw = source is List ? source : _binding(source);
        if (raw is! List || raw.isEmpty || raw.length > 240) {
          throw const DeclarativeError('invalid chart size');
        }
        final samples = <double>[];
        for (final item in raw) {
          final sample = _binding(item);
          final value = sample is Map
              ? _binding(sample['value'] ?? sample['y'])
              : sample;
          if (value is! num || !value.isFinite) {
            throw const DeclarativeError('invalid sample');
          }
          samples.add(value.toDouble());
        }
        return FabricSeries(samples);
      case 'math':
        return FabricMath(
          _bounded(
            node['tex'] ?? node['latex'] ?? node['text'] ?? node['value'],
          ),
        );
      case 'mediaRef':
      case 'sourceRef':
        final label = _bounded(
          node['label'] ??
              node['text'] ??
              node['time'] ??
              node['title'] ??
              node['ref'] ??
              node['id'],
        );
        final press = node['onPress'];
        final spec = press is Map ? press : const {};
        final action = _bounded(node['action'] ?? spec['action']);
        final args = _resolve(node['args'] ?? spec['args']);
        void open() {
          if (action.isEmpty) return;
          onAction?.call(
            action,
            args is Map ? args.cast<String, dynamic>() : const {},
          );
        }
        return type == 'mediaRef'
            ? TimestampChip(label: label, onTap: open)
            : RefChip(
                icon: Icons.menu_book_outlined,
                label: label,
                onTap: open,
              );
      case 'canvasGraph':
        return _unsupported(context, type);
      default:
        return _unsupported(context, type.isEmpty ? 'unknown' : type);
    }
  }

  List<Map<String, dynamic>> _children(Map<String, dynamic> node) {
    final raw = node['children'] ?? node['items'];
    if (raw is! List) return const [];
    return [
      for (final child in raw)
        if (child is Map) child.cast<String, dynamic>(),
    ];
  }

  Widget _text(BuildContext context, Map<String, dynamic> node) {
    final value = _display(node['text'] ?? node['ref'] ?? '');
    if (value.length > maxText) {
      throw DeclarativeError('text is too long: ${value.length}');
    }
    final tt = Theme.of(context).textTheme;
    final style = switch ('${node['variant'] ?? 'body'}') {
      'title' => tt.titleLarge,
      'subtitle' => tt.titleSmall,
      'label' => tt.labelLarge,
      _ => tt.bodyMedium,
    };
    return Text(value, style: style, textAlign: _align(node['align']));
  }

  Widget _button(BuildContext context, Map<String, dynamic> node) {
    final label = _display(node['text'] ?? '');
    final action = '${node['action'] ?? node['onPress']?['action'] ?? ''}';
    final rawArgs =
        node['args'] ?? node['onPress']?['args'] ?? const <String, dynamic>{};
    void press() {
      if (action.isEmpty) return;
      final args = _resolve(rawArgs);
      onAction?.call(
        action,
        args is Map ? args.cast<String, dynamic>() : const {},
      );
    }

    if (node['shortcutId'] case final String id) buttons[id] = press;
    final child = Text(label);
    final style = '${node['variant'] ?? 'filled'}';
    return switch (style) {
      'tonal' => FilledButton.tonal(onPressed: press, child: child),
      'text' => TextButton(onPressed: press, child: child),
      _ => FilledButton(onPressed: press, child: child),
    };
  }

  Widget _input(BuildContext context, Map<String, dynamic> node) {
    final id = '${node['id'] ?? node['ref'] ?? 'input'}';
    final controller = controllers.putIfAbsent(
      id,
      () => TextEditingController(text: _display(node['value'] ?? '')),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: TextField(
        controller: controller,
        decoration: InputDecoration(
          labelText: _display(node['label'] ?? ''),
          hintText: _display(node['hint'] ?? ''),
        ),
        onChanged: (value) {
          values[id] = value;
          onChanged();
        },
      ),
    );
  }

  Widget _table(BuildContext context, Map<String, dynamic> node, int depth) {
    final columns = [
      for (final c in (node['columns'] as List?) ?? const []) _display(c),
    ];
    final rows = (node['rows'] as List?) ?? const [];
    if (columns.isEmpty || rows.isEmpty) return const SizedBox.shrink();
    return Table(
      border: TableBorder.all(
        color: Theme.of(context).colorScheme.outlineVariant,
      ),
      children: [
        TableRow(
          children: [
            for (final c in columns)
              Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: Text(c, style: Theme.of(context).textTheme.labelLarge),
              ),
          ],
        ),
        for (final row in rows)
          if (row is List)
            TableRow(
              children: [
                for (final cell in row)
                  Padding(
                    padding: const EdgeInsets.all(Space.sm),
                    child: Text(_display(cell)),
                  ),
              ],
            ),
      ],
    );
  }

  Widget _timeline(BuildContext context, Map<String, dynamic> node, int depth) {
    final items = (node['items'] as List?) ?? const [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final item in items)
          if (item is Map)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.xs),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 56,
                    child: Text(
                      _display(item['time'] ?? ''),
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                  Expanded(child: Text(_display(item['text'] ?? ''))),
                ],
              ),
            ),
      ],
    );
  }

  Widget _tabs(BuildContext context, Map<String, dynamic> node, int depth) {
    final tabs = (node['tabs'] as List?) ?? const [];
    if (tabs.isEmpty) return const SizedBox.shrink();
    final labels = [
      for (final tab in tabs)
        if (tab is Map) _display(tab['label'] ?? ''),
    ];
    final views = [
      for (final tab in tabs)
        if (tab is Map) tab,
    ];
    return DefaultTabController(
      length: tabs.length,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TabBar(tabs: [for (final label in labels) Tab(text: label)]),
          SizedBox(
            height: 240,
            child: TabBarView(
              children: [
                for (final tab in views)
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final child
                            in ((tab['children'] as List?) ?? const []))
                          if (child is Map)
                            build(
                              context,
                              child.cast<String, dynamic>(),
                              depth + 1,
                            ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _bounded(Object? raw) {
    final value = _display(raw);
    if (value.length > maxText) {
      throw const DeclarativeError('text is too long');
    }
    return value;
  }

  Widget _unsupported(BuildContext context, String type) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Space.xs),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(Corners.md),
      ),
      child: Row(
        children: [
          Icon(Icons.widgets_outlined, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(
              l10n.pluginViewUnknown(type),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  CrossAxisAlignment _cross(Object? value) => switch ('$value') {
    'start' => CrossAxisAlignment.start,
    'end' => CrossAxisAlignment.end,
    _ => CrossAxisAlignment.stretch,
  };

  TextAlign _align(Object? value) => switch ('$value') {
    'center' => TextAlign.center,
    'end' => TextAlign.end,
    _ => TextAlign.start,
  };

  /// A bound value as display text; a missing binding is empty, not "null".
  String _display(Object? value) => '${_resolve(value) ?? ''}';

  Object? _binding(Object? value) {
    if (value is Map && value['ref'] is String) {
      return _readPath('${value['ref']}');
    }
    if (value is String) {
      final match = RegExp(r'^\$\{([^}]+)\}$').firstMatch(value);
      if (match != null) return _readPath(match.group(1)!);
      return value;
    }
    return value;
  }

  Object? _resolve(Object? value) {
    if (value is String || value is Map && value['ref'] is String) {
      return _binding(value);
    }
    if (value is List) return [for (final x in value) _resolve(x)];
    if (value is Map) {
      return {for (final e in value.entries) '${e.key}': _resolve(e.value)};
    }
    return value;
  }

  Object? _readPath(String path) {
    Object? current = state;
    for (final part in path.split('.')) {
      if (current is Map) {
        current = current[part];
      } else if (current is List) {
        final index = int.tryParse(part);
        current = index != null && index >= 0 && index < current.length
            ? current[index]
            : null;
      } else {
        return null;
      }
    }
    return current;
  }
}
