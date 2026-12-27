import '../../core/api.dart' show errorText;
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../l10n/l10n.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../theme/glass.dart';
import '../../widgets/coursive_logo.dart';
import '../../widgets/loading.dart';
import '../../widgets/wavy_progress.dart';
import '../../widgets/states.dart';
import '../sources/source_mirrors.dart';
import 'app_update.dart';
import 'settings_common.dart';

export 'app_update.dart' show repoSlug, repoUrl, siteUrl;

/// Settings → 关于: version, updates, the website, repository and feedback.
class AboutSection extends StatefulWidget {
  const AboutSection({super.key, this.open = _open});

  /// Opens a web address; replaced in tests.
  final Future<void> Function(String url) open;

  @override
  State<AboutSection> createState() => _AboutSectionState();
}

Future<void> _open(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

class _AboutSectionState extends State<AboutSection> {
  /// Where the app provides none (tests of other pages).
  AppUpdater? _own;

  String get _version => '${context.read<AppState?>()?.health['version'] ?? ''}';

  AppUpdater _updater(BuildContext context) =>
      context.watch<AppUpdater?>() ?? (_own ??= AppUpdater(version: () => _version)..load());

  @override
  void dispose() {
    _own?.dispose();
    super.dispose();
  }

  String get _feedbackUrl {
    final body = l10n.aboutFeedbackBody(_version, '${Platform.operatingSystem} ${Platform.operatingSystemVersion}');
    return Uri.https('github.com', '/$repoSlug/issues/new', {'body': body}).toString();
  }

  Widget _link(IconData icon, String title, String subtitle, String url) => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: Space.xl),
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.open_in_new_rounded, size: 18),
        onTap: () => widget.open(url),
      );

  @override
  Widget build(BuildContext context) {
    final version = '${context.select<AppState?, Object?>((s) => s?.health['version']) ?? ''}';
    final updater = _updater(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: Space.xxl),
      _Hero(version: version),
      SettingsGroup(
        title: l10n.aboutUpdates,
        icon: Icons.system_update_alt_rounded,
        children: [ListenableBuilder(listenable: updater, builder: (context, _) => _Updates(updater: updater, open: widget.open))],
      ),
      SettingsGroup(title: l10n.aboutLinks, icon: Icons.link_rounded, padding: const EdgeInsets.symmetric(vertical: Space.sm), children: [
        _link(Icons.public_rounded, l10n.aboutWebsite, Uri.parse(siteUrl).host, siteUrl),
        _link(Icons.code_rounded, l10n.aboutRepo, 'github.com/$repoSlug', repoUrl),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.xl),
          leading: const Icon(Icons.feedback_outlined),
          title: Text(l10n.aboutFeedback),
          subtitle: Text(l10n.aboutFeedbackHint),
          trailing: const Icon(Icons.open_in_new_rounded, size: 18),
          onTap: () => widget.open(_feedbackUrl),
        ),
        ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.xl),
          leading: const Icon(Icons.description_outlined),
          title: Text(l10n.aboutLicenses),
          subtitle: Text(l10n.aboutLicensesHint),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => showLicensePage(
            context: context,
            applicationName: 'Coursive',
            applicationVersion: version,
            applicationIcon: const Padding(padding: EdgeInsets.all(Space.lg), child: CoursiveLogo(size: 64, label: null)),
          ),
        ),
      ]),
      const _Support(),
      const SizedBox(height: Space.xl),
    ]);
  }
}

