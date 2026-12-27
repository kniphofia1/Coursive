import 'package:coursive/features/study_canvas/study_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/study_canvas.dart' as fixture;
import 'support/study_ink.dart' show sheet;

void main() {
  testWidgets('zoom leaves the visible half of a narrow canvas anchored', (
    t,
  ) async {
    final source = sheet();
    addTearDown(source.dispose);
    final key = await fixture.open(
      t,
      fixture.FixtureApi(source.json()),
      notebook: true,
    );
    final d = key.currentState!.document!;
    t.view.physicalSize = const Size(640, 800);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('drawer-capsule')));
    await t.pumpAndSettle();
    final drawer = find.byKey(const ValueKey('canvas-drawer'));
    final dock = t.getRect(find.byKey(const ValueKey('study-dock-pens')));
    final zoom = t.getRect(find.byTooltip('放大'));
    expect(zoom.bottom, lessThan(dock.top));
    expect(zoom.right, lessThan(t.getTopLeft(drawer).dx));
    final centre = t.getTopLeft(drawer).dx / 2;
    final paper = (centre - d.camera.dx) / d.zoom;
    final original = d.zoom;
    for (var i = 0; i < 4; i++) {
      await t.tap(find.byTooltip('放大').hitTestable());
      await t.pumpAndSettle();
    }
    expect(drawer, findsOneWidget);
    expect(d.zoom, greaterThan(original * 2));
    expect(paper * d.zoom + d.camera.dx, closeTo(centre, .001));
    await fixture.close(t);
  });

  testWidgets('fit and zoom share the reading centre with a pinned drawer', (
    t,
  ) async {
    final source = sheet()
      ..cards.add(
        StudyCard(
          id: 'focus',
          type: 'text',
          layer: 'main',
          title: 'Focus',
          rect: const Rect.fromLTWH(100, 200, 640, 400),
        ),
      );
    addTearDown(source.dispose);
    final key = await fixture.open(
      t,
      fixture.FixtureApi(source.json()),
      notebook: true,
    );
    final d = key.currentState!.document!;
    await t.tap(find.byKey(const ValueKey('drawer-capsule')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('drawer-more')));
        await t.pumpAndSettle();
        await t.tap(find.text('钉住抽屉'));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(820, 600));
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.digit1);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    Offset center() => d.camera + d.cards.single.rect.center * d.zoom;
    final initial = center(), zoom = d.zoom;
    await t.sendKeyEvent(LogicalKeyboardKey.equal);
    await t.pumpAndSettle();
    expect(d.zoom, greaterThan(zoom));
    expect((center() - initial).distance, lessThan(.001));
    final drawer = find.byKey(const ValueKey('canvas-drawer'));
    final fit = find.byTooltip('显示全部材料');
    double gap() => t.getTopLeft(drawer).dx - t.getTopRight(fit).dx;
    final before = gap();
    expect(before, greaterThan(0));
    await t.drag(
      find.byKey(const ValueKey('drawer-resize-handle')),
      const Offset(-100, 0),
    );
    await t.pumpAndSettle();
    expect(gap(), closeTo(before, .01));
    await t.tap(fit.hitTestable());
    await t.pumpAndSettle();
    final framed = center();
    await t.tap(find.byTooltip('放大').hitTestable());
    await t.pumpAndSettle();
    expect((center() - framed).distance, lessThan(.001));
    await t.tap(find.byTooltip('搜索画布命令或卡片').hitTestable());
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('canvas-command-search')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(drawer, findsOneWidget);
    expect(d.canUndo, isFalse);
    await fixture.close(t);
  });
}
