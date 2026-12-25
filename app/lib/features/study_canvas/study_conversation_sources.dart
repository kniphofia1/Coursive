import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'reading_glow.dart';

IconData _sourceIcon(Map source) => switch ('${source['kind']}') {
  'video' => Icons.smart_display_outlined,
  'ink' => Icons.gesture_rounded,
  'image' || 'region' || 'visual' => Icons.crop_rounded,
  'text' || 'note' => Icons.notes_rounded,
  _ => Icons.description_outlined,
};

/// What the agent is doing now, from the last step of its trace.
String stepLabel(Map? live, List sources) {
  final trace = live?['trace'] as List? ?? const [];
  if (trace.isEmpty) return l10n.studyAgentPreparing;
  final step = trace.last as Map;
  final id = '${step['source_id'] ?? ''}';
  final source = sources.cast<Map>().where((s) => '${s['id']}' == id).firstOrNull;
  final label = '${source?['label'] ?? ''}';
  switch ('${step['tool']}') {
    case 'search_course_materials':
      return l10n.studyAgentSearchingCourse;
    case 'read_course_source':
      return l10n.studyAgentReadingCourse;
    case 'inspect_snapshot':
      return l10n.studyAgentLookingShot;
    case 'validate_citations':
      return l10n.studyAgentCheckingQuotes;
  }
  if (label.isEmpty) {
    return step['tool'] == 'get_canvas_context' ? l10n.studyAgentLookingAround : l10n.studyAgentThinking;
  }
  return switch ('${step['tool']}') {
    'get_video_context' => l10n.studyAgentListening(label),
    'prepare_video_clip' => l10n.studyAgentTranscribing(label),
    'inspect_canvas_region' => l10n.studyAgentLooking(label),
    _ => l10n.studyAgentReading(label),
  };
}

/// The card ids the agent is reading right now.
Set<String> readingNow(Map? live, List sources) {
  final trace = live?['trace'] as List? ?? const [];
  if (trace.isEmpty || '${(trace.last as Map)['status']}' != 'running') {
    return const {};
  }
  final id = '${(trace.last as Map)['source_id'] ?? ''}';
  return {
    for (final s in sources.cast<Map>())
      if ('${s['id']}' == id && (s['anchor'] as Map?)?['objectId'] != null)
        '${(s['anchor'] as Map)['objectId']}',
  };
}

/// The stage: header, conversation and composer at the bottom centre, with
/// the threads to bound cards painted behind them.
class CanvasSourceTray extends StatefulWidget {
  const CanvasSourceTray({
    super.key,
    required this.sources,
    required this.loading,
    required this.reading,
    required this.build,
    required this.trailing,
  });

  final List<Map> sources;
  final bool loading;

  /// Card ids being read now.
  final Set<String> reading;
  final Widget Function(Map source, {required bool row}) build;
  final List<Widget> trailing;

  @override
  State<CanvasSourceTray> createState() => _SourceTrayState();
}

class _SourceTrayState extends State<CanvasSourceTray> {
  bool _open = false;
  bool _folded = false;

