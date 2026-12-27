import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'canvas_tool_widgets.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import '../../core/study_reference.dart';
import 'canvas_pointer_policy.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import 'widget_cover.dart';

import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_document.dart';
import 'study_transform.dart';
import 'study_ui_fabric_bridge.dart';
import 'widget_sandbox.dart';

// One live platform view per workspace. The canvas contains only a cover.
// Its sibling owns the native view in untransformed logical screen pixels.
class _Lease {
  _Lease(this.id, {this.split = false});
  final String id;
  final bool split;
}

final _sessions = Expando<ValueNotifier<_Lease?>>();
ValueNotifier<_Lease?> _session(CanvasScope owner) => _sessions[owner] ??= ValueNotifier<_Lease?>(null);

bool widgetSessionActive(CanvasScope scope) => _sessions[scope]?.value != null;

void openWidgetFocus(BuildContext context, CanvasScope owner, StudyCard card) {
  if (!canvasFabricEnabled(owner) || owner.document?.editable(card.layer) != true) return;
  owner.drawer.panelKey.currentState?.dismiss();
  _session(owner).value = _Lease(card.id, split: true);
}

void _run(CanvasScope owner, StudyCard card) {
  if (!canvasFabricEnabled(owner) || card.collapsed) return;
  if (StudyCardTransform(card).angle != 0) {
    openWidgetFocus(owner.context, owner, card);
    return;
  }
  _session(owner).value = _Lease(card.id);
}

class WidgetHeaderActions extends StatelessWidget {
  const WidgetHeaderActions(this.owner, this.card, {super.key});
  final CanvasScope owner;
  final StudyCard card;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: _session(owner),
    builder: (_, lease, _) {
      final live = lease?.id == card.id;
      final style = canvasToolFeedback(context).merge(
        IconButton.styleFrom(
          visualDensity: VisualDensity.standard,
          padding: EdgeInsets.zero,
          fixedSize: const Size.square(Space.xxl),
          minimumSize: const Size.square(Space.xxl),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
      );
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: live ? l10n.widgetStop : l10n.widgetRun,
            style: style,
            icon: Icon(live ? Icons.stop_rounded : Icons.play_arrow_rounded, size: 16),
            onPressed: live
                ? () => _session(owner).value = null
                : card.collapsed
                ? null
                : () => _run(owner, card),
          ),
          IconButton(
            tooltip: l10n.widgetFocus,
            style: style,
            icon: const Icon(Icons.vertical_split_outlined, size: 16),
            onPressed: () => openWidgetFocus(context, owner, card),
          ),
        ],
      );
    },
  );
}

class WidgetWorkbench extends StatefulWidget {
  const WidgetWorkbench({required this.owner, required this.child, super.key});
  final CanvasScope owner;
  final Widget child;
  @override
  State<WidgetWorkbench> createState() => _WidgetWorkbenchState();
}

