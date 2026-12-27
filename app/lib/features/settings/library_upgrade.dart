import '../../core/api.dart' show errorText;
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/android_bridge.dart';
import '../../core/app_state.dart';
import '../../l10n/l10n.dart';
import '../../theme/glass.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/loading.dart';
import '../../widgets/organic_shapes.dart';
import '../../widgets/states.dart';
import '../../widgets/wavy_progress.dart';
import 'upgrade_progress_ring.dart';

String _stage(Object? stage) => switch (stage) {
  'files' => l10n.upgradeFiles,
  'canvases' => l10n.upgradeBoards,
  'verifying' || 'verified' || 'verify' => l10n.upgradeVerify,
  'quiescing' || 'draining' => l10n.upgradeQuiesce,
  'probe' || 'inventory' => l10n.upgradeInspect,
  'rolled_back' => l10n.upgradeFailed,
  _ => l10n.upgradeOpening,
};

/// The five steps the user sees; daemon stages fold into them.
enum _Step { inspect, boards, files, verify, open }

_Step _stepOf(Object? stage) => switch (stage) {
  'probe' || 'inventory' || 'quiescing' || 'draining' => _Step.inspect,
  'canvases' => _Step.boards,
  'files' => _Step.files,
  'verifying' || 'verified' || 'verify' => _Step.verify,
  _ => _Step.open,
};

extension on _Step {
  String get label => switch (this) {
    _Step.inspect => l10n.upgradeStepInspect,
    _Step.boards => l10n.upgradeStepBoards,
    _Step.files => l10n.upgradeStepFiles,
    _Step.verify => l10n.upgradeStepVerify,
    _Step.open => l10n.upgradeStepOpen,
  };

  // Share of the whole upgrade, roughly by time spent: files dominate.
  (double, double) get span => switch (this) {
    _Step.inspect => (0, .04),
    _Step.boards => (.04, .24),
    _Step.files => (.24, .82),
    _Step.verify => (.82, .92),
    _Step.open => (.92, 1),
  };

  OrganicShape get shape => switch (this) {
    _Step.inspect => OrganicShape.cookie9,
    _Step.boards => OrganicShape.clover4,
    _Step.files => OrganicShape.cookie6,
    _Step.verify => OrganicShape.softBurst,
    _Step.open => OrganicShape.flower,
  };
}

bool _failed(Map<String, dynamic> status) => status['state'] == 'failed';

/// Overall progress of [status] from 0 to 1, weighted across the steps.
double upgradeFraction(Map<String, dynamic> status) {
  final step = _stepOf(status['stage']);
  final total = status['total'] as int? ?? 0;
  final done = status['done'] as int? ?? 0;
  final (from, to) = step.span;
  final within = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
  return from + (to - from) * within;
}

/// Upgrade progress from [AppState]: a full page while the library opens for
/// the first time, a panel over the frozen app while an import switches
/// libraries, or a few lines in settings ([compact]).
class LibraryProgress extends StatelessWidget {
  const LibraryProgress({super.key, this.compact = false, this.overlay = false});
  final bool compact, overlay;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return LibraryUpgradeView(
      status: app.upgrade,
      mode: compact
          ? UpgradeViewMode.compact
          : overlay
          ? UpgradeViewMode.overlay
          : UpgradeViewMode.page,
      onRetry: () => app.api.importLibrary(''),
    );
  }
}

enum UpgradeViewMode { page, overlay, compact }

/// Renders one upgrade [status] as reported by the daemon.
class LibraryUpgradeView extends StatefulWidget {
  const LibraryUpgradeView({
    super.key,
    required this.status,
    this.mode = UpgradeViewMode.page,
    this.onRetry,
  });
  final Map<String, dynamic> status;
  final UpgradeViewMode mode;
  final Future<Object?> Function()? onRetry;

  @override
  State<LibraryUpgradeView> createState() => _LibraryUpgradeViewState();
}

class _LibraryUpgradeViewState extends State<LibraryUpgradeView> {
  // Progress never runs backwards within one operation, even when a stage
  // reports again from zero.
  double _shown = 0;
  Object? _operation;

  @override
  void initState() {
    super.initState();
    _track();
  }

  @override
  void didUpdateWidget(LibraryUpgradeView old) {
    super.didUpdateWidget(old);
    _track();
  }

