import 'dart:math' as math;

/// A compiled, pure expression. Its only inputs are the named scalar bindings.
/// Invalid syntax is rejected at compile time. Non-real results are gaps.
class MathExpression {
  MathExpression._(this._root);
  final _Node _root;

  static MathExpression compile(
    String source, {
    Set<String> variables = const {},
  }) {
    if (source.length > 256) throw const FormatException('length');
    source = _normalizeExpression(source);
    if (source.length > 256) throw const FormatException('length');
    final parser = _Parser(source, variables);
    final root = parser.sum();
    if (parser.token.isNotEmpty) throw const FormatException('trailing token');
    return MathExpression._(root);
  }

  double? evaluate([Map<String, double> variables = const {}]) {
    final y = _root.value(variables);
    return y.isFinite ? y : null;
  }
}

String _normalizeExpression(String source) {
  var text = source.trim();
  if (text.startsWith(r'$$') && text.endsWith(r'$$') && text.length >= 4) {
    text = text.substring(2, text.length - 2).trim();
  } else if (text.startsWith(r'$') && text.endsWith(r'$') && text.length >= 2) {
    text = text.substring(1, text.length - 1).trim();
  }
  text = text
      .replaceAll('×', '*')
      .replaceAll('÷', '/')
      .replaceAll('π', 'pi')
      .replaceAllMapped(RegExp(r'[⁻⁺]?[⁰¹²³⁴⁵⁶⁷⁸⁹]+'), (match) {
        const superscripts = '⁰¹²³⁴⁵⁶⁷⁸⁹⁻⁺';
        const ascii = '0123456789-+';
        final exponent = match[0]!
            .split('')
            .map((c) => ascii[superscripts.indexOf(c)])
            .join();
        return '^($exponent)';
      })
      .replaceAll('**', '^');
  text = text.replaceFirst(RegExp(r'^\s*[a-zA-Z_]\w*\s*=\s*'), '');
  text = text.replaceAllMapped(
    RegExp(r'√\s*(\([^()]*\)|[a-zA-Z_]\w*|(?:\d+(?:\.\d*)?|\.\d+))'),
    (match) => 'sqrt(${match[1]})',
  );
  return text;
}

class _Node {
  _Node(this.depth, this._compute) {
    if (depth > 16) throw const FormatException('depth');
  }
  final int depth;
  final double Function(Map<String, double>) _compute;
  double value(Map<String, double> env) {
    final result = _compute(env);
    return result.isFinite ? result : double.nan;
  }
}

final _lexeme = RegExp(
  r'(?:\d+(?:\.\d*)?|\.\d+)(?:[Ee][+-]?\d+)?|[a-zA-Z_]\w*|[-+*/^(),]',
);
final _one = <String, double Function(double)>{
  'sin': math.sin,
  'cos': math.cos,
  'tan': math.tan,
  'asin': math.asin,
  'acos': math.acos,
  'atan': math.atan,
  'sinh': (x) => (math.exp(x) - math.exp(-x)) / 2,
  'cosh': (x) => (math.exp(x) + math.exp(-x)) / 2,
  'tanh': (x) => x > 20
      ? 1
      : x < -20
      ? -1
      : 1 - 2 / (math.exp(2 * x) + 1),
  'ln': math.log,
  'log': (x) => math.log(x) / math.ln10,
  'log10': (x) => math.log(x) / math.ln10,
  'exp': math.exp,
  'sqrt': math.sqrt,
  'abs': (x) => x.abs(),
  'floor': (x) => x.floorToDouble(),
  'ceil': (x) => x.ceilToDouble(),
};
final _two = <String, double Function(double, double)>{
  '+': (a, b) => a + b,
  '-': (a, b) => a - b,
  '*': (a, b) => a * b,
  '/': (a, b) => b == 0 ? double.nan : a / b,
  '^': (a, b) => math.pow(a, b).toDouble(),
  'min': math.min,
  'max': math.max,
};

_Node _binary(String op, _Node left, _Node right) {
  final fn = _two[op]!;
  return _Node(1 + math.max(left.depth, right.depth), (env) {
    final a = left.value(env), b = right.value(env);
    return a.isFinite && b.isFinite ? fn(a, b) : double.nan;
  });
}

class _Parser {
  _Parser(this.source, this.variables) {
    advance();
  }
  final String source;
  final Set<String> variables;
  int at = 0;
  String token = '';
  String advance() {
    final old = token;
    while (at < source.length && source[at].trim().isEmpty) {
      at++;
    }
    if (at == source.length) {
      token = '';
      return old;
    }
    final m = _lexeme.matchAsPrefix(source, at);
    if (m == null) throw const FormatException('symbol');
    token = m[0]!;
    at = m.end;
    return old;
  }

  void require(String expected) {
    if (advance() != expected) throw const FormatException('syntax');
  }

  _Node sum() {
    var node = product();
    while (token == '+' || token == '-') {
      node = _binary(advance(), node, product());
    }
    return node;
  }

  _Node product() {
    var node = unary();
    while (token == '*' || token == '/') {
      node = _binary(advance(), node, unary());
    }
    while (_startsImplicitProduct(token)) {
      node = _binary('*', node, unary());
    }
    return node;
  }

  bool _startsImplicitProduct(String value) =>
      value == '(' || RegExp(r'^[a-zA-Z_]\w*$').hasMatch(value);

  // Exponentiation binds tighter than negation and associates right.
  _Node unary() {
    if (token == '-' || token == '+') {
      final minus = advance() == '-';
      final n = unary();
      return _Node(n.depth + 1, (env) => minus ? -n.value(env) : n.value(env));
    }
    final n = atom();
    return token == '^' ? _binary(advance(), n, unary()) : n;
  }

  _Node atom() {
    final name = advance();
    if (name == '(') {
      final n = sum();
      require(')');
      return _Node(n.depth + 1, n.value);
    }
    final constant = switch (name) {
      'pi' => math.pi,
      'e' => math.e,
      _ => double.tryParse(name),
    };
    if (constant != null && constant.isFinite) return _Node(1, (_) => constant);
    if (variables.contains(name) &&
        RegExp(r'^[a-zA-Z_]\w*$').hasMatch(name) &&
        token != '(') {
      return _Node(1, (env) => env[name] ?? double.nan);
    }
    require('(');
    final a = sum();
    final fn = _one[name];
    if (fn != null) {
      require(')');
      return _Node(1 + a.depth, (env) {
        final v = a.value(env);
        return v.isFinite ? fn(v) : double.nan;
      });
    }
    require(',');
    final b = sum();
    if (name == 'min' || name == 'max') {
      require(')');
      return _binary(name, a, b);
    }
    if (name == 'pow') {
      require(')');
      return _binary('^', a, b);
    }
    if (name != 'clamp') throw const FormatException('function');
    require(',');
    final c = sum();
    require(')');
    return _Node(1 + math.max(a.depth, math.max(b.depth, c.depth)), (env) {
      final x = a.value(env), lo = b.value(env), hi = c.value(env);
      if (!x.isFinite || !lo.isFinite || !hi.isFinite || lo > hi) {
        return double.nan;
      }
      // double.clamp uses compareTo, which orders -0 before +0.
      return lo == hi ? lo : x.clamp(lo, hi);
    });
  }
}
