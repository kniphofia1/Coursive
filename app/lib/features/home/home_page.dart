import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/app_state.dart';
import '../../core/profile.dart';
import '../../l10n/l10n.dart';
import '../../shell_layout.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/adaptive_sheet.dart';
import '../../widgets/organic_shapes.dart';
import '../../widgets/states.dart';
import 'dashboard_grid.dart';
import 'first_course.dart';
import 'home_layout.dart';
import 'home_modules.dart';

/// The home page: a dashboard of tiles the user arranges
/// ([home_layout.dart]). The greeting's button, holding or right-clicking a
/// tile, or Settings put it into editing.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  /// Whether the dashboard is being arranged; Settings can start it.
  static final editing = ValueNotifier(false);

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _scroll = ScrollController();
  final _focus = FocusNode(debugLabel: 'home editing');
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    HomePage.editing.addListener(_editingChanged);
  }

  // Keys reach editing (Escape finishes it) however it started.
  void _editingChanged() {
    if (HomePage.editing.value) _focus.requestFocus();
  }

  @override
  void dispose() {
    HomePage.editing.removeListener(_editingChanged);
    HomePage.editing.value = false;
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _edit(bool on) {
    if (HomePage.editing.value == on) return;
    if (on) HapticFeedback.mediumImpact();
    HomePage.editing.value = on;
  }

  List<HomeTile> _visible(UiPrefs prefs, bool showQuote) => [
    for (final t in homeTiles(prefs))
      if (t.module != HomeModule.quote || showQuote) t,
  ];

  void _save(List<HomeTile> visible) {
    final prefs = context.read<UiPrefs>();
    // A quote turned off in the profile keeps its tile for when it returns.
    final kept = context.read<UserProfile>().showQuote
        ? const <HomeTile>[]
        : homeTiles(prefs).where((t) => t.module == HomeModule.quote);
    saveHomeTiles(prefs, [...visible, ...kept]);
  }

  Future<void> _add(List<HomeTile> visible) async {
    final missing = [
      for (final m in HomeModule.values)
        if (!visible.any((t) => t.module == m)) m,
    ];
    final cols = context.isCompact ? 2 : 4;
    final picked = await showAdaptiveSheet<HomeTile>(
      context,
      maxWidth: 560,
      builder: (_) => _AddSheet(modules: missing, cols: cols),
    );
    if (picked == null || !mounted) return;
    if (picked.module == HomeModule.quote) {
      context.read<UserProfile>().update((p) => p.showQuote = true);
    }
    final rest = homeTiles(context.read<UiPrefs>()).where((t) => t.module != picked.module);
    saveHomeTiles(context.read<UiPrefs>(), [...rest, picked]);
    // Show where it landed.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: Motion.long2,
          curve: Motion.emphasized,
        );
      }
    });
  }

  void _reset() {
    final prefs = context.read<UiPrefs>();
    final before = prefs.homeTiles;
    prefs.update((p) => p.homeTiles = null);
    showToast(
      context,
      l10n.homeLayoutReset,
      action: l10n.commonUndo,
      onAction: () => prefs.update((p) => p.homeTiles = before), kind: ToastKind.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = context.watch<UiPrefs>();
    final showQuote = context.select<UserProfile, bool>((p) => p.showQuote);
    final compact = context.isCompact;
    final pad = compact ? Space.lg : Space.xl;
    final tiles = _visible(prefs, showQuote);
    return ValueListenableBuilder<bool>(
      valueListenable: HomePage.editing,
      builder: (context, editing, _) => PopScope(
        canPop: !editing,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _edit(false);
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): () => _edit(false),
          },
          child: Focus(
            focusNode: _focus,
            child: Stack(
            children: [
              RefreshIndicator(
                onRefresh: () async {
                  await context.read<AppState>().loadCourses(sync: true);
                  if (mounted) setState(() => _revision++);
                },
                child: CustomScrollView(
                  controller: _scroll,
                  slivers: [
                    SliverToBoxAdapter(
                      child: ContentWidth(
                        max: 1280,
                        child: Padding(
                          // On wide windows the shell's assistant pill sits
                          // in the top-right corner; the dashboard starts below it.
                          padding: EdgeInsets.fromLTRB(pad, compact ? Space.lg : 60, pad, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              AnimatedSize(
                                duration: Motion.medium4,
                                curve: Motion.emphasized,
                                child: editing
                                    ? Padding(
                                        padding: const EdgeInsets.only(bottom: Space.lg),
                                        child: _EditHint(compact: compact),
                                      )
                                    : const SizedBox(width: double.infinity),
                              ),
                              const FirstCourseGuide(),
                              if (tiles.isEmpty)
                                _NoTiles(onAdd: () => _add(tiles))
                              else
                                DashboardGrid(
                                  cellHeight: compact ? 120 : 128,
                                  tiles: tiles,
                                  editing: editing,
                                  onEdit: () => _edit(true),
                                  onChanged: _save,
                                  builder: (context, t) => KeyedSubtree(
                                    key: ValueKey('${t.module.name}-$_revision'),
                                    child: buildHomeModule(context, t, onCustomize: () => _edit(!editing)),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: (editing ? Space.huge * 2 : Space.huge) + MediaQuery.paddingOf(context).bottom,
                      ),
                    ),
                  ],
                ),
              ),
              _EditBar(
                visible: editing,
                compact: compact,
                canAdd: tiles.length < HomeModule.values.length,
                onAdd: () => _add(tiles),
                onNav: () => showNavEditor(context, compact ? NavTarget.dock : NavTarget.rail),
                onReset: _reset,
                onDone: () => _edit(false),
              ),
            ],
          ),
          ),
        ),
      ),
    );
  }
}

class _EditHint extends StatelessWidget {
  const _EditHint({required this.compact});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Row(
      children: [
        Icon(Icons.dashboard_customize_outlined, color: cs.primary),
        const SizedBox(width: Space.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.homeEditTitle, style: tt.titleLarge),
              Text(
                compact ? l10n.homeEditHintTouch : l10n.homeEditHint,
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Every tile removed: one way back.
class _NoTiles extends StatelessWidget {
  const _NoTiles({required this.onAdd});
  final VoidCallback onAdd;
  @override
  Widget build(BuildContext context) {
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.huge),
      child: Column(
        children: [
          Text(l10n.homeNoTiles, style: tt.titleMedium),
          const SizedBox(height: Space.md),
          FilledButton.tonalIcon(
            onPressed: onAdd,
            icon: const Icon(Icons.add_rounded),
            label: Text(l10n.homeAddModule),
          ),
        ],
      ),
    );
  }
}

/// The floating toolbar of editing (M3 floating toolbar), above the dock
/// on phones.
class _EditBar extends StatelessWidget {
  const _EditBar({
    required this.visible,
    required this.compact,
    required this.canAdd,
    required this.onAdd,
    required this.onNav,
    required this.onReset,
    required this.onDone,
  });
  final bool visible, compact, canAdd;
  final VoidCallback onAdd, onNav, onReset, onDone;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final bar = Material(
      color: cs.primaryContainer,
      elevation: 3,
      shadowColor: cs.shadow.withValues(alpha: 0.3),
      shape: const StadiumBorder(),
      child: Padding(
        padding: const EdgeInsets.all(Space.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            compact
                ? IconButton.filledTonal(
                    tooltip: l10n.homeAddModule,
                    onPressed: canAdd ? onAdd : null,
                    icon: const Icon(Icons.add_rounded),
                  )
                : FilledButton.tonalIcon(
                    onPressed: canAdd ? onAdd : null,
                    icon: const Icon(Icons.add_rounded),
                    label: Text(l10n.homeAddModule),
                  ),
            const SizedBox(width: Space.xs),
            IconButton(
              tooltip: compact ? l10n.navEditDock : l10n.navEditRail,
              color: cs.onPrimaryContainer,
              onPressed: onNav,
              icon: Icon(compact ? Icons.call_to_action_outlined : Icons.view_sidebar_outlined),
            ),
            IconButton(
              tooltip: l10n.layoutReset,
              color: cs.onPrimaryContainer,
              onPressed: onReset,
              icon: const Icon(Icons.restart_alt_rounded),
            ),
            const SizedBox(width: Space.xs),
            FilledButton.icon(
              onPressed: onDone,
              icon: const Icon(Icons.check_rounded),
              label: Text(l10n.commonFinished),
            ),
          ],
        ),
      ),
    );
    return Positioned(
      left: compact ? Space.md : 0,
      right: compact ? null : 0,
      bottom: MediaQuery.paddingOf(context).bottom + Space.lg,
      child: Align(
        alignment: compact ? Alignment.centerLeft : Alignment.center,
        child: IgnorePointer(
          ignoring: !visible,
          child: AnimatedSlide(
            offset: visible ? Offset.zero : const Offset(0, 1.6),
            duration: reduce ? Duration.zero : Motion.medium4,
            curve: visible ? Motion.emphasizedDecelerate : Motion.emphasizedAccelerate,
            child: AnimatedOpacity(
              opacity: visible ? 1 : 0,
              duration: reduce ? Duration.zero : Motion.medium2,
              child: bar,
            ),
          ),
        ),
      ),
    );
  }
}

/// The modules not on the dashboard, each with what it shows.
class _AddSheet extends StatelessWidget {
  const _AddSheet({required this.modules, required this.cols});
  final List<HomeModule> modules;
  final int cols;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.xl, Space.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.homeAddModule, style: tt.headlineSmall),
            const SizedBox(height: Space.md),
            if (modules.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.xl),
                child: Text(l10n.homeAllModulesShown, textAlign: TextAlign.center, style: tt.bodyMedium),
              )
            else
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: modules.length,
                  separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
                  itemBuilder: (context, i) {
                    final m = modules[i];
                    return Material(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(Corners.lg),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.pop(context, HomeTile(m, m.sizes.first)),
                        child: Padding(
                          padding: const EdgeInsets.all(Space.md),
                          child: Row(
                            children: [
                              CustomPaint(
                                size: const Size.square(44),
                                painter: _Shape(cs.secondaryContainer, i),
                                child: SizedBox.square(
                                  dimension: 44,
                                  child: Icon(m.icon, color: cs.onSecondaryContainer),
                                ),
                              ),
                              const SizedBox(width: Space.md),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(m.title, style: tt.titleSmall),
                                    Text(
                                      m.description,
                                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                                    ),
                                    const SizedBox(height: Space.sm),
                                    // Or added straight at one of its sizes.
                                    Wrap(
                                      spacing: Space.xs,
                                      runSpacing: Space.xs,
                                      children: [
                                        for (final size in m.sizes)
                                          if (size.w <= cols)
                                            Tooltip(
                                              message: size.form.label,
                                              child: Material(
                                                color: cs.surfaceContainerHighest,
                                                borderRadius: BorderRadius.circular(Corners.sm),
                                                clipBehavior: Clip.antiAlias,
                                                child: InkWell(
                                                  onTap: () => Navigator.pop(context, HomeTile(m, size)),
                                                  child: Padding(
                                                    padding: const EdgeInsets.all(Space.xs + 2),
                                                    child: SizeGlyph(size: size, cols: cols),
                                                  ),
                                                ),
                                              ),
                                            ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: Space.sm),
                              Icon(Icons.add_circle_outline_rounded, color: cs.primary),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Shape extends CustomPainter {
  _Shape(this.color, this.i);
  final Color color;
  final int i;
  static const _shapes = [OrganicShape.cookie6, OrganicShape.clover4, OrganicShape.cookie9, OrganicShape.sunny];
  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    shapePath(shapeRadii(_shapes[i % _shapes.length]), Offset.zero & size),
    Paint()..color = color,
  );
  @override
  bool shouldRepaint(_Shape o) => o.color != color || o.i != i;
}