  void _track() {
    final op = widget.status['operationId'];
    if (op != _operation) {
      _operation = op;
      _shown = 0;
    }
    _shown = math.max(_shown, upgradeFraction(widget.status));
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.status;
    if (widget.mode == UpgradeViewMode.compact) {
      return _CompactProgress(status: status, onRetry: widget.onRetry);
    }
    final failed = _failed(status);
    final duration = Motion.durationOf(context, Motion.long2);
    final panel = GlassSurface(
      depth: GlassDepth.panel,
      radius: Corners.xxl,
      padding: const EdgeInsets.fromLTRB(Space.xxl, Space.xxl, Space.xxl, Space.xl),
      child: _Resize(
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: duration,
          switchInCurve: Motion.emphasizedDecelerate,
          switchOutCurve: Motion.emphasizedAccelerate,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: ScaleTransition(scale: Tween(begin: .96, end: 1.0).animate(a), child: child),
          ),
          child: failed
              ? _FailurePanel(key: const ValueKey('failed'), status: status, onRetry: widget.onRetry)
              : _ProgressPanel(
                  key: const ValueKey('progress'),
                  status: status,
                  fraction: _shown,
                  import: widget.mode == UpgradeViewMode.overlay,
                ),
        ),
      ),
    );
    final content = Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.xl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: _Entrance(child: panel),
        ),
      ),
    );
    if (widget.mode == UpgradeViewMode.overlay) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _Entrance(
            scale: false,
            child: ColoredBox(color: Theme.of(context).colorScheme.scrim.withValues(alpha: .32)),
          ),
          SafeArea(child: content),
        ],
      );
    }
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          _AmbientField(progress: failed ? null : _shown),
          SafeArea(child: content),
        ],
      ),
    );
  }
}

/// Fades and settles its child in once, when it first appears.
class _Entrance extends StatelessWidget {
  const _Entrance({required this.child, this.scale = true});
  final Widget child;
  final bool scale;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Motion.durationOf(context, Motion.long4),
    curve: Motion.emphasizedDecelerate,
    builder: (_, t, child) => Opacity(
      opacity: t,
      child: scale
          ? Transform.translate(
              offset: Offset(0, (1 - t) * Space.xl),
              child: Transform.scale(scale: .94 + .06 * t, child: child),
            )
          : child,
    ),
    child: child,
  );
}

class _ProgressPanel extends StatelessWidget {
  const _ProgressPanel({super.key, required this.status, required this.fraction, required this.import});
  final Map<String, dynamic> status;
  final double fraction;
  final bool import;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final step = _stepOf(status['stage']);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        UpgradeProgressRing(shape: step.shape, fraction: fraction),
        const SizedBox(height: Space.xl),
        Text(
          import ? l10n.upgradeImportTitle : l10n.upgradeTitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(color: cs.onSurface),
        ),
        const SizedBox(height: Space.sm),
        Text(
          l10n.upgradeHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: Space.xl),
        _Steps(status: status, current: step),
        const SizedBox(height: Space.lg),
        _SafetyNote(),
      ],
    );
  }
}

class _Steps extends StatelessWidget {
  const _Steps({required this.status, required this.current});
  final Map<String, dynamic> status;
  final _Step current;

  @override
  Widget build(BuildContext context) {
    const steps = _Step.values;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final s in steps)
          _StepRow(
            step: s,
            state: s.index < current.index
                ? _RowState.done
                : s == current
                ? _RowState.active
                : _RowState.pending,
            last: s == steps.last,
            status: status,
          ),
      ],
    );
  }
}

enum _RowState { done, active, pending }

class _StepRow extends StatelessWidget {
  const _StepRow({required this.step, required this.state, required this.last, required this.status});
  final _Step step;
  final _RowState state;
  final bool last;
  final Map<String, dynamic> status;

