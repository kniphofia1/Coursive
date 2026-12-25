// Run with dart tool/fabric_math_stress.dart. The repeating worker must be killable.
import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:coursive/widgets/ui_fabric/math_eval.dart';

void main(List<String> args) async {
  if (args.isEmpty) {
    for (final mode in ['timeout', 'cancel', 'restart']) {
      final kill = mode != 'restart';
      final child = await Process.start(Platform.resolvedExecutable, [
        Platform.script.toFilePath(),
        kill ? 'repeat' : 'once',
      ]);
      final logs = child.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .asBroadcastStream();
      final errors = child.stderr.transform(utf8.decoder).join();
      final ready = logs.first;
      final result = logs.toList();
      try {
        if (await ready.timeout(const Duration(seconds: 10)) != 'ready') {
          throw StateError('missing handshake');
        }
        if (mode == 'timeout') {
          try {
            await child.exitCode.timeout(const Duration(milliseconds: 40));
            throw StateError('worker exited before deadline');
          } on TimeoutException {
            child.kill(ProcessSignal.sigkill);
          }
        } else if (kill) {
          child.kill(ProcessSignal.sigkill);
        }
        final status = await child.exitCode.timeout(
          const Duration(seconds: 12),
        );
        final out = await result;
        if (kill
            ? (Platform.isWindows ? status == 0 : status != -9)
            : status != 0 || !out.contains('done')) {
          throw StateError('status=$status ${await errors}');
        }
        stdout.writeln('mode=$mode exit=$status ${out.last}');
      } finally {
        child.kill(ProcessSignal.sigkill);
      }
    }
    return;
  }
  final cases = [
    '0/0',
    '1/0',
    '(-1)^0.5',
    'exp(10000)',
    '2^100000000',
    '1e309',
    '-1e309',
    '^' * 257,
    '${'(' * 120}2${')' * 120}',
    '${'sin(' * 62}0${')' * 62}',
    '1+' * 500000 + '1',
    'x;1',
    'NaN',
    'Infinity',
    '1e308*1e308',
    '-0/0',
    '9^9^9^9',
    'cos(1/0)',
  ];
  stdout.writeln('ready');
  do {
    for (var i = 0; i < 200; i++) {
      for (final s in cases) {
        try {
          final value = MathExpression.compile(s).evaluate();
          if (value != null) throw StateError('expected invalid ${s.length}');
        } on FormatException {
          // Syntax and budget failures are expected before evaluation.
        }
      }
      if (MathExpression.compile('2+2').evaluate() != 4) {
        throw StateError('invalid restart');
      }
    }
  } while (args.first == 'repeat');
  stdout.writeln('done');
}