/// 更新: where the check stands, the new release with its download, the
/// channel and the daily check.
class _Updates extends StatelessWidget {
  const _Updates({required this.updater, required this.open});
  final AppUpdater updater;
  final Future<void> Function(String url) open;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final u = updater;
    final release = u.release;
    final checking = u.phase == UpdatePhase.checking;
    final failedCheck = u.phase == UpdatePhase.failed && release == null;
    final (icon, color, status) = switch (u.phase) {
      _ when release != null => (
          Icons.new_releases_outlined,
          cs.primary,
          l10n.aboutNewVersion(release.version, fmtRelative(release.publishedAt ?? DateTime.now())),
        ),
      UpdatePhase.checking => (Icons.sync_rounded, cs.onSurfaceVariant, l10n.aboutChecking),
      UpdatePhase.latest => (Icons.check_circle_outline_rounded, cs.onSurfaceVariant, l10n.aboutUpToDate),
      UpdatePhase.failed => (Icons.error_outline_rounded, cs.error, l10n.aboutCheckFailed(u.error ?? '')),
      _ => (Icons.info_outline_rounded, cs.onSurfaceVariant, l10n.aboutCheckHint),
    };
    final beta = u.channel == UpdateChannel.beta;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(icon, size: 20, color: color),
        const SizedBox(width: Space.md),
        Expanded(child: Text(status, style: tt.bodyMedium?.copyWith(color: failedCheck ? cs.error : null))),
        const SizedBox(width: Space.md),
        if (release == null)
          FilledButton.tonalIcon(
            onPressed: checking ? null : u.check,
            icon: checking
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.refresh_rounded),
            label: Text(l10n.aboutCheckUpdates),
          )
        else
          IconButton(
            tooltip: l10n.aboutCheckUpdates,
            onPressed: checking || u.phase == UpdatePhase.downloading ? null : u.check,
            icon: const Icon(Icons.refresh_rounded),
          ),
      ]),
      if (release != null) ...[
        const SizedBox(height: Space.md),
        _ReleaseCard(updater: u, release: release, open: open),
      ],
      const SizedBox(height: Space.xl),
      Text(l10n.aboutChannel, style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant)),
      const SizedBox(height: Space.sm),
      Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
        for (final c in UpdateChannel.values)
          ChoiceChip(
            label: Text(c == UpdateChannel.stable ? l10n.aboutChannelStable : l10n.aboutChannelBeta),
            selected: u.channel == c,
            onSelected: u.phase == UpdatePhase.downloading ? null : (_) => u.setChannel(c),
          ),
      ]),
      const SizedBox(height: Space.sm),
      Text(
        beta ? l10n.aboutChannelBetaHint : l10n.aboutChannelStableHint,
        style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
      ),
      const SizedBox(height: Space.sm),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(l10n.aboutAutoCheck),
        subtitle: Text(l10n.aboutAutoCheckHint),
        value: u.autoCheck,
        onChanged: u.setAutoCheck,
      ),
    ]);
  }
}

/// Release notes with their headings as bold lines, so GitHub's
/// `## What's Changed` does not outweigh the card's own title.
String _quietHeadings(String markdown) =>
    markdown.replaceAllMapped(RegExp(r'^#{1,6}\s+(.+?)\s*$', multiLine: true), (m) => '**${m[1]}**');

/// The new release: its notes, the routes to its installer and the
/// download, or the release page where the app cannot install itself.
class _ReleaseCard extends StatefulWidget {
  const _ReleaseCard({required this.updater, required this.release, required this.open});
  final AppUpdater updater;
  final Release release;
  final Future<void> Function(String url) open;

  @override
  State<_ReleaseCard> createState() => _ReleaseCardState();
}

class _ReleaseCardState extends State<_ReleaseCard> {
  bool _routes = false;

  Future<void> _install() async {
    final u = widget.updater;
    try {
      switch (await u.install()) {
        case InstallOutcome.needsPermission:
          if (mounted) showToast(context, l10n.aboutInstallPermission, kind: ToastKind.warning);
        case InstallOutcome.quitting:
          exit(0);
        case InstallOutcome.replaced:
          await u.restart();
        case InstallOutcome.opened:
          break;
      }
    } catch (e) {
      if (mounted) showToast(context, l10n.aboutInstallFailed(errorText(e)), kind: ToastKind.error);
    }
  }

