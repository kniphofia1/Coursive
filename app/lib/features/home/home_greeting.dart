import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/hitokoto.dart';
import '../../core/shell_navigation.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/organic_shapes.dart';
import '../../widgets/user_avatar.dart';
import '../notifications/notification_center.dart';
import '../profile/profile_dialog.dart';
import '../schedule/schedule_store.dart';
import 'home_layout.dart';
import 'home_tile_frame.dart';

String _greeting() {
  final h = DateTime.now().hour;
  if (h < 5) return l10n.homeGreetingNight;
  if (h < 11) return l10n.homeGreetingMorning;
  if (h < 13) return l10n.homeGreetingNoon;
  if (h < 18) return l10n.homeGreetingAfternoon;
  return l10n.homeGreetingEvening;
}

/// The user's avatar, the date and a greeting, on a primary-tinted tile
/// with a slow organic shape behind it: compact on a small square, in a row
/// on a strip (with today's schedule on a banner), and as a large headline
/// on a big tile.
class GreetingTile extends StatelessWidget {
  const GreetingTile({super.key, required this.form, this.onCustomize});
  final TileForm form;
  final VoidCallback? onCustomize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final now = DateTime.now();
    final name = userDisplayName(context);
    final date = Text(
      l10n.homeDate(now.month, now.day, weekdayNames[now.weekday - 1]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: tt.labelLarge?.copyWith(color: cs.primary, letterSpacing: 0.4),
    );
    Widget greeting(TextStyle? style, {bool withName = true}) => Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: name.isEmpty || !withName
                ? _greeting()
                : l10n.homeGreeting(_greeting()),
            style: TextStyle(
              color: cs.onPrimaryContainer.withValues(
                alpha: withName ? 0.72 : 1,
              ),
            ),
          ),
          if (withName) TextSpan(text: name),
        ],
      ),
      style: style?.copyWith(color: cs.onPrimaryContainer),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final buttons = [
      if (context.isCompact) const NotificationBell(),
      if (onCustomize != null)
        IconButton(
          tooltip: l10n.homeCustomize,
          color: cs.onPrimaryContainer,
          visualDensity: form == TileForm.small ? VisualDensity.compact : null,
          onPressed: onCustomize,
          icon: const Icon(Icons.dashboard_customize_outlined),
        ),
    ];
    return Material(
      color: cs.primaryContainer,
      borderRadius: BorderRadius.circular(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, c) {
          final big = form == TileForm.large || form == TileForm.hero;
          final body = switch (form) {
            TileForm.small => Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.md,
                Space.xs,
                Space.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _AvatarButton(size: 40),
                      const Spacer(),
                      ...buttons,
                    ],
                  ),
                  const Spacer(),
                  greeting(tt.titleMedium, withName: false),
                  date,
                ],
              ),
            ),
            _ when big => Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.xl,
                Space.lg,
                Space.sm,
                Space.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const _AvatarButton(size: 72),
                      const Spacer(),
                      ...buttons,
                    ],
                  ),
                  const Spacer(),
                  date,
                  const SizedBox(height: Space.xxs),
                  greeting(
                    c.maxWidth > 400 ? tt.displaySmall : tt.headlineMedium,
                  ),
                  const SizedBox(height: Space.md),
                  const _TodayLine(),
                ],
              ),
            ),
            _ => Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.md,
                Space.sm,
                Space.md,
              ),
              child: Row(
                children: [
                  _AvatarButton(size: c.maxWidth > 420 ? 64 : 52),
                  SizedBox(width: c.maxWidth > 420 ? Space.lg : Space.md),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        date,
                        const SizedBox(height: Space.xxs),
                        greeting(
                          c.maxWidth > 420 ? tt.headlineMedium : tt.titleLarge,
                        ),
                      ],
                    ),
                  ),
                  if (c.maxWidth > 640) ...[
                    const _TodayLine(),
                    const SizedBox(width: Space.sm),
                  ],
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: buttons,
                  ),
                ],
              ),
            ),
          };
          final shape = big ? c.maxWidth * 0.8 : c.maxHeight * 1.4;
          return Stack(
            children: [
              Positioned(
                right: big ? -shape * 0.3 : -c.maxHeight * 0.35,
                top: big ? null : -c.maxHeight * 0.3,
                bottom: big ? -shape * 0.35 : null,
                child: _Drift(
                  size: shape,
                  color: cs.primary.withValues(alpha: 0.1),
                ),
              ),
              Positioned.fill(child: body),
            ],
          );
        },
      ),
    );
  }
}