  static const _dot = 28.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final duration = Motion.durationOf(context, Motion.medium4);
    final active = state == _RowState.active;
    final total = status['total'] as int? ?? 0;
    final done = status['done'] as int? ?? 0;
    // Switching counts internal phases rather than user files; placeholder
    // verifying (0/1) carries no real file count either.
    final (value, count) = switch (step) {
      _Step.boards || _Step.files when total > 0 => ((done / total).clamp(0.0, 1.0), '$done / $total'),
      _Step.verify when status['stage'] == 'verified' && total > 0 => (1.0, l10n.upgradeItemCount(total)),
      _Step.verify when total > 1 && done > 0 => ((done / total).clamp(0.0, 1.0), '$done / $total'),
      _Step.verify when total > 1 => (null, l10n.upgradeItemCount(total)),
      _Step.verify when total == 1 && status['stage'] != 'verifying' => (done > 0 ? 1.0 : null, l10n.upgradeItemCount(total)),
      _ => (null, null),
    };
    final indicator = AnimatedSwitcher(
      duration: duration,
      transitionBuilder: (child, a) => ScaleTransition(scale: a, child: child),
      child: switch (state) {
        _RowState.done => Container(
          key: const ValueKey('done'),
          width: _dot,
          height: _dot,
          decoration: BoxDecoration(color: cs.primary, shape: BoxShape.circle),
          child: Icon(Icons.check_rounded, size: 18, color: cs.onPrimary),
        ),
        _RowState.active => const ExpressiveLoader(key: ValueKey('active'), size: _dot, contained: true),
        _RowState.pending => Container(
          key: const ValueKey('pending'),
          width: _dot,
          height: _dot,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: cs.outlineVariant, width: 1.5),
          ),
          child: Text(
            '${step.index + 1}',
            style: theme.textTheme.labelMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
        ),
      },
    );
    final label = AnimatedDefaultTextStyle(
      duration: duration,
      curve: Motion.emphasized,
      style: (active ? theme.textTheme.titleSmall : theme.textTheme.bodyMedium)!.copyWith(
        color: switch (state) {
          _RowState.active => cs.onSurface,
          _RowState.done => cs.onSurfaceVariant,
          _RowState.pending => cs.onSurfaceVariant.withValues(alpha: .62),
        },
      ),
      child: Semantics(liveRegion: active, child: Text(step.label)),
    );
    final detail = !active
        ? const SizedBox(width: double.infinity)
        : Padding(
            padding: const EdgeInsets.only(top: Space.xs, bottom: Space.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (status['stage'] case 'quiescing' || 'draining') ...[
                  Text(_stage(status['stage']), style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                  const SizedBox(height: Space.sm),
                ] else
                  const SizedBox(height: Space.xs),
                Row(
                  children: [
                    Expanded(child: WavyProgress(value: value, semanticsLabel: step.label)),
                    if (count != null) ...[
                      const SizedBox(width: Space.md),
                      Text(
                        count,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );
    // The connector is positioned rather than measured: an expanding or
    // collapsing detail must not wait on intrinsic sizes.
    return Stack(
      children: [
        if (!last)
          PositionedDirectional(
            start: _dot / 2 - 1,
            top: _dot + Space.xs - 1,
            bottom: Space.xs - 1,
            child: AnimatedContainer(
              duration: duration,
              curve: Motion.emphasized,
              width: 2,
              decoration: BoxDecoration(
                color: state == _RowState.done ? cs.primary : cs.outlineVariant,
                borderRadius: BorderRadius.circular(Corners.full),
              ),
            ),
          ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox.square(dimension: _dot, child: indicator),
            const SizedBox(width: Space.md),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(bottom: last ? 0 : Space.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(height: _dot, child: Align(alignment: AlignmentDirectional.centerStart, child: label)),
                    _Resize(
                      alignment: AlignmentDirectional.topStart,
                      child: detail,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Animates [child]'s size changes. With motion off it takes the new size at
/// once: a zero-length AnimatedSize would relayout itself inside its own layout.
class _Resize extends StatelessWidget {
  const _Resize({required this.alignment, required this.child});
  final AlignmentGeometry alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = Motion.durationOf(context, Motion.long2);
    if (duration == Duration.zero) return child;
    return AnimatedSize(duration: duration, curve: Motion.emphasized, alignment: alignment, child: child);
  }
}

class _SafetyNote extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.sm + Space.xxs),
      decoration: BoxDecoration(
        color: cs.tertiaryContainer.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(Corners.lg),
      ),
      child: Row(
        children: [
          Icon(Icons.verified_user_rounded, size: 18, color: cs.onTertiaryContainer),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(
              l10n.upgradeSafe,
              style: theme.textTheme.bodySmall?.copyWith(color: cs.onTertiaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _FailurePanel extends StatefulWidget {
  const _FailurePanel({super.key, required this.status, this.onRetry});
  final Map<String, dynamic> status;
  final Future<Object?> Function()? onRetry;

  @override
  State<_FailurePanel> createState() => _FailurePanelState();
}

class _FailurePanelState extends State<_FailurePanel> {
  bool _open = false, _retrying = false;

  Future<void> _retry() async {
    setState(() => _retrying = true);
    try {
      await widget.onRetry!();
    } catch (e) {
      if (mounted) showToast(context, errorText(e), kind: ToastKind.error);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final error = '${widget.status['error'] ?? ''}';
    final duration = Motion.durationOf(context, Motion.medium4);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 104,
          child: CustomPaint(
            painter: _ShapeFill(OrganicShape.puffy, cs.errorContainer),
            child: Icon(Icons.priority_high_rounded, size: 40, color: cs.onErrorContainer),
          ),
        ),
        const SizedBox(height: Space.xl),
        Text(
          l10n.upgradeFailedTitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall?.copyWith(color: cs.onSurface),
        ),
        const SizedBox(height: Space.sm),
        Text(
          l10n.upgradeFailedBody,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
        ),
        if (error.isNotEmpty) ...[
          const SizedBox(height: Space.lg),
          TextButton.icon(
            onPressed: () => setState(() => _open = !_open),
            icon: AnimatedRotation(
              turns: _open ? .5 : 0,
              duration: duration,
              curve: Motion.emphasized,
              child: const Icon(Icons.expand_more_rounded),
            ),
            label: Text(l10n.upgradeDetails),
          ),
          _Resize(
            alignment: Alignment.topCenter,
            child: !_open
                ? const SizedBox(width: double.infinity)
                : Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 180),
                    margin: const EdgeInsets.only(top: Space.xs),
                    padding: const EdgeInsets.all(Space.md),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHighest.withValues(alpha: .7),
                      borderRadius: BorderRadius.circular(Corners.md),
                    ),
                    child: SingleChildScrollView(
                      child: SelectableText(
                        error,
                        style: theme.textTheme.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.5),
                      ),
                    ),
                  ),
          ),
        ],
        const SizedBox(height: Space.xl),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            if (error.isNotEmpty)
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: error));
                  if (context.mounted) showToast(context, l10n.commonCopied, kind: ToastKind.success);
                },
                icon: const Icon(Icons.content_copy_rounded),
                label: Text(l10n.upgradeCopyError),
              ),
            if (widget.onRetry != null)
              FilledButton.icon(
                onPressed: _retrying ? null : _retry,
                icon: const Icon(Icons.restart_alt_rounded),
                label: Text(l10n.upgradeRetry),
              ),
          ],
        ),
      ],
    );
  }
}

class _ShapeFill extends CustomPainter {
  _ShapeFill(this.shape, this.color);
  final OrganicShape shape;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(shapePath(shapeRadii(shape), Offset.zero & size), Paint()..color = color);

  @override
  bool shouldRepaint(_ShapeFill o) => o.shape != shape || o.color != color;
}

/// Large soft shapes drifting behind the glass panel; they breathe between
/// two forms and gather toward the centre as the upgrade nears its end.
class _AmbientField extends StatefulWidget {
  const _AmbientField({this.progress});
  final double? progress;

  @override
  State<_AmbientField> createState() => _AmbientFieldState();
}

class _AmbientFieldState extends State<_AmbientField> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 48));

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
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final dark = cs.brightness == Brightness.dark;
    final failed = widget.progress == null;
    final a = dark ? .42 : .7;
    final colors = [
      for (final c in failed
          ? [Color.lerp(cs.secondaryContainer, cs.errorContainer, .45)!, cs.secondaryContainer, cs.surfaceContainerHighest, cs.surfaceContainerHighest]
          : [cs.primaryContainer, cs.tertiaryContainer, cs.secondaryContainer, cs.tertiaryContainer])
        c.withValues(alpha: a),
    ];
    return ColoredBox(
      color: cs.surface,
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: widget.progress ?? 0),
          duration: Motion.durationOf(context, const Duration(milliseconds: 1200)),
          curve: Motion.emphasized,
          builder: (_, p, _) => CustomPaint(
            painter: _AmbientPainter(_c, colors, p),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _AmbientPainter extends CustomPainter {
  _AmbientPainter(this.t, this.colors, this.progress) : super(repaint: t);
  final Animation<double> t;
  final List<Color> colors;
  final double progress;

  // (shape a, shape b, anchor, size as a share of the short side, phase)
  static const _blobs = [
    (OrganicShape.cookie12, OrganicShape.flower, Offset(.1, .14), .62, 0.0),
    (OrganicShape.puffy, OrganicShape.clover8, Offset(.92, .88), .72, .33),
    (OrganicShape.softBurst, OrganicShape.cookie7, Offset(.88, .14), .3, .66),
    (OrganicShape.clover4, OrganicShape.cookie9, Offset(.1, .86), .26, .5),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final turn = t.value * 2 * math.pi;
    for (var i = 0; i < _blobs.length; i++) {
      final (a, b, anchor, scale, phase) = _blobs[i];
      final p = turn + phase * 2 * math.pi;
      final drift = Offset(math.cos(p), math.sin(p * 2) / 2) * s * .04;
      final home = Offset(anchor.dx * size.width, anchor.dy * size.height);
      final centre = Offset.lerp(home, size.center(Offset.zero), progress * .18)! + drift;
      final r = s * scale / 2 * (1 + .06 * math.sin(p));
      final breathe = (1 - math.cos(p)) / 2;
      canvas.drawPath(
        shapePath(morphRadii(a, b, breathe), Rect.fromCircle(center: centre, radius: r), rotation: p / 3 * (i.isEven ? 1 : -1)),
        Paint()..color = colors[i],
      );
    }
  }

  @override
  bool shouldRepaint(_AmbientPainter o) => o.progress != progress || !listEquals(o.colors, colors);
}

class _CompactProgress extends StatelessWidget {
  const _CompactProgress({required this.status, this.onRetry});
  final Map<String, dynamic> status;
  final Future<Object?> Function()? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final total = status['total'] as int? ?? 0;
    final done = status['done'] as int? ?? 0;
    final error = status['error'];
    if (error != null) {
      return Container(
        margin: const EdgeInsets.only(top: Space.sm),
        padding: const EdgeInsets.all(Space.md),
        decoration: BoxDecoration(color: cs.errorContainer, borderRadius: BorderRadius.circular(Corners.lg)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, size: 20, color: cs.onErrorContainer),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l10n.upgradeFailed, style: theme.textTheme.titleSmall?.copyWith(color: cs.onErrorContainer)),
                  const SizedBox(height: Space.xs),
                  SelectableText(
                    errorText(error),
                    style: theme.textTheme.bodySmall?.copyWith(color: cs.onErrorContainer),
                  ),
                  if (_failed(status) && onRetry != null)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(foregroundColor: cs.onErrorContainer),
                        onPressed: () async {
                          try {
                            await onRetry!();
                          } catch (e) {
                            if (context.mounted) _notice(context, e);
                          }
                        },
                        icon: const Icon(Icons.restart_alt_rounded),
                        label: Text(l10n.upgradeRetry),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: Space.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const ExpressiveLoader(size: 24),
              const SizedBox(width: Space.sm),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(_stage(status['stage']), style: theme.textTheme.titleSmall),
                ),
              ),
              if (total > 0)
                Text(
                  '$done / $total',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: cs.onSurfaceVariant,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
          const SizedBox(height: Space.sm),
          WavyProgress(value: total > 0 ? (done / total).clamp(0.0, 1.0) : null),
        ],
      ),
    );
  }
}

