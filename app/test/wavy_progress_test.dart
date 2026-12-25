import 'package:coursive/widgets/wavy_progress.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the wavy bar draws every share, indeterminate and mirrored', (
    tester,
  ) async {
    for (final dir in TextDirection.values) {
      for (final v in [0.0, 0.05, 0.5, 0.97, 1.0, null]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: dir,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 300,
                    child: WavyProgress(value: v, semanticsLabel: 'p'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull, reason: '$v $dir');
      }
    }
    expect(find.bySemanticsLabel('p'), findsOneWidget);
  });

  testWidgets('reduced motion keeps a determinate wave still', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: WavyProgress(value: .4)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
