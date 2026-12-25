import 'package:flutter/material.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();

/// Tab indices, shared with pages that switch tabs.
abstract final class Tabs {
  static const home = 0,
      materials = 1,
      schedule = 2,
      tasks = 3,
      downloads = 4,
      plugins = 5,
      settings = 6;
  static const courses = materials, library = materials;

  /// Every destination, in the rail's default order. The first ones are the
  /// labeled study places; downloads, scheduled tasks and plugins follow as
  /// icon destinations with badges (decision 0120).
  static const rail = [
    home,
    materials,
    schedule,
    downloads,
    tasks,
    plugins,
    settings,
  ];
  static bool inRail(String name) => rail.contains(names.indexOf(name));

  /// Stable names of the tabs, as the layout preferences store them.
  static const names = [
    'home',
    'materials',
    'schedule',
    'tasks',
    'downloads',
    'plugins',
    'settings',
  ];
}

/// Lets any page switch tabs (e.g. "see all downloads").
class ShellScope extends InheritedWidget {
  const ShellScope({super.key, required this.goTo, required super.child});
  final void Function(int index) goTo;
  static ShellScope of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ShellScope>()!;
  @override
  bool updateShouldNotify(ShellScope old) => false;
}

/// Navigation for widgets outside the tab navigators (the assistant panel).
abstract final class ShellNav {
  static void Function(int)? _goTo;
  static int Function()? _current;
  static List<GlobalKey<NavigatorState>> _keys = const [];

  // Replacing a shell can briefly overlap the lifetime of its predecessor.
  static VoidCallback attach(
    List<GlobalKey<NavigatorState>> keys,
    ValueChanged<int> select,
    ValueGetter<int> selected,
  ) {
    _keys = keys;
    _goTo = select;
    _current = selected;
    return () {
      if (!identical(_keys, keys)) return;
      _keys = const [];
      _goTo = null;
      _current = null;
    };
  }

  static void goTo(int tab) => _goTo?.call(tab);

  /// The selected tab.
  static int get current => _current?.call() ?? Tabs.home;

  /// Pops the page on top of [tab]'s navigator.
  static void pop(int tab) {
    if (tab >= 0 && tab < _keys.length) _keys[tab].currentState?.maybePop();
  }

  /// Switches to [tab] and opens [page] on top of it.
  static void push(int tab, Widget page) {
    if (tab < 0 || tab >= _keys.length) return;
    final owner = _keys;
    final key = owner[tab];
    _goTo?.call(tab);
    void go() {
      if (identical(_keys, owner)) {
        key.currentState?.push(MaterialPageRoute(builder: (_) => page));
      }
    }

    if (key.currentState != null) {
      go();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => go());
    }
  }
}