String _repairText(Map repair) => switch (repair['kind']) {
  'course_merged' => l10n.upgradeRepairCourse('${repair['path']}'),
  'links_redirected' => l10n.upgradeRepairLinks(
    repair['count'] as int? ?? 0,
    switch (repair['missing']) {
      'slide' => l10n.upgradeMissingSlide,
      'lecture' => l10n.upgradeMissingLecture,
      'courseware' => l10n.upgradeMissingCourseware,
      'course' => l10n.upgradeMissingCourse,
      'note' => l10n.upgradeMissingNote,
      'canvas' => l10n.upgradeMissingCanvas,
      'link' => l10n.upgradeMissingLink,
      _ => l10n.upgradeMissingFile,
    },
  ),
  'canvas_preserved' => l10n.upgradeRepairCanvas('${repair['path']}'),
  'conversations_detached' => l10n.upgradeRepairDetached(repair['count'] as int? ?? 0),
  'records_preserved' => l10n.upgradeRepairPreserved(repair['count'] as int? ?? 0),
  'records_verbatim' => l10n.upgradeRepairVerbatim(repair['count'] as int? ?? 0),
  _ => '${repair['kind']}',
};

/// What the last upgrade fixed in the old library, shown while its backup
/// is retained or until the user dismisses it.
class UpgradeRepairs extends StatelessWidget {
  const UpgradeRepairs({super.key, required this.repairs, this.onDismiss});
  final List repairs;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final style = theme.textTheme.bodySmall?.copyWith(color: cs.onTertiaryContainer);
    return Container(
      margin: const EdgeInsets.only(top: Space.sm),
      padding: const EdgeInsets.all(Space.md),
      decoration: BoxDecoration(color: cs.tertiaryContainer, borderRadius: BorderRadius.circular(Corners.lg)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.auto_fix_high_rounded, size: 20, color: cs.onTertiaryContainer),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.upgradeRepaired(repairs.length),
                  style: theme.textTheme.titleSmall?.copyWith(color: cs.onTertiaryContainer),
                ),
                for (final r in repairs.whereType<Map>()) ...[
                  const SizedBox(height: Space.xs),
                  Text('· ${_repairText(r)}', style: style),
                ],
              ],
            ),
          ),
          if (onDismiss != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              iconSize: 18,
              tooltip: l10n.commonClose,
              color: cs.onTertiaryContainer,
              onPressed: onDismiss,
              icon: const Icon(Icons.close_rounded),
            ),
        ],
      ),
    );
  }
}

