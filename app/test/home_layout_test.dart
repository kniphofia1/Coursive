import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:coursive/core/profile.dart';
import 'package:coursive/core/shell_navigation.dart';
import 'package:coursive/features/home/home_layout.dart';
import 'package:coursive/features/home/home_page.dart';
import 'package:coursive/l10n/l10n.dart';
import 'package:coursive/shell.dart';
import 'package:coursive/shell_layout.dart';
import 'package:coursive/theme/prefs.dart';
import 'package:coursive/widgets/glass_dock.dart';
import 'package:coursive/widgets/glass_rail.dart';

import 'support/shell_fixture.dart' show pump;

Future<UiPrefs> _prefs([Map<String, Object> stored = const {}]) async {
  SharedPreferences.setMockInitialValues(stored);
  return UiPrefs.load();
}

/// Every cell from the first row to the last is taken.
bool _packed(List<TileSlot> slots, int cols) {
  final rows = slots.fold(0, (n, s) => n > s.row + s.h ? n : s.row + s.h);
  for (var r = 0; r < rows; r++) {
    for (var c = 0; c < cols; c++) {
      if (!slots.any((s) => s.contains(c, r))) return false;
    }
  }
  return true;
}

void main() {
  test('a stored rail order keeps its tools and regains missing ones in their default place', () async {
    final prefs = await _prefs({
      'ui': '{"railOrder":["home","materials","schedule","plugins","settings"],"railMain":3}',
    });
    expect(prefs.railOrder, [
      'home',
      'materials',
      'schedule',
      'plugins',
      'settings',
    ]);
    expect(NavLayout.railOrder(prefs), [
      Tabs.home,
      Tabs.materials,
      Tabs.schedule,
      Tabs.downloads,
      Tabs.tasks,
      Tabs.plugins,
      Tabs.settings,
    ]);
    final kept = await _prefs({
      'ui': '{"railOrder":["downloads","settings","tasks","home","materials"],"railMain":3}',
    });
    expect(kept.railOrder, [
      'downloads',
      'settings',
      'tasks',
      'home',
      'materials',
    ]);
    expect(kept.railMain, 3);
  });

  testWidgets(
    'the rail shows downloads and scheduled tasks where the learner is',
    (t) async {
      await pump(t, const AppShell());
      await t.pump(const Duration(milliseconds: 500));
      for (final (key, tab, title) in [
        ('shell-rail-downloads', Tabs.downloads, l10n.spaceJobs),
        ('shell-rail-tasks', Tabs.tasks, l10n.commonScheduledTasks),
      ]) {
        final entry = find.byKey(ValueKey(key));
        expect(t.getSize(entry).height, greaterThanOrEqualTo(40));
        await t.tap(entry);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        expect(ShellNav.current, tab);
        expect(t.widget<IconButton>(entry).isSelected, isTrue);
        expect(find.text(title), findsWidgets);
      }
      // With every page in the rail, Settings repeats none of them.
      ShellNav.goTo(Tabs.settings);
      await t.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('settings-go-downloads')), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('on phones Settings lists the pages the dock leaves out', (
    t,
  ) async {
    await pump(t, const AppShell());
    t.view.physicalSize = const Size(400, 800);
    await t.pump(const Duration(milliseconds: 500));
    ShellNav.goTo(Tabs.settings);
    await t.pump(const Duration(milliseconds: 500));
    for (final (name, tab) in [
      ('downloads', Tabs.downloads),
      ('tasks', Tabs.tasks),
      ('plugins', Tabs.plugins),
    ]) {
      ShellNav.goTo(Tabs.settings);
      await t.pump(const Duration(milliseconds: 500));
      final entry = find.byKey(ValueKey('settings-go-$name'));
      expect(entry, findsOneWidget);
      expect(t.getSize(entry).height, greaterThanOrEqualTo(48));
      await t.tap(entry);
      await t.pump();
      expect(ShellNav.current, tab);
    }
    final prefs = t.element(find.byType(AppShell)).read<UiPrefs>();
    prefs.update((p) => p.dockTabs = ['home', 'downloads', 'settings']);
    ShellNav.goTo(Tabs.settings);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('settings-go-downloads')), findsNothing);
    expect(find.byKey(const ValueKey('settings-go-tasks')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  test('the default dashboard packs without holes on four and two columns', () {
    final sizes = [for (final t in defaultHomeTiles) t.size];
    final wide = placeTiles(sizes, 4);
    expect(_packed(wide, 4), isTrue);
    // The greeting and quote share the first row; the canvas desk follows.
    expect(wide.take(3), const [
      TileSlot(0, 0, 2, 1),
      TileSlot(2, 0, 2, 1),
      TileSlot(0, 1, 4, 2),
    ]);
    expect(_packed(placeTiles(sizes, 2), 2), isTrue);
  });

  test(
    'a tile wider than the grid shrinks to it and smaller ones fill holes',
    () {
      final slots = placeTiles(const [
        TileSize(1, 2),
        TileSize(4, 1),
        TileSize(1, 1),
      ], 2);
      // The wide tile cannot sit beside the tall one; the small one can.
      expect(slots, const [
        TileSlot(0, 0, 1, 2),
        TileSlot(0, 2, 2, 1),
        TileSlot(1, 0, 1, 1),
      ]);
    },
  );

  test(
    'stored tiles drop unknown modules and repeats, and fix sizes',
    () async {
      final p = await _prefs();
      p.homeTiles = [
        'canvases:2x2',
        'nope:1x1',
        'canvases:4x2',
        'downloads:3x3',
        'quote',
      ];
      expect(homeTiles(p), const [
        HomeTile(HomeModule.canvases, TileSize(2, 2)),
        HomeTile(HomeModule.downloads, TileSize(1, 1)),
        HomeTile(HomeModule.quote, TileSize(2, 1)),
      ]);
      // Four-wide sizes are drawn two wide on two columns, as their large form.
      expect(const TileSize(4, 2).fit(2), const TileSize(2, 2));
      expect(const TileSize(4, 1).form, TileForm.banner);
      expect(const TileSize(4, 2).fit(2).form, TileForm.large);
    },
  );

  test('unknown rail names drop out and Settings stays reachable', () async {
    final p = await _prefs();
    expect(NavLayout.dock(p), NavLayout.dockDefault);
    p.railOrder = ['settings', 'bogus', 'home'];
    expect(NavLayout.railOrder(p), [
      Tabs.settings,
      Tabs.home,
      Tabs.materials,
      Tabs.schedule,
      Tabs.downloads,
      Tabs.tasks,
      Tabs.plugins,
    ]);
    // Settings is put back, a short dock is filled up and a long one cut.
    p.dockTabs = ['downloads'];
    expect(NavLayout.dock(p), [Tabs.downloads, Tabs.home, Tabs.settings]);
    p.dockTabs = [
      'home',
      'materials',
      'schedule',
      'tasks',
      'downloads',
      'plugins',
    ];
    final dock = NavLayout.dock(p);
    expect(dock, hasLength(NavLayout.dockMax));
    expect(dock.last, Tabs.settings);
  });

  testWidgets('editing removes and resizes tiles and Escape finishes', (
    t,
  ) async {
    await pump(t, const HomePage());
    await t.pump(const Duration(milliseconds: 500));
    final prefs = t.element(find.byType(HomePage)).read<UiPrefs>();
    await t.tap(find.byTooltip(l10n.homeCustomize));
    await t.pump(const Duration(milliseconds: 500));
    expect(HomePage.editing.value, isTrue);
    expect(find.text(l10n.homeEditTitle), findsOneWidget);

    await t.tap(
      find.byTooltip(l10n.homeTileRemove(HomeModule.downloads.title)),
    );
    await t.pump(const Duration(milliseconds: 500));
    expect(
      homeTiles(prefs).map((t) => t.module),
      isNot(contains(HomeModule.downloads)),
    );

    final greeting = find.byKey(const ValueKey(HomeModule.greeting));
    await t.tap(
      find.descendant(
        of: greeting,
        matching: find.byTooltip(l10n.homeTileResize),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    // The menu offers each size the greeting is drawn for.
    for (final s in HomeModule.greeting.sizes) {
      expect(find.text(s.form.label), findsOneWidget);
    }
    await t.tap(find.text(TileForm.banner.label));
    await t.pump(const Duration(milliseconds: 500));
    expect(
      homeTiles(prefs).first,
      const HomeTile(HomeModule.greeting, TileSize(4, 1)),
    );

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 500));
    expect(HomePage.editing.value, isFalse);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'every module lays out at each of its sizes on four and two columns',
    (t) async {
      await pump(t, const HomePage());
      final home = t.element(find.byType(HomePage));
      final prefs = home.read<UiPrefs>();
      home.read<UserProfile>().update((p) => p.showQuote = true);
      final rounds = HomeModule.values.fold(
        0,
        (n, m) => n > m.sizes.length ? n : m.sizes.length,
      );
      for (final width in [1200.0, 420.0]) {
        t.view.physicalSize = Size(width, 900);
        for (var r = 0; r < rounds; r++) {
          prefs.update(
            (p) => p.homeTiles = [
              for (final m in HomeModule.values)
                HomeTile(m, m.sizes[r % m.sizes.length]).stored,
            ],
          );
          await t.pump(const Duration(milliseconds: 500));
          expect(t.takeException(), isNull, reason: 'width $width, round $r');
          for (final m in HomeModule.values) {
            expect(
              find.byKey(ValueKey(m)),
              findsOneWidget,
              reason: '${m.name} at width $width, round $r',
            );
          }
        }
      }
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a tile dragged with the mouse takes the place it is dropped on',
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
    (t) async {
      await pump(t, const HomePage());
      await t.pump(const Duration(milliseconds: 500));
      final prefs = t.element(find.byType(HomePage)).read<UiPrefs>();
      HomePage.editing.value = true;
      await t.pump(const Duration(milliseconds: 500));

      final quick = t.getCenter(
        find.byKey(const ValueKey(HomeModule.quickActions)),
      );
      final target = t.getCenter(
        find.byKey(const ValueKey(HomeModule.greeting)),
      );
      final g = await t.startGesture(quick, kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 12; i++) {
        await g.moveTo(Offset.lerp(quick, target, i / 12)!);
        await t.pump(const Duration(milliseconds: 60));
      }
      await t.pump(const Duration(milliseconds: 300));
      await g.up();
      await t.pump(const Duration(milliseconds: 500));
      expect(homeTiles(prefs).first.module, HomeModule.quickActions);
      expect(homeTiles(prefs), hasLength(defaultHomeTiles.length));
      HomePage.editing.value = false;
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('the rail and the dock follow the stored layout', (t) async {
    await pump(t, const AppShell());
    await t.pump();
    final prefs = t.element(find.byType(AppShell)).read<UiPrefs>();
    prefs.update((p) {
      p.railOrder = [
        'home',
        'downloads',
        'materials',
        'schedule',
        'tasks',
        'plugins',
        'settings',
      ];
      p.railMain = 2;
    });
    await t.pump();
    final rail = t.widget<GlassNavRail>(
      find.byKey(const ValueKey('shell-rail')),
    );
    expect(rail.items.map((i) => i.label), [
      l10n.navCanvas,
      l10n.commonDownload,
    ]);
    await t.tap(
      find.descendant(
        of: find.byKey(const ValueKey('shell-rail')),
        matching: find.byTooltip(l10n.commonSchedule),
      ),
    );
    await t.pump(const Duration(milliseconds: 400));
    expect(ShellNav.current, Tabs.schedule);

    prefs.update((p) => p.dockTabs = ['plugins', 'home', 'settings']);
    t.view.physicalSize = const Size(400, 800);
    await t.pump();
    final dock = t.widget<GlassNavDock>(
      find.byKey(const ValueKey('shell-dock')),
    );
    expect(dock.items.map((i) => i.label), [
      l10n.commonPlugins,
      l10n.navCanvas,
      l10n.commonSettings,
    ]);
    await t.pumpWidget(const SizedBox());
  });
}
