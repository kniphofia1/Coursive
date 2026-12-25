import 'package:flutter/material.dart';
import 'package:val_latex_flutter/val_latex_flutter.dart';

import '../../../l10n/l10n.dart';
import '../../../theme/tokens.dart';
import '../fabric_context.dart';
import '../math_eval.dart';
import '../../charts.dart';
import '../fabric_chrome.dart';
import 'plot.dart';

class FabricMath extends StatelessWidget {
  const FabricMath(this.tex, {super.key, this.style});
  final String tex;
  final TextStyle? style;
  String get normalizedTex {
    var value = tex.trim();
    if (value.startsWith(r'$$') && value.endsWith(r'$$') && value.length >= 4) {
      value = value.substring(2, value.length - 2).trim();
    } else if (value.startsWith(r'$') && value.endsWith(r'$') && value.length >= 2) {
      value = value.substring(1, value.length - 1).trim();
    }
    return value;
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Math.tex(
      normalizedTex,
      parseOptions: const ParseOptions(strict: Strict.ignore, streaming: true),
      textStyle: style ?? Theme.of(context).textTheme.titleLarge,
      onError: (_, _) => Text(tex, style: style),
    ),
  );
}

final _parameter = RegExp(
  r'^(\S+)\s*\(\s*([-+.\deE]+?)\s*\.\.\s*([-+.\deE]+)\s*,\s*([-+.\deE]+)\s*\)\s*(.*)$',
);

class _Parameter {
  _Parameter(this.id, this.label, this.initial, this.low, this.high, this.step);
  final String id, label;
  final double initial, low, high, step;
  static _Parameter? parse(String key, String text) {
    final id = key.substring(6);
    if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,23}$').hasMatch(id) ||
        {'pi', 'e'}.contains(id)) {
      return null;
    }
    final match = _parameter.firstMatch(text);
    if (match == null) return null;
    final [initial, low, high, step] = [
      for (var i = 1; i <= 4; i++) double.tryParse(match[i]!) ?? double.nan,
    ];
    if (![initial, low, high, step, high - low].every((v) => v.isFinite) ||
        high <= low ||
        initial < low ||
        initial > high ||
        step <= 0 ||
        step > high - low ||
        (high - low) / step > 100000) {
      return null;
    }
    return _Parameter(id, match[5]!, initial, low, high, step);
  }
}

class FabricFormula extends StatefulWidget {
  const FabricFormula(this.view, {super.key});
  final FabricBinding view;
  @override
  State<FabricFormula> createState() => _FormulaState();
}

class _FormulaState extends State<FabricFormula> {
  final _params = <_Parameter>[];
  final _expressions = <MathExpression>[];
  final _sourcesOk = <String>[];
  final _invalid = <String>[];
  final _values = <String, double>{};
  int reset = 0;

  @override
  void initState() {
    super.initState();
    _compile();
  }