  String _probe(RouteProbe? p) {
    if (p == null) return widget.updater.probing ? l10n.aboutRoutesTesting : l10n.sourcesMirrorsUntested;
    if (p.ok) return l10n.sourcesMirrorsResult(p.latency?.inMilliseconds ?? 0, fmtSpeed(p.speed));
    return switch (p.error) {
      'timeout' => l10n.aboutRouteTimeout,
      'unreachable' => l10n.aboutRouteUnreachable,
      'mismatch' => l10n.aboutRouteMismatch,
      'failed' => l10n.aboutRouteBroken,
      _ => l10n.aboutRouteBroken,
    };
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final r = widget.release;
    final asset = r.installer;
    final meta = [
      if (r.publishedAt case final at?) fmtIsoDay(at),
      if (asset != null) fmtBytes(asset.size),
    ].join(' · ');
    // Material, so the route tiles' ink shows on the card.
    return Material(
      color: cs.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(Corners.lg),
      child: Padding(
      padding: const EdgeInsets.all(Space.lg),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Flexible(child: Text('Coursive ${r.version}', style: tt.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (r.prerelease) ...[
            const SizedBox(width: Space.sm),
            DecoratedBox(
              decoration: BoxDecoration(color: cs.tertiaryContainer, borderRadius: BorderRadius.circular(Corners.full)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.xxs),
                child: Text(l10n.aboutChannelBeta, style: tt.labelSmall?.copyWith(color: cs.onTertiaryContainer)),
              ),
            ),
          ],
        ]),
        if (meta.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: Space.xxs),
            child: Text(meta, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          ),
        if (r.notes.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 200),
            child: SingleChildScrollView(
              primary: false,
              child: GptMarkdown(_quietHeadings(r.notes), style: tt.bodyMedium?.copyWith(height: 1.5)),
            ),
          ),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: Space.sm)),
            onPressed: () => widget.open(r.page),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(l10n.aboutReleaseNotes),
          ),
        ),
        const SizedBox(height: Space.sm),
        if (asset == null) ...[
          Text(l10n.aboutGetPackageHint, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
          const SizedBox(height: Space.md),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: () => widget.open(r.page),
              icon: const Icon(Icons.open_in_new_rounded),
              label: Text(l10n.aboutGetPackage),
            ),
          ),
        ] else ...[
          _routesHeader(context),
          AnimatedSize(
            duration: Motion.medium2,
            curve: Motion.emphasized,
            alignment: Alignment.topCenter,
            child: _routes ? _routeList(context) : const SizedBox(width: double.infinity),
          ),
          const SizedBox(height: Space.md),
          _DownloadPanel(updater: widget.updater, asset: asset, onInstall: _install),
        ],
      ]),
      ),
    );
  }

  Widget _routesHeader(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final u = widget.updater;
    final best = u.best;
    final pinned = u.pinned != null;
    final summary = u.probing
        ? l10n.aboutRoutesTesting
        : best == null
            ? l10n.aboutRoutesAuto
            : '${pinned ? best.name : l10n.aboutRoutesVia(best.name)} · ${_probe(u.probes[best.id])}';
    return InkWell(
        borderRadius: BorderRadius.circular(Corners.md),
        onTap: () => setState(() => _routes = !_routes),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: Space.sm),
          child: Row(children: [
            Icon(Icons.route_outlined, size: 20, color: cs.onSurfaceVariant),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l10n.sourcesMirrorsTitle, style: tt.titleSmall),
                Text(summary,
                    style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ]),
            ),
            if (u.probing) const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: Space.sm),
            AnimatedRotation(
              turns: _routes ? 0.5 : 0,
              duration: Motion.short4,
              child: Icon(Icons.expand_more_rounded, color: cs.onSurfaceVariant, semanticLabel: l10n.sourcesMirrorsTitle),
            ),
          ]),
        ),
    );
  }

  Widget _routeList(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final u = widget.updater;
    final busy = u.phase == UpdatePhase.downloading;
    Widget row(String value, String title, String subtitle, {bool failed = false}) => RadioListTile<String>(
          value: value,
          enabled: !busy,
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.xs),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(subtitle,
              style: tt.bodySmall?.copyWith(
                color: failed ? cs.error : cs.onSurfaceVariant,
                fontFeatures: const [FontFeature.tabularFigures()],
              )),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(Space.xs, Space.xs, Space.xs, Space.sm),
        child: Text(l10n.aboutRoutesHint, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.5)),
      ),
      RadioGroup<String>(
        groupValue: u.pinned ?? '',
        onChanged: (v) => busy ? null : u.pin(v == '' ? null : v),
        child: Column(children: [
          row('', l10n.sourcesMirrorsAuto, l10n.aboutRoutesAuto),
          for (final route in u.routes)
            row(route.id, route.name, _probe(u.probes[route.id]), failed: u.probes[route.id]?.ok == false),
        ]),
      ),
      Wrap(spacing: Space.sm, children: [
        TextButton.icon(
          onPressed: u.probing || busy ? null : u.probe,
          icon: const Icon(Icons.speed_rounded, size: 18),
          label: Text(l10n.aboutRoutesTest),
        ),
        TextButton.icon(
          onPressed: () => openMirrors(context, changed: () => u.probe()),
          icon: const Icon(Icons.tune_rounded, size: 18),
          label: Text(l10n.aboutRoutesManage),
        ),
      ]),
    ]);
  }

}

