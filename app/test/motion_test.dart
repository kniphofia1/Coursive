import 'package:coursive/app.dart';
import 'package:coursive/core/home_snapshot.dart';
import 'package:coursive/shell.dart';

import 'support/shell_fixture.dart';

import 'package:coursive/theme/prefs.dart';
import 'package:coursive/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The product of every fade above [text]: what the eye sees of that page.
double _opacity(WidgetTester tester, String text) {
  var opacity = 1.0;
  tester.element(find.text(text, skipOffstage: false)).visitAncestorElements((
    a,
  ) {
    final w = a.widget;
    if (w is FadeTransition) opacity *= w.opacity.value;
    return true;
  });
  return opacity;
}

void main() {
  testWidgets('read-only home reconnects in place, retaining the shell', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final cache = HomeSnapshot(await SharedPreferences.getInstance())
      ..activate('demo');
    await cache.save(
      rows: [
        {'id': 'a', 'title': 'Saved title', 'pinned': true},
      ],
    );
    await pump(
      tester,
      const RootGate(),
      home: cache,
      canvases: [
        {'id': 'a', 'title': 'Live title'},
      ],
    );
    final before = tester.element(find.byType(AppShell));
    expect(find.text('Saved title'), findsOneWidget);
    expect(find.byType(ModalBarrier), findsWidgets);
    connectFixture(before);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.element(find.byType(AppShell)), same(before));
    expect(find.text('Live title'), findsOneWidget);
    expect(find.text('Saved title'), findsNothing);
  });

  testWidgets('desktop pages fade through without overlapping', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await UiPrefs.load();
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        theme: buildTheme(buildScheme(prefs, Brightness.light), prefs),
        home: const Text('first'),
      ),
    );
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('second')),
    );
    await tester.pump();
    for (var ms = 0; ms <= 400; ms += 20) {
      final first = _opacity(tester, 'first');
      final second = _opacity(tester, 'second');
      expect(first == 0 || second == 0, isTrue, reason: 'at $ms ms');
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(_opacity(tester, 'second'), 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