/// What today's schedule holds, as a pill that opens it.
class _TodayLine extends StatelessWidget {
  const _TodayLine();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final now = DateTime.now();
    final n = context
        .watch<ScheduleStore>()
        .upcoming()
        .where((it) => it.overdue || DateUtils.isSameDay(it.day, now))
        .length;
    return Material(
      color: cs.surface.withValues(alpha: 0.55),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => homeGo(Tabs.schedule),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.md,
            vertical: Space.xs + 2,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                n > 0
                    ? Icons.event_note_rounded
                    : Icons.event_available_rounded,
                size: 16,
                color: cs.primary,
              ),
              const SizedBox(width: Space.xs + 2),
              Text(
                n > 0 ? l10n.homeTodayDue(n) : l10n.homeTodayClear,
                style: tt.labelLarge?.copyWith(color: cs.onPrimaryContainer),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A large soft shape turning once a minute; still when motion is reduced.
class _Drift extends StatefulWidget {
  const _Drift({required this.size, required this.color});
  final double size;
  final Color color;
  @override
  State<_Drift> createState() => _DriftState();
}

class _DriftState extends State<_Drift> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 60),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    MediaQuery.disableAnimationsOf(context) ? _c.stop() : _c.repeat();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedBuilder(
      animation: _c,
      builder: (_, _) => CustomPaint(
        size: Size.square(widget.size),
        painter: HomeShapeFill(OrganicShape.cookie12, widget.color, _c.value),
      ),
    ),
  );
}

class _AvatarButton extends StatefulWidget {
  const _AvatarButton({required this.size});
  final double size;
  @override
  State<_AvatarButton> createState() => _AvatarButtonState();
}

class _AvatarButtonState extends State<_AvatarButton> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) => Tooltip(
    message: l10n.profileEdit,
    waitDuration: const Duration(milliseconds: 500),
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: () => showProfileDialog(context),
        child: AnimatedRotation(
          turns: _hover ? -0.02 : 0,
          duration: Motion.medium2,
          curve: Motion.emphasized,
          child: AnimatedScale(
            scale: _hover ? 1.06 : 1,
            duration: Motion.medium2,
            curve: Motion.emphasized,
            child: UserAvatar(size: widget.size),
          ),
        ),
      ),
    ),
  );
}

/// A line of 一言 beside an organic quote mark (tap it for another line; it
/// morphs while loading).
class HomeQuoteTile extends StatefulWidget {
  const HomeQuoteTile({
    super.key,
    required this.form,
    required this.categories,
  });
  final String categories;
  final TileForm form;
  @override
  State<HomeQuoteTile> createState() => _QuoteTileState();
}

