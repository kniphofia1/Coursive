// The selection bar and the in-place composer (spec 0027, selection and asking).
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:coursive/l10n/l10n.dart';
import 'support/study_canvas.dart' as fixture;

Future<void> lasso(WidgetTester t, Rect rect, {bool tool = true}) async {
  if (tool) {
    await t.tap(find.byKey(const ValueKey('study-tool-region')));
    await t.pumpAndSettle();
    final rectangle = find.byTooltip('矩形框选');
    await t.ensureVisible(rectangle);
    await t.pumpAndSettle();
    await t.tap(rectangle);
    await t.pumpAndSettle();
  }
  // Rectangle mode is explicit.
  final origin = t.getTopLeft(find.byKey(const ValueKey('study-input')));
  final g = await t.startGesture(
    origin + rect.topLeft,
    kind: PointerDeviceKind.stylus,
  );
  await g.moveTo(origin + rect.bottomRight);
  await t.pump();
  await g.up();
  await t.pumpAndSettle();
}

KeyDownEvent key(LogicalKeyboardKey k, PhysicalKeyboardKey p) =>
    KeyDownEvent(physicalKey: p, logicalKey: k, timeStamp: Duration.zero);

StudyDocument page() => StudyDocument()
  ..camera = Offset.zero
  ..zoom = 1
  ..cards.add(
    StudyCard(
      id: 'page',
      type: 'pdfdoc',
      layer: 'main',
      rect: const Rect.fromLTWH(200, 200, 400, 420),
      title: '讲义',
      pageAspect: .75,
      page: 2,
      pageCount: 5,
      text: 'Cache misses cost time.',
      textBoxes: [
        {'start': 0, 'end': 23, 'x': .1, 'y': .2, 'w': .5, 'h': .05},
      ],
    ),
  );

StudyDocument twoCards() => page()
  ..cards.add(StudyCard(id: 'second', type: 'text', layer: 'main',
      rect: const Rect.fromLTWH(300, 210, 180, 360)));

void main() {
  testWidgets(
    'the bar sits centered above the selection and flips below near the top',
    (t) async {
      await fixture.open(t, fixture.FixtureApi(twoCards().json()));
      await lasso(t, const Rect.fromLTRB(280, 400, 560, 560));
      final bar = find.byKey(const ValueKey('study-selection-bar'));
      expect(bar, findsOneWidget);
      expect(find.text('问 AI'), findsOneWidget);
      expect(find.byTooltip(l10n.studyExcerptHint), findsOneWidget);
      expect(find.byTooltip(l10n.studyTransformSelection), findsOneWidget);
      expect(
        find.text('复制'),
        findsNothing,
        reason: 'editing lives in the menu',
      );
      var r = t.getRect(bar);
      expect(r.bottom, closeTo(400 - 8, .5));
      expect(r.center.dx, closeTo(420, .5));
      expect(r.height, 44);

      await lasso(t, const Rect.fromLTRB(230, 100, 560, 300), tool: false);
      r = t.getRect(bar);
      expect(
        r.top,
        closeTo(300 + 8, .5),
        reason: 'the top bars cover the space above',
      );
      expect(r.left, greaterThanOrEqualTo(12));
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('Enter opens the composer, Esc steps back and keeps the draft', (
    t,
  ) async {
    final canvas = await fixture.open(t, fixture.FixtureApi(page().json()));
    await lasso(t, const Rect.fromLTRB(280, 290, 440, 340));
    final s = canvas.currentState!;
    expect(
      s.handleKey(key(LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter)),
      isTrue,
    );
    await t.pumpAndSettle();
    final composer = find.byKey(const ValueKey('canvas-drawer'));
    expect(composer, findsOneWidget);
    expect(t.getSize(composer).width, lessThanOrEqualTo(420));
    // A region over real words reads text; 「看图」 stays off.
    expect(find.byType(InputChip), findsOneWidget);
    expect(
      find.byKey(const ValueKey('study-quick-needs-vision')),
      findsNothing,
    );
    await t.enterText(find.byKey(const ValueKey('drawer-input')), '为什么慢');
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(composer, findsNothing);
    expect(find.byKey(const ValueKey('study-selection-bar')), findsOneWidget);
    expect(
      s.handleKey(key(LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter)),
      isTrue,
    );
    await t.pumpAndSettle();
    expect(
      t
          .widget<TextField>(find.byKey(const ValueKey('drawer-input')))
          .controller!
          .text,
      '为什么慢',
    );
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    expect(
      s.handleKey(key(LogicalKeyboardKey.escape, PhysicalKeyboardKey.escape)),
      isTrue,
    );
    expect(
      s.handleKey(key(LogicalKeyboardKey.escape, PhysicalKeyboardKey.escape)),
      isTrue,
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('study-selection-bar')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });

  testWidgets(
    'a blank corner binds the readable whole page, and its chip can be removed',
    (t) async {
      await fixture.open(t, fixture.FixtureApi(page().json()));
      await lasso(t, const Rect.fromLTRB(280, 480, 440, 560));
      await t.tap(find.text('问 AI'));
      await t.pumpAndSettle();
      expect(find.byType(InputChip), findsOneWidget);
      expect(
        find.byKey(const ValueKey('study-quick-needs-vision')),
        findsNothing,
      );
      expect(find.textContaining('P2'), findsWidgets);
      await t.tap(find.byTooltip('移除此资料'));
      await t.pumpAndSettle();
      expect(find.byType(InputChip), findsNothing);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );

  testWidgets('on a phone the bar fits: secondary verbs keep only icons', (
    t,
  ) async {
    await fixture.open(t, fixture.FixtureApi(twoCards().json()));
    t.view.physicalSize = const Size(412, 900);
    await t.pumpAndSettle();
    await lasso(t, const Rect.fromLTRB(220, 400, 380, 520));
    expect(t.takeException(), isNull);
    final bar = t.getRect(find.byKey(const ValueKey('study-selection-bar')));
    expect(bar.left, greaterThanOrEqualTo(12));
    expect(bar.right, lessThanOrEqualTo(412 - 12));
    expect(find.text('问 AI'), findsOneWidget);
    expect(find.text('摘录'), findsNothing);
    expect(find.byTooltip(l10n.studyExcerptHint), findsOneWidget);
    expect(find.byTooltip(l10n.studyTransformSelection), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
  });
}