  bool _isReading(Map s) => widget.reading.contains('${(s['anchor'] as Map?)?['objectId']}');

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final sources = widget.sources;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 36,
          child: Row(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final scaler = MediaQuery.textScalerOf(context);
                    final tt = Theme.of(context).textTheme;
                    final needed = sources.fold<double>(
                      0,
                      (w, s) => w + CanvasSourcePill.width(s, tt, scaler) + Space.xs,
                    );
                    // One material never folds; its name gives way instead.
                    final folded = sources.length > 1 && needed > box.maxWidth - Space.xs * 2;
                    if (folded != _folded) {
                      // Layout decides; the list follows on the next frame.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (!mounted) return;
                        setState(() {
                          _folded = folded;
                          if (!folded) _open = false;
                        });
                      });
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                      child: Row(
                        children: [
                          if (folded)
                            Flexible(
                              child: _TraySummary(
                                sources: sources,
                                reading: sources.where(_isReading).firstOrNull,
                                open: _open,
                                onTap: () => setState(() => _open = !_open),
                              ),
                            )
                          else
                            for (final s in sources)
                              Flexible(
                                child: Padding(
                                  padding: const EdgeInsetsDirectional.only(end: Space.xs),
                                  child: widget.build(s, row: false),
                                ),
                              ),
                          if (widget.loading)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: Space.xs),
                              child: SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              ...widget.trailing,
            ],
          ),
        ),
        AnimatedSize(
          duration: Motion.durationOf(context, Motion.medium2),
          curve: Motion.emphasized,
          alignment: Alignment.topCenter,
          child: _open && _folded
              ? Container(
                  key: const ValueKey('study-source-list'),
                  margin: const EdgeInsets.only(top: Space.xs),
                  decoration: BoxDecoration(
                    color: cs.onSurface.withValues(alpha: .04),
                    borderRadius: BorderRadius.circular(Corners.md),
                  ),
                  constraints: const BoxConstraints(maxHeight: 4.5 * 40),
                  child: Scrollbar(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: Space.xs),
                      children: [for (final s in sources) widget.build(s, row: true)],
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}

/// The folded tray: the first materials' icons, how many there are, or
/// the one being read, and a chevron for the list.
class _TraySummary extends StatelessWidget {
  const _TraySummary({required this.sources, required this.reading, required this.open, required this.onTap});

  final List<Map> sources;
  final Map? reading;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final shown = sources.take(3).toList();
    final label = reading == null
        ? l10n.studySourcesCount(sources.length)
        : l10n.studySourcesReading('${reading!['label']}');
    return Tooltip(
      message: open ? l10n.studySourcesHide : l10n.studySourcesShow,
      child: ReadingGlow(
        active: reading != null,
        child: Material(
          key: const ValueKey('study-source-summary'),
          color: open ? cs.secondaryContainer : cs.onSurface.withValues(alpha: .06),
          shape: const StadiumBorder(),
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(Space.xs, Space.xs, Space.sm, Space.xs),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Overlapping discs, like a stack of cards seen edge on.
                  SizedBox(
                    width: 20.0 + 12 * (shown.length - 1),
                    height: 22,
                    child: Stack(
                      children: [
                        for (final (i, s) in shown.indexed)
                          PositionedDirectional(
                            start: 12.0 * i,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: cs.surfaceContainerHighest,
                                border: Border.all(color: cs.surface, width: 1.5),
                              ),
                              child: Icon(_sourceIcon(s), size: 12, color: cs.onSurfaceVariant),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    child: ReadingShimmer(
                      active: reading != null,
                      color: cs.onSurface,
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelMedium?.copyWith(color: cs.onSurface),
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.xxs),
                  AnimatedRotation(
                    turns: open ? .5 : 0,
                    duration: Motion.durationOf(context, Motion.short4),
                    curve: Motion.standard,
                    child: Icon(Icons.expand_more_rounded, size: 18, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A bound material in the opened list: the whole name, its range, whether
/// it is being read, and a remove button that is always reachable.
class CanvasSourceRow extends StatelessWidget {
  const CanvasSourceRow({
    super.key,
    required this.source,
    required this.reading,
    required this.onFocus,
    required this.onHover,
    this.onRemove,
    this.onEditTime,
  });

  final Map source;
  final bool reading;
  final VoidCallback onFocus;
  final ValueChanged<bool> onHover;
  final VoidCallback? onRemove, onEditTime;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final detail = CanvasSourcePill.detail(source);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.xxs),
      child: ReadingGlow(
        active: reading,
        radius: Corners.sm,
        halo: 4,
        child: MouseRegion(
          onEnter: (_) => onHover(true),
          onExit: (_) => onHover(false),
          child: Material(
            key: ValueKey('study-source-row-${source['id']}'),
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(Corners.sm),
              onTap: onFocus,
              child: SizedBox(
                height: 36,
                child: Row(
                  children: [
                    const SizedBox(width: Space.sm),
                    Icon(_sourceIcon(source), size: 16, color: cs.onSurfaceVariant),
                    const SizedBox(width: Space.sm),
                    Expanded(
                      child: Text(
                        '${source['label']}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelLarge?.copyWith(color: cs.onSurface),
                      ),
                    ),
                    if (detail != null)
                      GestureDetector(
                        onTap: onEditTime,
                        child: Text(
                          detail,
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            decoration: onEditTime == null ? null : TextDecoration.underline,
                            decorationStyle: TextDecorationStyle.dotted,
                          ),
                        ),
                      ),
                    if (reading) ...[const SizedBox(width: Space.sm), const ReadingOrb(size: 8)],
                    if (onRemove != null)
                      IconButton(
                        tooltip: l10n.studyRemoveSource,
                        iconSize: 16,
                        visualDensity: VisualDensity.compact,
                        onPressed: onRemove,
                        icon: const Icon(Icons.close_rounded),
                      )
                    else
                      const SizedBox(width: Space.sm),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A bound material in the composer: tap to find it on the canvas.
class CanvasSourcePill extends StatelessWidget {
  const CanvasSourcePill({
    super.key,
    required this.source,
    required this.reading,
    required this.onFocus,
    required this.onHover,
    this.onRemove,
    this.onEditTime,
  });
  final Map source;
  final bool reading;
  final VoidCallback onFocus;
  final ValueChanged<bool> onHover;
  final VoidCallback? onRemove, onEditTime;

  /// The page or time range shown after a material's name.
  static String? detail(Map source) {
    final a = source['anchor'] as Map? ?? const {};
    final page = a['page'];
    if (page != null) return l10n.studySourcePage(page);
    return source['kind'] == 'video'
        ? l10n.studyVideoRange(
            ((a['time_start_ms'] as num? ?? 0) / 1000).round(),
            ((a['time_end_ms'] as num? ?? 0) / 1000).round(),
          )
        : null;
  }

  /// The width [build] lays a pill out at, with its remove button: the
  /// tray folds when the pills would not fit beside 「看图」.
  static double width(Map source, TextTheme tt, TextScaler scaler) {
    double measure(String s, TextStyle? style) => (TextPainter(
      text: TextSpan(text: s, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout()).width;
    final d = detail(source);
    return Space.sm +
        2 +
        16 +
        Space.xs +
        2 +
        math.min(160.0, measure('${source['label']}', tt.labelMedium)) +
        (d == null ? 0 : Space.xs + measure(d, tt.labelSmall)) +
        28 +
        2;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final label = '${source['label']}';
    final detail = CanvasSourcePill.detail(source);
    return MouseRegion(
      onEnter: (_) => onHover(true),
      onExit: (_) => onHover(false),
      child: ReadingGlow(
        active: reading,
        child: AnimatedContainer(
          duration: Motion.durationOf(context, Motion.short4),
          decoration: ShapeDecoration(
            shape: const StadiumBorder(),
            color: reading ? cs.surfaceContainerHighest : cs.onSurface.withValues(alpha: .06),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onFocus,
              child: Padding(
                padding: EdgeInsetsDirectional.fromSTEB(Space.sm + 2, 0, onRemove == null ? Space.md : 0, 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_sourceIcon(source), size: 16, color: reading ? cs.onSurface : cs.onSurfaceVariant),
                    const SizedBox(width: Space.xs + 2),
                    Flexible(
                      child: Tooltip(
                        message: label,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: tt.labelMedium?.copyWith(color: cs.onSurface),
                          ),
                        ),
                      ),
                    ),
                    if (detail != null) ...[
                      const SizedBox(width: Space.xs),
                      GestureDetector(
                        onTap: onEditTime,
                        child: Text(
                          detail,
                          style: tt.labelSmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            decoration: onEditTime == null ? null : TextDecoration.underline,
                            decorationStyle: TextDecorationStyle.dotted,
                          ),
                        ),
                      ),
                    ],
                    if (onRemove != null)
                      IconButton(
                        tooltip: l10n.studyRemoveSource,
                        visualDensity: VisualDensity.compact,
                        iconSize: 14,
                        constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                        padding: EdgeInsets.zero,
                        onPressed: onRemove,
                        icon: const Icon(Icons.close_rounded),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