/// Whether motion is off, by the system or in 外观.
bool _still(BuildContext context) =>
    MediaQuery.maybeDisableAnimationsOf(context) == true || (Provider.of<UiPrefs?>(context, listen: false)?.reduceMotion ?? false);

/// The download of [asset]: its button, then its progress, then the hand-over
/// to the installer, each growing out of the last. Below 440 dp the actions
/// span the card's width.
class _DownloadPanel extends StatelessWidget {
  const _DownloadPanel({required this.updater, required this.asset, required this.onInstall});
  final AppUpdater updater;
  final ReleaseAsset asset;
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final u = updater;
    final still = _still(context);
    final (key, panel) = switch (u.phase) {
      UpdatePhase.downloading => ('progress', _Progress(updater: u, asset: asset)),
      UpdatePhase.ready => ('ready', _Ready(onInstall: onInstall)),
      _ => ('start', _Start(updater: u, asset: asset)),
    };
    return AnimatedSwitcher(
      duration: still ? Duration.zero : Motion.medium4,
      switchInCurve: Motion.emphasizedDecelerate,
      switchOutCurve: Motion.emphasizedAccelerate,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: SizeTransition(sizeFactor: a, alignment: Alignment.topCenter, child: child),
      ),
      layoutBuilder: (current, previous) => Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
      child: KeyedSubtree(key: ValueKey(key), child: panel),
    );
  }
}

/// A button as wide as the card on a phone, at the start elsewhere.
Widget _action(BuildContext context, BoxConstraints box, Widget button) =>
    box.maxWidth < 440 ? SizedBox(width: double.infinity, child: button) : Align(alignment: AlignmentDirectional.centerStart, child: button);

class _Start extends StatelessWidget {
  const _Start({required this.updater, required this.asset});
  final AppUpdater updater;
  final ReleaseAsset asset;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return LayoutBuilder(
      builder: (context, box) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (updater.phase == UpdatePhase.failed) ...[
          Material(
            color: cs.errorContainer,
            borderRadius: BorderRadius.circular(Corners.md),
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Row(children: [
                Icon(Icons.error_outline_rounded, size: 20, color: cs.onErrorContainer),
                const SizedBox(width: Space.md),
                Expanded(child: Text(l10n.aboutDownloadFailed, style: tt.bodyMedium?.copyWith(color: cs.onErrorContainer))),
              ]),
            ),
          ),
          const SizedBox(height: Space.md),
        ],
        _action(
          context,
          box,
          FilledButton.icon(
            onPressed: updater.download,
            icon: Icon(updater.phase == UpdatePhase.failed ? Icons.refresh_rounded : Icons.download_rounded),
            label: Text(l10n.aboutDownloadInstall(fmtBytes(asset.size))),
          ),
        ),
      ]),
    );
  }
}

/// The download and the checked installer sit on a frosted pane over a slow
/// aurora: a primary glow that follows the head of the bar and brightens as
/// it fills, and a tertiary one drifting behind.
class _GlassPanel extends StatelessWidget {
  const _GlassPanel({required this.progress, required this.child});
  final double progress;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(Corners.xl),
      child: Stack(children: [
        Positioned.fill(child: _Aurora(progress: progress)),
        GlassSurface(
          depth: GlassDepth.bar,
          radius: Corners.xl,
          shadow: false,
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.md, Space.lg),
          child: child,
        ),
      ]),
    );
  }
}

class _Aurora extends StatefulWidget {
  const _Aurora({required this.progress});
  final double progress;

  @override
  State<_Aurora> createState() => _AuroraState();
}

class _AuroraState extends State<_Aurora> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(seconds: 9));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_still(context) || !TickerMode.valuesOf(context).enabled) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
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
    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: widget.progress),
        duration: _still(context) ? Duration.zero : Motion.long2,
        curve: Motion.standardDecelerate,
        builder: (context, p, _) => AnimatedBuilder(
          animation: _c,
          builder: (_, _) => CustomPaint(
            painter: _AuroraPainter(t: _c.value, progress: p, primary: cs.primary, tertiary: cs.tertiary, strength: dark ? 1 : .7),
          ),
        ),
      ),
    );
  }
}