  @override
  void didUpdateWidget(FabricFormula oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view.block.source != oldWidget.view.block.source) {
      _compile();
    } else {
      _restore();
    }
  }

  // Parameter order is stable for a block hash. Uppercase identifiers fall
  // outside the v9 state key grammar, so they persist by position.
  String _stateKey(_Parameter p) =>
      p.id == p.id.toLowerCase() ? 'p_${p.id}' : 'var_${_params.indexOf(p)}';

  void _restore() {
    final state = widget.view.state;
    for (final p in _params) {
      final value = double.tryParse(state[_stateKey(p)] ?? '');
      _values[p.id] = value != null && value >= p.low && value <= p.high
          ? value
          : p.initial;
    }
  }

  void _compile() {
    _params.clear();
    _values.clear();
    _invalid.clear();
    _expressions.clear();
    _sourcesOk.clear();
    final b = widget.view.block;
    for (final (key, text) in b.fields) {
      if (!key.startsWith('param ')) continue;
      final p = _Parameter.parse(key, text);
      if (p == null ||
          b.kind == 'plot' && p.id == 'x' ||
          _params.any((v) => v.id == p.id)) {
        _invalid.add('$key: $text');
      } else {
        _params.add(p);
      }
    }
    _restore();
    final names = {..._values.keys, if (b.kind == 'plot') 'x'};
    for (final expr in b.values('expr')) {
      try {
        _expressions.add(MathExpression.compile(expr, variables: names));
        _sourcesOk.add(expr);
      } on FormatException {
        _invalid.add(expr);
      }
    }
  }

  void _change(_Parameter p, double v) {
    _values[p.id] = v;
    widget.view.set(_stateKey(p), v.toString());
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view, b = view.block;
    final plot = b.kind == 'plot';
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tex = b.value('tex');
    Widget pill(String text, {String? lead}) => Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.md,
        vertical: Space.xs + Space.xxs,
      ),
      decoration: ShapeDecoration(
        color: cs.secondaryContainer,
        shape: const StadiumBorder(),
      ),
      child: Text.rich(
        TextSpan(
          children: [
            if (lead != null)
              TextSpan(
                text: '$lead  ',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSecondaryContainer.withValues(alpha: .75),
                ),
              ),
            TextSpan(text: text),
          ],
        ),
        style: fabricFigures(
          theme.textTheme.titleMedium!.copyWith(
            color: cs.onSecondaryContainer,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
    final palette = fabricPlotPalette(cs);
    final visual = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tex.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Center(
              child: FabricMath(tex, style: theme.textTheme.headlineSmall),
            ),
          ),
        if (plot && _expressions.isNotEmpty) ...[
          FabricPlot(
            key: ValueKey(reset),
            expressions: _expressions,
            values: Map.of(_values),
            domain: b.value('x'),
            marks: b.values('mark').toList(),
          ),
          const SizedBox(height: Space.sm),
          ChartLegend(
            series: [
              for (final (i, e) in _sourcesOk.indexed)
                ChartSeries('y = $e', palette[i % palette.length]),
            ],
          ),
        ],
        if (!plot && _expressions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                for (final (i, expr) in _expressions.indexed)
                  if (tex.isEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: FabricMath(
                            _sourcesOk.elementAtOrNull(i) ?? '',
                            style: theme.textTheme.titleMedium,
                          ),
                        ),
                        const SizedBox(width: Space.sm),
                        pill('= ${formatScalar(expr.evaluate(_values))}'),
                      ],
                    )
                  else if (_expressions.length > 1)
                    pill(
                      formatScalar(expr.evaluate(_values)),
                      lead: _sourcesOk.elementAtOrNull(i),
                    )
                  else
                    pill('= ${formatScalar(expr.evaluate(_values))}'),
              ],
            ),
          ),
        for (final s in _invalid)
          Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline_rounded, size: 16, color: cs.error),
                const SizedBox(width: Space.xs),
                Expanded(
                  child: Text(
                    s,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
        for (final s in b.items)
          Padding(
            padding: const EdgeInsets.only(top: Space.sm),
            child: view.markdown(s, selectable: false),
          ),
      ],
    );
    final changed = _params.any((p) => _values[p.id] != p.initial);
    final controls = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final p in _params) ...[
          Row(
            children: [
              FabricMath(p.id, style: theme.textTheme.titleMedium),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Text(
                  p.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ),
              Container(
                constraints: const BoxConstraints(minWidth: 56),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.sm,
                  vertical: Space.xxs,
                ),
                decoration: ShapeDecoration(
                  color: cs.onSurface.withValues(alpha: .06),
                  shape: const StadiumBorder(),
                ),
                child: Text(
                  formatScalar(_values[p.id]),
                  style: fabricFigures(
                    theme.textTheme.labelLarge!.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
            ),
            child: Slider(
              padding: const EdgeInsets.symmetric(vertical: Space.md),
              min: p.low,
              max: p.high,
              value: _values[p.id]!,
              onChanged: (v) => _change(
                p,
                (p.low + ((v - p.low) / p.step).round() * p.step).clamp(
                  p.low,
                  p.high,
                ),
              ),
            ),
          ),
        ],
        if (_params.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: changed
                  ? () {
                      for (final p in _params) {
                        _change(p, p.initial);
                      }
                      setState(() => reset++);
                    }
                  : null,
              icon: const Icon(Icons.restart_alt_rounded, size: 18),
              label: Text(l10n.fabricReset),
            ),
          ),
        if (b.value('note').isNotEmpty)
          view.markdown(b.value('note'), selectable: false),
      ],
    );
    return LayoutBuilder(
      builder: (_, size) {
        if (view.host.surface == UiFabricSurface.reader &&
            size.maxWidth >= 600 &&
            _params.isNotEmpty) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(flex: 3, child: visual),
              const SizedBox(width: Space.xl),
              Expanded(flex: 2, child: controls),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            visual,
            if (_params.isNotEmpty || b.value('note').isNotEmpty)
              const SizedBox(height: Space.md),
            controls,
          ],
        );
      },
    );
  }
}
