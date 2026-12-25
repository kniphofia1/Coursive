import 'package:flutter_test/flutter_test.dart';
import 'package:coursive/widgets/ui_fabric/math_eval.dart';

void main() {
  test('precedence, pure functions and repeated evaluation', () {
    for (final e in {
      '2+3*4': 14,
      '-2^2': -4,
      '2^-3': .125,
      '2^3^2': 512,
      '2*(3-1)/4': 1,
      'sin(pi/2)': 1,
      'cos(0)': 1,
      'tan(0)': 0,
      'acos(1)': 0,
      'asin(0)': 0,
      'atan(0)': 0,
      'sinh(0)': 0,
      'cosh(0)': 1,
      'tanh(40)': 1,
      'exp(0)': 1,
      'ln(e)': 1,
      'log(100)': 2,
      'sqrt(9)': 3,
      'abs(-2)': 2,
      'floor(-1.2)': -2,
      'ceil(.2)': 1,
      'min(2,3)': 2,
      'max(2,3)': 3,
      'clamp(5,-2,3)': 3,
      '2x+1': 9,
      '2(x+1)': 10,
      'x**2': 16,
      'x¹': 4,
      'x⁻¹': .25,
      '10⁻³': .001,
      '2¹⁰': 1024,
      '2⁺³': 8,
      '(-2)⁻²': .25,
      'x²': 16,
      'π': 3.141592653589793,
      '2×3': 6,
      '√x': 2,
      'pow(x,2)': 16,
      'log10(100)': 2,
      'y=x²': 16,
    }.entries) {
      final variables = e.key.contains('x') ? {'x'} : const <String>{};
      final values = e.key.contains('x') ? {'x': 4.0} : const <String, double>{};
      expect(
        MathExpression.compile(e.key, variables: variables).evaluate(values),
        closeTo(e.value, 1e-9),
        reason: e.key,
      );
    }
    final expr = MathExpression.compile('a*x^2', variables: {'a', 'x'});
    expect(expr.evaluate({'a': 2, 'x': 4}), 32);
    expect(expr.evaluate({'a': 3, 'x': 4}), 48);
    expect(expr.evaluate(), isNull);
  });
  test('reject code, unbound names, bad arity, depth and size', () {
    for (final text in [
      '',
      '1+',
      'oops',
      'eval(2)',
      'sin(1,2)',
      'a.b',
      '2 3',
      '2e9999',
      '1;2',
      '(',
      ')',
      '${'(' * 16}1${')' * 16}',
      '-' * 16 + '1',
      '1+' * 16 + '1',
      ' ' * 256 + '1',
    ]) {
      expect(
        () => MathExpression.compile(text),
        throwsFormatException,
        reason: text,
      );
    }
  });
  test('non-finite intermediates remain gaps', () {
    for (final text in [
      '0/0',
      '1/0',
      'sqrt(-1)',
      'exp(9999)',
      'ln(-1)',
      '(1/0)^0',
      'clamp(1,3,2)',
      'floor(1/0)',
    ]) {
      expect(MathExpression.compile(text).evaluate(), isNull, reason: text);
    }
  });
}
