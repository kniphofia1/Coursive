import 'package:coursive/core/app_state.dart';
import 'package:coursive/core/daemon_service.dart';
import 'package:coursive/features/schedule/schedule_import.dart';
import 'package:coursive/features/schedule/schedule_page.dart';
import 'package:coursive/features/schedule/schedule_store.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  testWidgets(
    'offline empty schedule has one create action and both import options',
    (t) async {
      final app = AppState(DaemonService());
      final store = ScheduleStore(app)..loaded = true;
      final focus = ScheduleFocus();
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: store),
            ChangeNotifierProvider.value(value: focus),
          ],
          child: const MaterialApp(home: SchedulePage()),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.text(l10n.scheduleAdd), findsNothing);
      expect(find.text(l10n.scheduleEmptyBody), findsOneWidget);
      await t.tap(find.byTooltip(l10n.scheduleImport));
      await t.pumpAndSettle();
      expect(find.text(l10n.scheduleICS), findsOneWidget);
      expect(find.text(l10n.scheduleLMS), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      focus.dispose();
      store.dispose();
      app.dispose();
    },
  );
  testWidgets('preview displays local notes and suppresses conflict writes', (
    t,
  ) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ScheduleReview(
            calendar: false,
            changes: [
              {'action': 'conflict', 'title': 'Seminar', 'note': 'keep this'},
              {'action': 'skip', 'title': 'Lab'},
            ],
          ),
        ),
      ),
    );
    expect(find.text('keep this'), findsOneWidget);
    expect(t.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
  });
  testWidgets(
    'shortened recurrence keeps the stale row visible without applying it',
    (t) async {
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ScheduleReview(
              calendar: true,
              changes: [
                {
                  'action': 'stale',
                  'item': {'title': 'Old class', 'due_date': '2026-10-06'},
                },
              ],
            ),
          ),
        ),
      );
      expect(find.text(l10n.scheduleStale), findsOneWidget);
      expect(find.text('Old class'), findsOneWidget);
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
    },
  );
}