class _QuoteTileState extends State<HomeQuoteTile>
    with SingleTickerProviderStateMixin {
  late Quote? _q = Hitokoto.current(widget.categories);
  bool _loading = false;
  bool _hover = false;
  late final _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  @override
  void initState() {
    super.initState();
    if (_q == null) {
      Hitokoto.cached(widget.categories).then((c) {
        if (mounted && _q == null && c != null) setState(() => _q = c);
      });
    }
    // _load reads MediaQuery, which is only available once mounted.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading) return;
    setState(() => _loading = true);
    if (!MediaQuery.disableAnimationsOf(context)) _spin.repeat();
    final q = await Hitokoto.get(
      types: widget.categories.split(''),
      refresh: refresh,
    );
    if (!mounted) return;
    // Let the mark finish its current cycle so it settles back to rest.
    _spin
        .animateTo(1, duration: _spin.duration! * (1 - _spin.value))
        .then((_) => _spin.value = 0);
    setState(() {
      _q = q;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final q = _q;
    // On a tall or large tile the line is set large under the mark.
    final column =
        widget.form == TileForm.tall || widget.form == TileForm.large;
    final mark = column ? 56.0 : 48.0;
    final markButton = Tooltip(
      message: l10n.homeNextQuote,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () => _load(refresh: true),
          child: AnimatedScale(
            scale: _hover ? 1.08 : 1,
            duration: Motion.medium2,
            curve: Motion.emphasized,
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: _hover ? 1 : 0),
              duration: Motion.long2,
              curve: Motion.emphasized,
              builder: (_, h, _) => AnimatedBuilder(
                animation: _spin,
                builder: (_, _) => CustomPaint(
                  size: Size.square(mark),
                  painter: _QuoteMarkPainter(
                    morph: math.max(h * 0.35, math.sin(_spin.value * math.pi)),
                    turn: _spin.value + h * 0.04,
                    fill: Color.lerp(
                      cs.tertiaryContainer,
                      cs.tertiary,
                      _loading ? 1 : h,
                    )!,
                  ),
                  child: SizedBox.square(
                    dimension: mark,
                    child: Icon(
                      Icons.format_quote_rounded,
                      size: mark / 2,
                      color: Color.lerp(
                        cs.onTertiaryContainer,
                        cs.onTertiary,
                        _loading ? 1 : h,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final style = column
        ? (widget.form == TileForm.large ? tt.headlineSmall : tt.titleLarge)
        : tt.titleMedium;
    final text = AnimatedSwitcher(
      duration: Motion.medium4,
      switchInCurve: Motion.emphasizedDecelerate,
      switchOutCurve: Motion.emphasizedAccelerate,
      transitionBuilder: (c, a) => FadeTransition(
        opacity: a,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, 0.12),
            end: Offset.zero,
          ).animate(a),
          child: c,
        ),
      ),
      layoutBuilder: (cur, prev) => Stack(
        alignment: column ? Alignment.bottomLeft : Alignment.centerLeft,
        children: [...prev, ?cur],
      ),
      child: q == null
          ? const SizedBox(key: ValueKey(''))
          : Column(
              key: ValueKey(q.text),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    q.text,
                    maxLines: column ? 6 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: style?.copyWith(
                      fontWeight: FontWeight.w400,
                      color: cs.onSurface,
                      height: column ? 1.35 : 1.45,
                    ),
                  ),
                ),
                if (q.source.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: Space.xs),
                    child: Text(
                      q.source,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
    );
    return Material(
      color: cs.surfaceContainerLow,
      borderRadius: BorderRadius.circular(Corners.xl),
      clipBehavior: Clip.antiAlias,
      child: column
          ? Stack(
              children: [
                // A large faint quote shape behind the words.
                Positioned(
                  right: -48,
                  bottom: -56,
                  child: IgnorePointer(
                    child: CustomPaint(
                      size: const Size.square(180),
                      painter: HomeShapeFill(
                        OrganicShape.softBurst,
                        cs.tertiary.withValues(alpha: 0.07),
                        0.05,
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(Space.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(alignment: Alignment.centerLeft, child: markButton),
                      const SizedBox(height: Space.md),
                      Expanded(child: text),
                    ],
                  ),
                ),
              ],
            )
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.lg,
                Space.md,
                Space.lg,
                Space.md,
              ),
              child: Row(
                children: [
                  markButton,
                  const SizedBox(width: Space.lg),
                  Expanded(child: text),
                ],
              ),
            ),
    );
  }
}

class _QuoteMarkPainter extends CustomPainter {
  _QuoteMarkPainter({
    required this.morph,
    required this.turn,
    required this.fill,
  });
  final double morph, turn;
  final Color fill;
  @override
  void paint(Canvas canvas, Size size) {
    final radii = morphRadii(
      OrganicShape.cookie6,
      OrganicShape.softBurst,
      morph.clamp(0.0, 1.0),
    );
    canvas.drawPath(
      shapePath(radii, Offset.zero & size, rotation: turn * math.pi * 2 / 3),
      Paint()..color = fill,
    );
  }

  @override
  bool shouldRepaint(_QuoteMarkPainter o) =>
      o.morph != morph || o.turn != turn || o.fill != fill;
}

/// Recently played lectures: the last one filling a small square, a row of
/// them on a strip, frames on a large tile, and on a hero the last one large
/// beside the ones before it.
