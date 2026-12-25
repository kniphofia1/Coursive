import 'package:coursive/widgets/toast.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/toasts.dart';

Future<BuildContext> _host(WidgetTester t, Size size) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  late BuildContext context;
  await t.pumpWidget(
    MaterialApp(
      builder: (context, child) => ToastHost(child: child!),
      home: Builder(
        builder: (c) {
          context = c;
          return const Scaffold(body: SizedBox.expand());
        },
      ),
    ),
  );
  return context;
}

Finder get _pill => find
    .ancestor(of: toastText.first, matching: find.byType(MouseRegion))
    .first;

void main() {
  testWidgets('the toast hangs from the top of phones and wide windows alike', (
    t,
  ) async {
    var context = await _host(t, const Size(400, 800));
    Toast.show(context, '已保存', kind: ToastKind.success);
    await t.pumpAndSettle();
    expect(t.getRect(_pill).top, lessThan(80));
    Toast.of(context).dismiss();
    await t.pumpAndSettle();

    context = await _host(t, const Size(1200, 800));
    Toast.show(context, '发现新版本', icon: Icons.system_update_alt_rounded);
    await t.pumpAndSettle();
    final pill = t.getRect(_pill);
    expect(pill.top, lessThan(80));
    expect(pill.center.dx, closeTo(600, 1));
    // A custom icon takes the place of the kind's drawn glyph.
    expect(find.byIcon(Icons.system_update_alt_rounded), findsOneWidget);
  });

  testWidgets('a new toast replaces the one on screen and counts repeats', (
    t,
  ) async {
    final context = await _host(t, const Size(400, 800));
    Toast.show(context, '第一条');
    await t.pump(const Duration(milliseconds: 100));
    Toast.show(context, '第二条', kind: ToastKind.error);
    await t.pumpAndSettle();
    expect(find.text('第一条'), findsNothing);
    expect(find.text('第二条'), findsOneWidget);
    Toast.show(context, '第二条', kind: ToastKind.error);
    await t.pumpAndSettle();
    expect(find.text('×2'), findsOneWidget);
  });

  testWidgets('a follow-up toast survives its parent action and cannot run the old action twice', (t) async {
    final context = await _host(t, const Size(400, 800));
    var calls = 0;
    Toast.show(context, '已取消', action: '恢复草稿', onAction: () {
      calls++;
      Toast.show(context, '图层已锁定', kind: ToastKind.warning);
    });
    await t.pumpAndSettle();
    await t.tap(toastAction);
    await t.tap(toastAction);
    await t.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('图层已锁定'), findsOneWidget);
  });

  testWidgets('the action runs once and closes the toast', (t) async {
    final context = await _host(t, const Size(400, 800));
    var undone = 0;
    Toast.show(context, '已删除', action: '撤销', onAction: () => undone++);
    await t.pumpAndSettle();
    await t.tap(toastAction);
    await t.pumpAndSettle();
    expect(undone, 1);
    expect(toastText, findsNothing);
  });

  testWidgets('swiping toward the edge dismisses; a timeout does too', (
    t,
  ) async {
    final context = await _host(t, const Size(400, 800));
    Toast.show(context, '向上滑走');
    await t.pumpAndSettle();
    await t.drag(_pill, const Offset(0, -60));
    await t.pumpAndSettle();
    expect(toastText, findsNothing);

    Toast.show(context, '自己离开');
    await t.pumpAndSettle();
    await t.pump(const ToastMessage('自己离开').lifetime);
    await t.pumpAndSettle();
    expect(toastText, findsNothing);
  });

  testWidgets('hovering pauses the countdown and offers a close button', (
    t,
  ) async {
    final context = await _host(t, const Size(1200, 800));
    Toast.show(context, '读一下');
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: t.getCenter(_pill));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(find.text('读一下'), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    await mouse.moveTo(Offset.zero);
    await t.pump(const Duration(seconds: 4));
    await t.pumpAndSettle();
    expect(toastText, findsNothing);
  });

  testWidgets('pulling a long message inward opens it in full and holds it', (
    t,
  ) async {
    final context = await _host(t, const Size(400, 800));
    final long = List.filled(12, '一段很长的同步说明').join('，');
    Toast.show(context, long, kind: ToastKind.warning);
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text(long)).maxLines, 2);
    await t.drag(_pill, const Offset(0, 80));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.text(long)).maxLines, 12);
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    expect(find.text(long), findsOneWidget);
  });
}