class _AuroraPainter extends CustomPainter {
  _AuroraPainter({required this.t, required this.progress, required this.primary, required this.tertiary, required this.strength});
  final double t, progress, strength;
  final Color primary, tertiary;

  @override
  void paint(Canvas canvas, Size size) {
    final a = t * math.pi * 2;
    void glow(Offset c, double r, Color color, double alpha) {
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..shader = RadialGradient(colors: [color.withValues(alpha: alpha * strength), color.withValues(alpha: 0)])
              .createShader(Rect.fromCircle(center: c, radius: r)),
      );
    }

    final w = size.width, h = size.height;
    glow(Offset(w * (.15 + .12 * math.sin(a)), h * (.25 + .1 * math.cos(a))), w * .4, tertiary, .30);
    glow(Offset(w * (.04 + .92 * progress), h * (.72 + .08 * math.sin(a * 2))), w * (.28 + .18 * progress), primary, .32 + .22 * progress);
  }

  @override
  bool shouldRepaint(_AuroraPainter old) => old.t != t || old.progress != progress || old.primary != primary || old.tertiary != tertiary;
}

/// An M3 Expressive cookie that morphs and turns while work goes on, the
/// download arrow riding on it.
class _MorphBadge extends StatelessWidget {
  const _MorphBadge({required this.icon, this.size = 52});
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: Stack(alignment: Alignment.center, children: [
        ExcludeSemantics(child: ExpressiveLoader(size: size, color: cs.primary)),
        AnimatedSwitcher(
          duration: Motion.short4,
          child: Icon(icon, key: ValueKey(icon), size: size * .42, color: cs.onPrimary),
        ),
      ]),
    );
  }
}

/// A figure whose digits roll up as they change, each in its own slot.
class _Odometer extends StatelessWidget {
  const _Odometer(this.text, {required this.style});
  final String text;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final still = _still(context);
    final chars = text.characters.toList();
    return Semantics(
      container: true,
      label: text,
      excludeSemantics: true,
      child: ClipRect(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < chars.length; i++)
            AnimatedSwitcher(
              duration: still ? Duration.zero : Motion.medium2,
              switchInCurve: Motion.emphasizedDecelerate,
              switchOutCurve: Motion.emphasizedAccelerate,
              transitionBuilder: (child, a) {
                final incoming = child.key == ValueKey('${chars.length - i}${chars[i]}');
                return FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(begin: Offset(0, incoming ? .6 : -.6), end: Offset.zero).animate(a),
                    child: child,
                  ),
                );
              },
              // Slots count from the end, so 9% → 10% rolls the tens in.
              child: Text(chars[i], key: ValueKey('${chars.length - i}${chars[i]}'), style: style),
            ),
        ]),
      ),
    );
  }
}

