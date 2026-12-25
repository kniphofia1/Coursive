import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/core/models.dart';
import 'package:coursive/core/plugins.dart';
import 'package:coursive/features/schedule/schedule_page.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/toasts.dart';

/// Records changes instead of calling the daemon.
class _Store extends ScheduleStore {
  _Store(super.app);
  final calls = <String>[];

  @override
  Future<void> patch(ScheduleItem it, Map<String, dynamic> fields) async {
    calls.add('patch ${it.id} $fields');
    items = [
      for (final x in items)
        x.id == it.id ? ScheduleItem({...x.j, ...fields}) : x,
    ];
    notifyListeners();
  }

  @override
  Future<void> remove(ScheduleItem it) async {
    calls.add('remove ${it.id}');
    items = items.where((x) => x.id != it.id).toList();
    notifyListeners();
  }

  @override
  Future<ScheduleItem> restore(ScheduleItem it) async {
    calls.add('restore ${it.id}');
    items = [...items, it];
    notifyListeners();
    return it;
  }
}

void main() {
  testWidgets('picking schedule items marks them done and deletes with undo', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final app = AppState(DaemonService());
    final store = _Store(app)..loaded = true;
    final day = DateTime.now().add(const Duration(days: 3));
    final due =
        '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    store.items = [
      for (final (id, title) in [('a', '实验报告'), ('b', '期中复习')])
        ScheduleItem({
          'id': id,
          'title': title,
          'kind': 'homework',
          'due_date': due,
        }),
    ];
    final focus = ScheduleFocus();
    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ScheduleStore>.value(value: store),
          ChangeNotifierProvider.value(value: focus),
          ChangeNotifierProvider(create: (_) => PluginStore(app)),
        ],
        child: const MaterialApp(home: SchedulePage()),
      ),
    );
    await t.pumpAndSettle();

    await t.longPress(find.text('实验报告'));
    await t.pumpAndSettle();
    expect(find.text(l10n.selectionCount(1)), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
    await t.tap(find.text('期中复习'));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.selectionMarkDone));
    await t.pumpAndSettle();
    expect(store.calls, ['patch a {done: true}', 'patch b {done: true}']);
    // The toast hangs over the header actions until it leaves.
    await clearToast(t);

    // Done items leave the to-do view; show all to pick them again.
    await t.tap(find.text(l10n.commonAll));
    await t.pumpAndSettle();
    await t.tap(find.text(l10n.selectionStart));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip(l10n.commonSelectAll));
    await t.pumpAndSettle();
    store.calls.clear();
    await t.tap(find.text(l10n.commonDelete));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, l10n.commonDelete));
    await t.pumpAndSettle();
    expect(store.calls, ['remove a', 'remove b']);
    expect(store.items, isEmpty);
    await t.tap(find.text(l10n.commonUndo));
    await t.pumpAndSettle();
    expect(store.items.map((i) => i.id), unorderedEquals(['a', 'b']));

    await t.pumpWidget(const SizedBox());
    focus.dispose();
    store.dispose();
    app.dispose();
  });
}
