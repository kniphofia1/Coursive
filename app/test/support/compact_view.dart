import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void compactView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 740);
  tester.platformDispatcher.textScaleFactorTestValue = 1.6;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> rotateWithKeyboard(WidgetTester tester) async {
  for (final size in [
    const Size(360, 740),
    const Size(740, 360),
    const Size(360, 740),
  ]) {
    tester.view.physicalSize = size;
    tester.view.viewInsets = FakeViewPadding(
      bottom: size.height > 400 ? 260 : 132,
    );
    await tester.pumpAndSettle();
  }
  tester.view.resetViewInsets();
  await tester.pumpAndSettle();
}