class _WidgetWorkbenchState extends State<WidgetWorkbench> {
  double ratio = .43;
  bool full = false;
  @override
  Widget build(BuildContext context) {
    final owner = widget.owner;
    return ValueListenableBuilder(
      valueListenable: _session(owner),
      child: widget.child,
      builder: (context, lease, child) {
        final card = owner.document?.cardById(lease?.id ?? '');
        final visible =
            lease?.split == true &&
            card != null &&
            card.format == 'html' &&
            owner.document!.visible(card.layer);
        return LayoutBuilder(
          builder: (_, box) {
            final width = box.maxWidth;
            final expanded = full || width < 560;
            final side = expanded ? width : width * ratio;
            return Row(
              children: [
                Expanded(
                  child: Offstage(offstage: visible && expanded, child: child!),
                ),
                if (visible) ...[
                  if (!expanded)
                    MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (e) =>
                            setState(() => ratio = (ratio - e.delta.dx / width).clamp(.28, .72)),
                        child: const SizedBox(width: Space.xl, child: VerticalDivider(width: 1)),
                      ),
                    ),
                  SizedBox(
                    width: side,
                    child: Material(
                      color: Theme.of(context).colorScheme.surface,
                      child: SafeArea(
                        child: Column(
                          children: [
                            Row(
                              children: [
                                const SizedBox(width: Space.md),
                                Expanded(
                                  child: Text(
                                    card.title,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.titleSmall,
                                  ),
                                ),
                                if (width >= 560)
                                  IconButton(
                                    tooltip: full ? l10n.widgetFocus : l10n.studyOpenMaterial,
                                    style: canvasToolFeedback(context),
                                    iconSize: 18,
                                    onPressed: () => setState(() => full = !full),
                                    icon: Icon(full ? Icons.fullscreen_exit : Icons.fullscreen),
                                  ),
                                CloseButton(
                                  onPressed: () {
                                    full = false;
                                    _session(owner).value = null;
                                  },
                                ),
                              ],
                            ),
                            const Divider(height: 1),
                            Expanded(
                              child: _LiveDemo(
                                key: ValueKey((card, lease, card.text)),
                                owner: owner,
                                card: card,
                                lease: lease!,
                                focus: true,
                                source: card.text,
                                scale: 1,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            );
          },
        );
      },
    );
  }
}

Rect widgetScreenRect(StudyCard card, Offset Function(Offset) project, double zoom) {
  final t = StudyCardTransform(card);
  final size = t.layoutSize;
  return project(t.toWorld(const Offset(0, cardHeaderHeight))) &
      Size(size.width * zoom, (size.height - cardHeaderHeight) * zoom);
}

class WidgetScreenLayer extends StatelessWidget {
  const WidgetScreenLayer(this.owner, {super.key});
  final CanvasScope owner;
  @override
  Widget build(BuildContext context) {
    final session = _session(owner);
    return ListenableBuilder(
      listenable: Listenable.merge([
        session,
        owner.viewport.cameraRevision,
        owner.input.pinching,
        owner.scene.revision,
        owner.edits.selectionTransform.controls,
      ]),
      builder: (_, _) {
        final lease = session.value;
        if (lease == null || lease.split) return const SizedBox.shrink();
        final doc = owner.document;
        final card = doc?.cardById(lease.id);
        if (card == null ||
            !doc!.editable(card.layer) ||
            !doc.visible(card.layer) ||
            !card.onCanvas ||
            card.collapsed ||
            card.format != 'html' ||
            StudyCardTransform(card).angle != 0 ||
            !canvasFabricEnabled(owner)) {
          if (!owner.input.pinching.value && !owner.transfer.snapshotting) {
            scheduleMicrotask(() {
              if (session.value == lease) session.value = null;
            });
          }
          return const SizedBox.shrink();
        }
        final scale = canvasFabricScale(owner, card);
        final rect = widgetScreenRect(card, owner.viewport.toScreen, scale);
        if (rect.isEmpty ||
            !rect.overlaps(Offset.zero & owner.viewport.size) ||
            owner.edits.selectionTransform.transformSession != null) {
          return const SizedBox.shrink();
        }
        return Stack(
          children: [
            Positioned.fromRect(
              rect: rect,
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: owner.viewport.scroll,
                child: ClipRRect(
                  borderRadius: BorderRadius.vertical(bottom: Radius.circular(Corners.lg * scale)),
                  child: ColoredBox(
                    color: Theme.of(context).colorScheme.surface,
                    child: _LiveDemo(
                      key: ValueKey((card, lease, card.text)),
                      owner: owner,
                      card: card,
                      lease: lease,
                      focus: false,
                      source: card.text,
                      scale: scale,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class StudyWidgetCard extends StatelessWidget {
  const StudyWidgetCard({super.key, required this.owner, required this.card});
  final CanvasScope owner;
  final StudyCard card;
  @override
  Widget build(BuildContext context) {
    if (card.format == 'svg') {
      try {
        return IgnorePointer(
          child: Padding(
            padding: const EdgeInsets.all(Space.sm),
            child: SvgPicture.string(
              cleanWidgetSvg(card.text),
              fit: BoxFit.contain,
              errorBuilder: (_, _, _) => Center(child: Text(l10n.widgetInvalid)),
            ),
          ),
        );
      } on FormatException {
        return Center(child: Text(l10n.widgetInvalid));
      }
    }
    if (card.format != 'html') return Center(child: Text(l10n.widgetInvalid));
    return ValueListenableBuilder(
      valueListenable: _session(owner),
      builder: (_, lease, _) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (details) {
          if (CanvasPointerPolicy(owner.tools.activeTool).activates(details.kind)) {
            _run(owner, card);
          }
        },
        child: WidgetCover(card: card, showRun: lease?.id != card.id),
      ),
    );
  }
}

class _LiveDemo extends StatefulWidget {
  const _LiveDemo({
    super.key,
    required this.scale,
    required this.owner,
    required this.card,
    required this.lease,
    required this.focus,
    required this.source,
  });
  final CanvasScope owner;
  final StudyCard card;
  final _Lease lease;
  final double scale;
  final bool focus;
  final String source;
  @override
  State<_LiveDemo> createState() => _LiveDemoState();
}

class _LiveDemoState extends State<_LiveDemo> {
  WebViewController? _controller;
  late Map<String, String> _theme;
  bool _started = false, _failed = false, _loaded = false;
  Timer? _throttle;
  double? _height;
  final _jumps = Stopwatch();
  String? _diagnostic;
  late final _doc = widget.owner.document!;
  late final _card = widget.card;
  late final _source = widget.source;
  late final _owner = widget.owner;

  bool get current =>
      _owner.mounted &&
      _owner.document == _doc &&
      _doc.cardById(_card.id) == _card &&
      _card.text == _source &&
      _doc.editable(_card.layer);
  bool get active => mounted && current && _session(_owner).value == widget.lease && !_failed;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = widgetColors(Theme.of(context).colorScheme);
    if (!_started) {
      _started = true;
      _theme = next;
      unawaited(_start());
    } else if (!mapEquals(_theme, next)) {
      _theme = next;
      if (_loaded) unawaited(_sendTheme());
    }
  }

  @override
  void didUpdateWidget(_LiveDemo oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_loaded && widget.scale != oldWidget.scale) unawaited(_scale());
  }

  Future<void> _scale() async {
    if (!active) return;
    try {
      // CSS zoom on the iframe element does not scale the nested browsing
      // context on every Android WebView. Let the browser hit-test its own
      // scaled surface while keeping the native view in screen coordinates.
      final scale = widget.scale;
      if (!scale.isFinite || scale <= 0) return;
      await _controller?.runJavaScript(
        "document.documentElement.style.setProperty('--view-scale', '$scale')",
      );
    } catch (_) {
      if (active) setState(() => _failed = true);
    }
  }

  Future<void> _sendTheme() async {
    if (!active) return;
    try {
      await _controller?.runJavaScript(
        "document.querySelector('iframe')?.contentWindow.postMessage({theme:${jsonEncode(_theme)}},'*')",
      );
    } catch (_) {
      if (active) setState(() => _failed = true);
    }
  }

  Future<void> _start() async {
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) return;
    try {
      final html = widgetPage(
        widget.source,
        _card.responses['widget_state'] ?? '{}',
        _theme,
        title: _card.title,
        initialScale: widget.scale,
      );
      final controller = WebViewController(onPermissionRequest: (r) => r.deny());
      _controller = controller;
      final platform = controller.platform;
      if (platform is AndroidWebViewController) {
        await Future.wait([
          platform.setAllowFileAccess(false),
          platform.setAllowContentAccess(false),
          platform.setGeolocationEnabled(false),
          platform.setMixedContentMode(MixedContentMode.neverAllow),
          platform.setOnShowFileSelector((_) async => []),
        ]);
        if (!active) return;
      }
      await controller.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (r) => !_loaded && (r.url == 'about:blank' || r.url == 'about:srcdoc')
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
          onPageFinished: (_) {
            if (!active) return;
            setState(() => _loaded = true);
            unawaited(_scale());
            unawaited(_sendTheme());
          },
          onWebResourceError: (e) {
            if (active && e.isForMainFrame == true) {
              setState(() => _failed = true);
            }
          },
        ),
      );
      if (!active) return;
      await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      if (!active) return;
      await controller.addJavaScriptChannel('WidgetBridge', onMessageReceived: (m) => _receive(m.message));
      if (!active) return;
      await controller.loadHtmlString(html);
      if (active) setState(() {});
    } catch (_) {
      if (active) setState(() => _failed = true);
    }
  }

  // The native channel can be contacted directly on some platforms. Treat
  // every packet as hostile even if the outer page has already filtered it.
  void _receive(String raw) {
    if (!active || raw.length > 16416 || !canvasFabricEnabled(_owner)) return;
    try {
      final packet = jsonDecode(raw);
      if (packet is! Map || packet.length != 1) return;
      if (packet['diagnostic'] case String code) {
        if (_diagnostic != 'script' && const {'script', 'overflow', 'fit'}.contains(code)) {
          final next = code == 'fit' ? null : code;
          if (next != _diagnostic) setState(() => _diagnostic = next);
        }
        return;
      }
      if (packet['jump'] case String link) {
        if (link.length <= 256 && (!_jumps.isRunning || _jumps.elapsedMilliseconds >= 500)) {
          _jump(link);
        }
        return;
      }
      if (packet['state'] is Map) {
        _doc.saveWidgetState(_card, jsonEncode(packet['state']));
        return;
      } else if (packet['height'] case num h) {
        if (!h.isFinite || h <= 0 || widget.focus || _card.positionLocked) {
          return;
        }
        _height = (h + cardHeaderHeight + Space.xs).clamp(180, 1440).toDouble();
      } else {
        return;
      }
      _throttle ??= Timer(const Duration(milliseconds: 250), _flush);
    } on FormatException {
      return;
    } on JsonUnsupportedObjectError {
      return;
    } on StackOverflowError {
      return;
    }
  }

  void _flush() {
    _throttle = null;
    if (!current) return;
    final height = _height;
    _height = null;
    final edits = _owner.edits;
    if (height != null &&
        active &&
        !_card.collapsed &&
        !_card.positionLocked &&
        edits.selectionTransform.transformSession == null) {
      final transform = StudyCardTransform(_card);
      if ((height - transform.layoutSize.height).abs() > 1) {
        _card.rect = transform.withLayoutHeight(height);
        if (edits.selection.contains(_card.id)) {
          edits.selectionBounds = edits.boundsOfSelection();
          if (edits.selectionReady) {
            edits.regionSelection = edits.selectionBounds;
          }
        }
        _doc.changed();
      }
    }
  }

  void _jump(String raw) {
    final ref = widgetJump(raw);
    if (ref == null) return;
    _jumps
      ..reset()
      ..start();
    if (ref is TimeRef) {
      final id = _owner.widget.player?.lectureId;
      if (ref.lectureId.isEmpty && (id == null || id.isEmpty)) return;
      if (ref.lectureId.isNotEmpty &&
          ref.lectureId != id &&
          !_doc.cards.any(
            (c) => c.type == 'lecture' && _doc.visible(c.layer) && c.sourceLectureId == ref.lectureId,
          )) {
        return;
      }
      _owner.reader.openMarkdownReference(ref);
      return;
    }
    if (ref is CanvasRef && ref.canvasId != _owner.widget.canvasId) return;
    final id = switch (ref) {
      CanvasRef r => r.cardId,
      LibraryRef r => r.uri.pathSegments.single,
      _ => '',
    };
    final target = _doc.cardById(id);
    if (target == null || !_doc.visible(target.layer) || !target.onCanvas) {
      return;
    }
    final page = int.tryParse(Uri.parse(raw).queryParameters['page'] ?? '') ?? 0;
    if (page > 0 && (target.type != 'pdfdoc' && target.type != 'pdf' || page > target.pageCount)) {
      return;
    }
    unawaited(
      _owner.evidence.focusSource(
        StudyAnchor(id: studyId(), objectId: id, kind: page > 0 ? 'pdf' : 'text', page: page),
      ),
    );
  }

  @override
  void dispose() {
    _throttle?.cancel();
    final controller = _controller;
    if (controller != null) unawaited(_close(controller));
    super.dispose();
  }

  Future<void> _close(WebViewController controller) async {
    try {
      await controller.removeJavaScriptChannel('WidgetBridge');
      await controller.loadHtmlString('');
    } catch (_) {
      /* Native view may already have detached. */
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      final cs = Theme.of(context).colorScheme;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(Space.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FabricBadge(Icons.widgets_outlined, cs.errorContainer, cs.onErrorContainer),
              const SizedBox(height: Space.sm),
              Text(l10n.canvasWidgetFailed, textAlign: TextAlign.center),
              TextButton.icon(
                onPressed: current
                    ? () => _session(_owner).value = _Lease(_card.id, split: widget.focus)
                    : null,
                icon: const Icon(Icons.refresh, size: 16),
                label: Text(l10n.commonRetry),
              ),
            ],
          ),
        ),
      );
    }
    final controller = _controller;
    if (!Platform.isAndroid && !Platform.isIOS && !Platform.isMacOS) {
      return WidgetCover(card: widget.card, showRun: false, unsupported: true);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        if (controller != null) WebViewWidget(controller: controller),
        if (!_loaded)
          ColoredBox(
            color: Theme.of(context).colorScheme.surface,
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(width: 120, child: LinearProgressIndicator()),
                  const SizedBox(height: Space.sm),
                  Text(l10n.canvasWidgetLoading, style: Theme.of(context).textTheme.labelMedium),
                ],
              ),
            ),
          ),
        if (_diagnostic case final issue?)
          PositionedDirectional(
            top: Space.xs,
            end: Space.xs,
            child: Tooltip(
              message: issue == 'script' ? l10n.widgetScriptError : l10n.widgetOverflow,
              child: Icon(Icons.warning_amber_rounded, color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    );
  }
}
