import 'package:coursive/features/settings/library_upgrade.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/widgets/toast.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _at(String stage, [int done = 0, int total = 0, String op = 'a']) =>
    {'state': 'upgrading', 'stage': stage, 'done': done, 'total': total, 'operationId': op};

Widget _host(Widget child, {bool still = false}) => MaterialApp(
  builder: (context, child) => ToastHost(child: child!),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: child,
    ),
  ),
);

String? _percent(WidgetTester t) => t.getSemantics(find.bySemanticsLabel(l10n.upgradeProgress)).value;

void main() {
  test('overall progress climbs through the daemon stages', () {
    final seq = [
      _at('probe', 0, 1),
      _at('inventory'),
      _at('canvases', 0, 18),
      _at('canvases', 18, 18),
      _at('files', 0, 3120),
      _at('files', 3120, 3120),
      _at('verify', 0, 3120),
      _at('verified', 3120, 3120),
      _at('prepared', 0, 2),
      _at('published', 2, 2),
    ];
    var last = -1.0;
    for (final s in seq) {
      final f = upgradeFraction(s);
      expect(f, inInclusiveRange(last, 1), reason: '${s['stage']}');
      last = f;
    }
    expect(last, 1);
  });

  testWidgets('each stage renders on a phone and marks the finished steps', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final s in [
      _at('inventory'),
      _at('canvases', 7, 18),
      _at('files', 1284, 3120),
      _at('verify', 0, 3120),
      _at('published', 2, 2),
      _at('quiescing'),
    ]) {
      await t.pumpWidget(_host(LibraryUpgradeView(status: s)));
      await t.pump(const Duration(seconds: 1));
      expect(t.takeException(), isNull, reason: '${s['stage']}');
    }
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('files', 1284, 3120))));
    await t.pump(const Duration(seconds: 1));
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
    expect(find.text('1284 / 3120'), findsOneWidget);
    expect(find.text(l10n.upgradeSafe), findsOneWidget);
  });

  testWidgets('progress does not run backwards within one operation', (t) async {
    final semantics = t.ensureSemantics();
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('files', 3000, 3120)), still: true));
    await t.pumpAndSettle();
    final high = _percent(t);
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('files', 10, 3120)), still: true));
    await t.pumpAndSettle();
    expect(_percent(t), high);
    // Indeterminate progress keeps moving even with reduced motion.
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('inventory', 0, 0, 'b')), still: true));
    await t.pump(const Duration(seconds: 1));
    expect(_percent(t), '0%');
    semantics.dispose();
  });

  testWidgets('reduced motion leaves a still page', (t) async {
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('files', 5, 10)), still: true));
    await t.pumpAndSettle();
    expect(t.hasRunningAnimations, isFalse);
  });

  testWidgets('a failure hides details until asked, copies them and retries', (t) async {
    t.view.physicalSize = const Size(800, 1000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    var retries = 0;
    const error = 'unresolved legacy reference coursive://slide/1/2';
    await t.pumpWidget(_host(LibraryUpgradeView(
      status: const {'state': 'failed', 'stage': 'rolled_back', 'error': error},
      onRetry: () async {
        retries++;
        throw StateError('busy');
      },
    )));
    await t.pump(const Duration(seconds: 1));
    expect(find.text(l10n.upgradeFailedTitle), findsOneWidget);
    expect(find.text(error), findsNothing);
    await t.tap(find.text(l10n.upgradeDetails));
    for (var i = 0; i < 20; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.text(error), findsOneWidget);
    await t.tap(find.text(l10n.upgradeCopyError));
    await t.pump(const Duration(milliseconds: 500));
    expect(copied, error);
    await t.tap(find.text(l10n.upgradeRetry));
    await t.pump(const Duration(milliseconds: 500));
    expect(retries, 1);
    expect(find.textContaining('busy'), findsNothing);
    expect(find.textContaining(l10n.commonTryAgain), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('repairs read as plain sentences and can be dismissed', (t) async {
    var dismissed = 0;
    await t.pumpWidget(_host(Scaffold(
      body: UpgradeRepairs(
        repairs: const [
          {'kind': 'course_merged', 'path': 'courses/海洋地质学-b0'},
          {'kind': 'links_redirected', 'missing': 'slide', 'count': 11},
          {'kind': 'links_redirected', 'missing': 'link', 'count': 1},
          {'kind': 'canvas_preserved', 'path': 'courses/c/copy'},
          {'kind': 'records_preserved', 'count': 4},
        ],
        onDismiss: () => dismissed++,
      ),
    )));
    expect(find.text(l10n.upgradeRepaired(5)), findsOneWidget);
    expect(find.text('· ${l10n.upgradeRepairCourse('courses/海洋地质学-b0')}'), findsOneWidget);
    expect(find.text('· ${l10n.upgradeRepairLinks(11, l10n.upgradeMissingSlide)}'), findsOneWidget);
    expect(find.text('· ${l10n.upgradeRepairLinks(1, l10n.upgradeMissingLink)}'), findsOneWidget);
    expect(find.text('· ${l10n.upgradeRepairCanvas('courses/c/copy')}'), findsOneWidget);
    expect(find.text('· ${l10n.upgradeRepairPreserved(4)}'), findsOneWidget);
    await t.tap(find.byTooltip(l10n.commonClose));
    expect(dismissed, 1);
  });

  testWidgets('verify stage shows real progress and hides placeholder 1-file count', (t) async {
    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('verifying', 0, 1)), still: true));
    await t.pump(const Duration(seconds: 1));
    expect(find.text(l10n.upgradeItemCount(1)), findsNothing);

    await t.pumpWidget(_host(LibraryUpgradeView(status: _at('verify', 1200, 3120)), still: true));
    await t.pump(const Duration(seconds: 1));
    expect(find.text('1200 / 3120'), findsOneWidget);
  });
}
