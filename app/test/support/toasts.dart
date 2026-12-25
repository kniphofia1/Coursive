import 'package:coursive/widgets/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Text inside the toast pill, wherever the toast is hosted.
Finder get toastText =>
    find.descendant(of: find.byType(ToastLayer), matching: find.byType(Text));

/// The toast's action button, such as 撤销 or 查看.
Finder get toastAction => find.descendant(
  of: find.byType(ToastLayer),
  matching: find.byType(TextButton),
);

/// Lets the toast on screen leave, as a swipe would, so a test can reach
/// what it covered.
Future<void> clearToast(WidgetTester t) async {
  final layer = find.byType(ToastLayer);
  if (layer.evaluate().isEmpty) return;
  Toast.of(t.element(layer.first)).dismiss();
  await t.pumpAndSettle();
}