/// How far the download is: a rolling share in large figures, the snake of
/// the wavy bar crawling toward its stop, and pills for the speed, the time
/// left and the route; while the file is checked the bar travels on.
class _Progress extends StatelessWidget {
  const _Progress({required this.updater, required this.asset});
  final AppUpdater updater;
  final ReleaseAsset asset;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final u = updater;
    final still = _still(context);
    final checking = u.verifying;
    final fraction = checking ? 1.0 : (u.received / asset.size).clamp(0.0, 1.0);
    const figures = [FontFeature.tabularFigures()];
    final left = u.secondsLeft;
    final glide = still ? Duration.zero : Motion.long2;
    return LayoutBuilder(builder: (context, box) {
      final compact = box.maxWidth < 440;
      return _GlassPanel(
        progress: fraction,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: fraction),
          duration: glide,
          curve: Motion.standardDecelerate,
          builder: (context, v, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              _MorphBadge(icon: checking ? Icons.shield_outlined : Icons.arrow_downward_rounded, size: compact ? 44 : 52),
              SizedBox(width: compact ? Space.md : Space.lg),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _Odometer(
                    '${(v * 100).floor()}%',
                    style: (compact ? tt.headlineMedium : tt.displaySmall)?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.5,
                      height: 1.1,
                      fontFeatures: figures,
                    ),
                  ),
                  Text(
                    checking ? l10n.aboutVerifying : '${fmtBytes(u.received)} / ${fmtBytes(asset.size)}',
                    style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, fontFeatures: figures),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ]),
              ),
              IconButton.filledTonal(
                tooltip: l10n.commonCancel,
                onPressed: checking ? null : u.cancel,
                icon: const Icon(Icons.close_rounded),
              ),
            ]),
            const SizedBox(height: Space.lg),
            Padding(
              padding: const EdgeInsetsDirectional.only(end: Space.sm),
              child: WavyProgress(
                value: checking ? null : v,
                trackColor: cs.primary.withValues(alpha: .18),
                semanticsLabel: checking ? l10n.aboutVerifying : l10n.aboutDownloadProgress,
                semanticsValue: checking ? null : '${(fraction * 100).floor()}%',
              ),
            ),
            const SizedBox(height: Space.md),
            Wrap(spacing: Space.sm, runSpacing: Space.sm, children: [
              if (!checking && u.speed > 0) _Pill(Icons.speed_rounded, fmtSpeed(u.speed)),
              if (!checking && left != null)
                _Pill(Icons.schedule_rounded, l10n.aboutEta(left < 60 ? l10n.aboutEtaSeconds(left) : fmtDuration(left))),
              if (u.via case final via?) _Pill(Icons.route_outlined, l10n.aboutRoutesVia(via.name)),
            ]),
            if (u.droppedRoute case final dropped?) ...[
              const SizedBox(height: Space.sm),
              Text(l10n.aboutRouteDropped(dropped.name), style: tt.bodySmall?.copyWith(color: cs.tertiary)),
            ],
          ]),
        ),
      );
    });
  }
}

/// A fact about the download on a small tonal capsule over the glass.
class _Pill extends StatelessWidget {
  const _Pill(this.icon, this.text);
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: ShapeDecoration(color: cs.surfaceContainerHighest.withValues(alpha: .55), shape: const StadiumBorder()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xs + 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: Space.xs + 2),
          Text(text, style: tt.labelMedium?.copyWith(color: cs.onSurface, fontFeatures: const [FontFeature.tabularFigures()])),
        ]),
      ),
    );
  }
}

/// The checked installer: the glass settles at full, a mark pops in where
/// the cookie turned, and the platform's install action follows.
class _Ready extends StatelessWidget {
  const _Ready({required this.onInstall});
  final VoidCallback onInstall;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final (label, hint) = switch (Platform.operatingSystem) {
      'android' => (l10n.aboutInstall, l10n.aboutInstallAndroidHint),
      'windows' => (l10n.aboutInstallRestart, l10n.aboutInstallWindowsHint),
      'macos' => (l10n.aboutInstallOpen, l10n.aboutInstallMacHint),
      _ => (l10n.aboutInstallRestart, l10n.aboutInstallAppImageHint),
    };
    return LayoutBuilder(
      builder: (context, box) => _GlassPanel(
        progress: 1,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: _still(context) ? Duration.zero : Motion.long2,
              curve: Curves.elasticOut,
              builder: (context, t, child) => Opacity(
                opacity: t.clamp(0.0, 1.0),
                child: Transform.scale(scale: 0.25 + 0.75 * t, child: child),
              ),
              child: Container(
                width: 52,
                height: 52,
                decoration: ShapeDecoration(color: cs.primary, shape: const StarBorder(points: 12, innerRadiusRatio: .84, pointRounding: .5, valleyRounding: .5)),
                child: Icon(Icons.check_rounded, color: cs.onPrimary, size: 26),
              ),
            ),
            const SizedBox(width: Space.lg),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l10n.aboutVerified, style: tt.titleMedium),
                const SizedBox(height: Space.xxs),
                Text(hint, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4)),
              ]),
            ),
          ]),
          const SizedBox(height: Space.lg),
          Padding(
            padding: const EdgeInsetsDirectional.only(end: Space.sm),
            child: _action(context, box, FilledButton.icon(onPressed: onInstall, icon: const Icon(Icons.install_desktop_rounded), label: Text(label))),
          ),
        ]),
      ),
    );
  }
}