void _notice(BuildContext context, Object e) => showToast(context, errorText(e), kind: ToastKind.error);

class LibraryUpgradeActions extends StatefulWidget {
  const LibraryUpgradeActions({super.key, this.onboarding = false});
  final bool onboarding;
  @override
  State<LibraryUpgradeActions> createState() => _LibraryUpgradeActionsState();
}

class _LibraryUpgradeActionsState extends State<LibraryUpgradeActions> {
  bool _working = false;
  String? _dismissedRepairs;
  Future<bool> _confirm(String title, String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(title),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _run({bool clean = false}) async {
    if (_working) return;
    setState(() => _working = true);
    final app = context.read<AppState>();
    final client = app.api;
    String? staged;
    try {
      if (clean) {
        if (await _confirm(l10n.upgradeClean, l10n.upgradeDeletePrompt)) {
          await client.cleanupLibraryBackup();
        }
        return;
      }
      String? source;
      if (Platform.isAndroid) {
        app.setImporting(true);
        source = staged = await AndroidBridge.pickLegacyLibrary();
      } else {
        source = await getDirectoryPath(confirmButtonText: l10n.upgradeImport);
      }
      if (source == null || !mounted) return;
      final report = await client.preflightLibrary(source);
      if (!mounted || app.api != client) return;
      if (!await _confirm(
        l10n.upgradeImport,
        '${l10n.upgradeItemCount(report['files'])}\n\n${l10n.upgradeConfirm}',
      )) {
        return;
      }
      if (!mounted || app.api != client) return;
      if (staged == null) {
        await client.importLibrary(source);
      } else {
        // The application owns the lease from here, even if the route closes.
        staged = null;
        await app.importStagedLibrary(source);
      }
    } catch (e) {
      if (mounted) _notice(context, e);
    } finally {
      if (Platform.isAndroid && !clean) {
        if (staged != null) await app.releaseStagedLibrary(staged);
        app.setImporting(false);
      }
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState?>();
    if (app == null || !app.connected || Platform.isIOS) {
      return const SizedBox.shrink();
    }
    final status = app.upgrade;
    final running = status['state'] == 'upgrading' || app.frozen;
    final busy = _working || running || status['state'] == 'cleaning';
    final prefs = context.watch<UiPrefs?>();
    final repairs = status['repairs'] is List ? status['repairs'] as List : const [];
    final repairsKey = repairs.isEmpty ? null : jsonEncode({'libraryId': app.session.libraryId, 'repairs': repairs});
    final repairsDismissed = repairsKey != null && (prefs?.dismissedUpgradeRepairs ?? _dismissedRepairs) == repairsKey;
    final action = TextButton.icon(
      icon: const Icon(Icons.drive_folder_upload_outlined),
      label: Text(_working ? l10n.upgradeInspect : l10n.upgradeImport),
      onPressed: busy ? null : _run,
    );
    if (widget.onboarding && !running && status['error'] == null) return action;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          action,
          if (running || status['error'] != null)
            const LibraryProgress(compact: true),
          if (!running && repairs.isNotEmpty && !repairsDismissed && !widget.onboarding)
            UpgradeRepairs(
              repairs: repairs,
              onDismiss: () {
                if (prefs != null) {
                  prefs.update((p) => p.dismissedUpgradeRepairs = repairsKey);
                } else {
                  setState(() => _dismissedRepairs = repairsKey);
                }
              },
            ),
          if (status['backup'] == true && !widget.onboarding)
            TextButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: Text(l10n.upgradeClean),
              onPressed: busy ? null : () => _run(clean: true),
            ),
        ],
      ),
    );
  }
}