/// 支持 Coursive: a quiet card at the end of 关于 that opens the tip code.
class _Support extends StatelessWidget {
  const _Support();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xl),
      child: Material(
        color: cs.surfaceContainer,
        borderRadius: BorderRadius.circular(Corners.xl),
        child: InkWell(
          borderRadius: BorderRadius.circular(Corners.xl),
          onTap: () => showReward(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.xl, Space.lg, Space.lg, Space.lg),
            child: Row(children: [
              const _CoffeeMark(size: 44),
              const SizedBox(width: Space.lg),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(l10n.aboutSupportTitle, style: tt.titleSmall),
                  const SizedBox(height: Space.xxs),
                  Text(l10n.aboutSupportBody, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant, height: 1.4)),
                ]),
              ),
              const SizedBox(width: Space.md),
              FilledButton.tonal(
                style: FilledButton.styleFrom(backgroundColor: cs.tertiaryContainer, foregroundColor: cs.onTertiaryContainer),
                onPressed: () => showReward(context),
                child: Text(l10n.aboutReward),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A cup on the tertiary tone, the mark of 赞赏.
class _CoffeeMark extends StatelessWidget {
  const _CoffeeMark({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: cs.tertiaryContainer, shape: BoxShape.circle),
      child: Icon(Icons.local_cafe_rounded, size: size * 0.5, color: cs.onTertiaryContainer),
    );
  }
}

/// The logo, name, a line on what the app does, and the version (selectable,
/// marked 预览版 on a pre-release).
class _Hero extends StatelessWidget {
  const _Hero({required this.version});
  final String version;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Column(children: [
      const CoursiveLogo(size: 88),
      const SizedBox(height: Space.lg),
      Text('Coursive', style: tt.headlineSmall, textAlign: TextAlign.center),
      const SizedBox(height: Space.xs),
      Text(l10n.aboutTagline, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant), textAlign: TextAlign.center),
      const SizedBox(height: Space.md),
      DecoratedBox(
        decoration: BoxDecoration(color: cs.surfaceContainerHigh, borderRadius: BorderRadius.circular(Corners.full)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: Space.xs),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(child: SelectableText(l10n.aboutVersion(version.isEmpty ? '—' : version), style: tt.labelLarge?.copyWith(color: cs.onSurfaceVariant))),
            if (version.contains('-')) ...[
              const SizedBox(width: Space.sm),
              Text(l10n.aboutPreview, style: tt.labelLarge?.copyWith(color: cs.tertiary)),
            ],
          ]),
        ),
      ),
    ]);
  }
}

/// The author's WeChat tip code: a bottom sheet on phones, a dialog elsewhere.
Future<void> showReward(BuildContext context) {
  if (context.isCompact) {
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (_) => const SingleChildScrollView(child: Center(child: _Reward(sheet: true))),
    );
  }
  return showDialog<void>(context: context, builder: (_) => const Dialog(child: _Reward(sheet: false)));
}

class _Reward extends StatelessWidget {
  const _Reward({required this.sheet});
  final bool sheet;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    const ink = Color(0x8A000000);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: Padding(
        padding: EdgeInsets.fromLTRB(Space.xl, sheet ? 0 : Space.xl, Space.xl, Space.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const _CoffeeMark(size: 56),
          const SizedBox(height: Space.lg),
          Text(l10n.aboutRewardTitle, style: tt.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: Space.sm),
          Text(l10n.aboutRewardBody, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant, height: 1.5), textAlign: TextAlign.center),
          const SizedBox(height: Space.xl),
          // The code on white in every theme, as WeChat reads it best; a
          // hairline keeps the card's edge on light surfaces.
          DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(Corners.xl),
              border: Border.all(color: Colors.black.withValues(alpha: 0.08)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.lg, Space.lg, Space.md),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Image.asset('assets/reward.png', width: 200, height: 200, filterQuality: FilterQuality.medium, semanticLabel: l10n.aboutRewardImage),
                const SizedBox(height: Space.md),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.qr_code_scanner_rounded, size: 16, color: ink),
                  const SizedBox(width: Space.xs),
                  Text(l10n.aboutRewardScan, style: tt.labelMedium?.copyWith(color: ink)),
                ]),
              ]),
            ),
          ),
          if (sheet) ...[
            const SizedBox(height: Space.lg),
            Text(l10n.aboutRewardPhoneHint, style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant), textAlign: TextAlign.center),
          ] else ...[
            const SizedBox(height: Space.lg),
            Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.commonClose))),
          ],
        ]),
      ),
    );
  }
}
