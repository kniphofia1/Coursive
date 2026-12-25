import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'canvas_tool_widgets.dart';
import '../../l10n/l10n.dart';
import 'canvas_snap.dart';
import 'canvas_pointer_contacts.dart';

import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'study_agent_ui.dart';
import 'study_interaction_widgets.dart';
import 'study_document.dart';
import 'study_transform.dart';



mixin StudyConnectionTools on EditingBase {
  @override
  StudyCard? editableConnectionCard(StudyDocument d, String id) {
    final c = d.cardById(id);
    return c != null && c.onCanvas && d.editable(c.layer) ? c : null;
  }

  @override
  bool beginConnectionPress(PointerDownEvent e, StudyDocument d, Offset point) {
    if (e.buttons != kPrimaryButton ||
        e.kind == PointerDeviceKind.invertedStylus ||
        d.connections.isEmpty ||
        d.pluginsIn(Rect.fromCircle(center: point, radius: .01)).any((o) => o.rect.contains(point))) {
      return false;
    }
    final link = connectionAt(d, point);
    if (link == null) return false;
    links.begin(LinkPress(e.pointer, e.position, d, null, StudyCardEdge.left,
        slop: e.kind == PointerDeviceKind.touch ? kTouchSlop : 6, body: link));
    return true;
  }

  PointerEvent _local(PointerEvent event) {
    final surface = canvasScope.input.inputSurface.currentContext!.findRenderObject() as RenderBox;
    return event.transformed(Matrix4.inverted(surface.getTransformTo(null)));
  }

  Widget _endpoint(StudyDocument d, StudyConnection link, bool fromEnd, Offset fixedPoint) {
    final chrome = StudyChrome.of(context);
    return Tooltip(
      message: fromEnd ? l10n.studyCanvasReconnectStart : l10n.studyCanvasReconnectEnd,
      child: Listener(
        key: ValueKey(fromEnd ? 'canvas-reconnect-from' : 'canvas-reconnect-to'),
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) {
          if (event.buttons != kPrimaryButton || event.kind == PointerDeviceKind.invertedStylus) return;
          final fixed = editableConnectionCard(d, fromEnd ? link.to : link.from);
          if (fixed == null || document != d || d.connectionById(link.id) != link) return;
          if (!canvasScope.input.routeContact(_local(event) as PointerDownEvent)) return;
          canvasScope.input.contacts.claim(CanvasGesture.connectionDragging);
          final edge = fromEnd ? link.toEdge : link.fromEdge;
          links.begin(LinkPress(event.pointer, event.position, d, fixed,
              edge ?? StudyCardTransform(fixed).nearestEdge(fixedPoint),
              reconnect: (link: link, fromEnd: fromEnd)));
        },
        onPointerMove: (event) => canvasScope.input.move(_local(event) as PointerMoveEvent),
        onPointerUp: (event) => canvasScope.input.up(_local(event)),
        onPointerCancel: (event) => canvasScope.input.up(_local(event)),
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: SizedBox.square(dimension: 36, child: Center(child: CanvasAppear(
            child: Container(width: 14, height: 14,
              decoration: BoxDecoration(shape: BoxShape.circle, color: chrome.paper,
                  border: Border.all(color: chrome.accent, width: 2.5))),
          ))),
        ),
      ),
    );
  }

  @override
  void dismissConnection() => update(() {
    editingConnectionId = null;
    edgePanel = null;
  });

  @override
  Widget connectionControls(StudyDocument d) {
    final link = d.connectionById(editingConnectionId!);
    if (link == null) return const SizedBox.shrink();
    final endpoints = CanvasConnectionEndpoints(d);
    final from = endpoints.bounds(link.from), to = endpoints.bounds(link.to);
    if (from == null || to == null) return const SizedBox.shrink();
    final editable =
        editableConnectionCard(d, link.from) != null && editableConnectionCard(d, link.to) != null;
    return Positioned.fill(
      child: AnimatedBuilder(
        animation: canvasScope.viewport.cameraRevision,
        builder: (_, _) {
          final curve = connectionPaths(
            d,
            endpoints,
            canvasScope.viewport.visibleWorld,
            links: [link],
          ).firstOrNull;
          final metric = curve?.geometry.metric;
          final middle = metric?.getTangentForOffset(metric.length / 2)?.position;
          if (middle == null) return const SizedBox.shrink();
          final anchor = middle * d.zoom + d.camera;
          final view = Offset.zero & canvasScope.viewport.size;
          if (!curve!.geometry.bounds.inflate(12 / d.zoom).overlaps(canvasScope.viewport.visibleWorld)) {
            return const SizedBox.shrink();
          }
          Offset inside(Offset p, double w, double h) => Offset(
            p.dx.clamp(8.0, math.max(8.0, view.width - w - 8)),
            p.dy.clamp(8.0, math.max(8.0, view.height - h - 8)),
          );
          // Keep the controls near the visible line even when an endpoint is offscreen.
          final top = curve.geometry.bounds.top * d.zoom + d.camera.dy;
          final width = editable ? 164.0 : 36.0;
          final bar = inside(
            Offset(
              anchor.dx - width / 2,
              math.max(64.0, math.min(anchor.dy - 58, math.max(top - 42, anchor.dy - 110))),
            ),
            width,
            80,
          );
          void change(VoidCallback action) {
            if (document != d || d.connectionById(link.id) != link || !editable) {
              return;
            }
            d.checkpointConnection(link.id);
            action();
            update(() => edgePanel = null);
            d.changed();
          }

          void panel(CanvasEdgePanel next) => update(() => edgePanel = edgePanel == next ? null : next);
          final chrome = StudyChrome.of(context);
          Widget surface(Widget child) => Material(
            color: chrome.paper,
            elevation: 2,
            shadowColor: chrome.shadow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(7),
              side: BorderSide(color: chrome.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: child,
          );
          Widget button(String title, IconData icon, VoidCallback action, {bool active = false}) =>
              IconButton(
                tooltip: title,
                onPressed: action,
                icon: Icon(icon, size: 17),
                style: canvasToolFeedback(context, color: active ? chrome.accent : chrome.inkSoft).merge(
                  IconButton.styleFrom(
                    backgroundColor: active ? chrome.accent.withValues(alpha: .1) : Colors.transparent,
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(32),
                    fixedSize: const Size.square(32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
                  ),
                ),
              );
          final directions = {
            'none': l10n.studyConnectionNone,
            'forward': l10n.studyConnectionForward,
            'both': l10n.studyConnectionBoth,
          };
          final colors = {
            0: chrome.accent,
            0xffc64a4e: const Color(0xffc64a4e),
            0xffcf7733: const Color(0xffcf7733),
            0xff9c8734: const Color(0xff9c8734),
            0xff458669: const Color(0xff458669),
            0xff487eaf: const Color(0xff487eaf),
            0xff9864a3: const Color(0xff9864a3),
          };
          Widget at(Offset p, Widget child) => Positioned(left: p.dx, top: p.dy, child: child);
          return Stack(
            children: [
              if (editable)
                for (final start in [true, false])
                  at(canvasScope.viewport.toScreen(start ? curve.geometry.start : curve.geometry.end) -
                      const Offset(18, 18),
                    _endpoint(d, link, start, start ? curve.geometry.end : curve.geometry.start)),
              at(
                bar,
                surface(
                  Padding(
                    padding: const EdgeInsets.all(2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (editable)
                          button(l10n.studyConnectionRemove, Icons.delete_outline, () {
                            change(() => d.connections.removeAt(d.connectionSlot(link.id)));
                            dismissConnection();
                          }),
                        if (editable)
                          button(
                            l10n.commonColor,
                            Icons.palette_outlined,
                            () => panel(CanvasEdgePanel.color),
                            active: edgePanel == CanvasEdgePanel.color,
                          ),
                        button(
                          l10n.studyConnectionFit,
                          Icons.zoom_out_map,
                          () => canvasScope.viewport.fitBounds(from.expandToInclude(to)),
                        ),
                        if (editable)
                          button(
                            l10n.outlineOrientation,
                            link.direction == 'both'
                                ? Icons.swap_horiz
                                : link.direction == 'none'
                                ? Icons.remove
                                : Icons.arrow_forward,
                            () => panel(CanvasEdgePanel.direction),
                            active: edgePanel == CanvasEdgePanel.direction,
                          ),
                        if (editable)
                          button(
                            l10n.studyConnectionLabel,
                            Icons.edit_outlined,
                            () => panel(CanvasEdgePanel.label),
                            active: edgePanel == CanvasEdgePanel.label,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (edgePanel == CanvasEdgePanel.color && editable)
                at(
                  inside(bar + const Offset(0, 39), 200, 32),
                  surface(
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final entry in colors.entries)
                          IconButton(
                            key: ValueKey('connection-color-${entry.key}'),
                            style: canvasToolFeedback(context).copyWith(backgroundBuilder: artworkFeedback),
                            tooltip: entry.key == 0
                                ? l10n.studyDefaultLineColor
                                : '#${entry.key.toRadixString(16).substring(2)}',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints.tightFor(width: 28, height: 32),
                            onPressed: () => entry.key == link.color
                                ? panel(CanvasEdgePanel.color)
                                : change(() => link.color = entry.key),
                            icon: DecoratedBox(
                              decoration: BoxDecoration(shape: BoxShape.circle, color: entry.value),
                              child: SizedBox.square(
                                dimension: 17,
                                child: entry.key == link.color
                                    ? const Icon(Icons.check, size: 13, color: Colors.white)
                                    : null,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (edgePanel == CanvasEdgePanel.direction && editable)
                at(
                  inside(bar + const Offset(75, 39), 96, 108),
                  surface(
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final entry in directions.entries)
                          CanvasInkTool(
                            onTap: () => entry.key == link.direction
                                ? panel(CanvasEdgePanel.direction)
                                : change(() => link.direction = entry.key),
                            child: SizedBox(
                              width: 96,
                              height: 34,
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                                children: [
                                  Text(entry.value),
                                  SizedBox(
                                    width: 16,
                                    child: entry.key == link.direction
                                        ? const Icon(Icons.check, size: 15)
                                        : null,
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              if (edgePanel == CanvasEdgePanel.label && editable)
                at(
                  inside(Offset(anchor.dx - 110, math.max(anchor.dy - 15, bar.dy + 40)), 220, 32),
                  SizedBox(
                    width: 220,
                    child: Center(
                      child: IntrinsicWidth(
                        child: surface(
                          TextFormField(
                            key: ValueKey('edit-edge-${link.id}'),
                            autofocus: true,
                            initialValue: link.label,
                            maxLength: 240,
                            textInputAction: TextInputAction.done,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: chrome.ink, fontSize: 13),
                            decoration: InputDecoration(
                              hintText: l10n.studyConnectionLabel,
                              counterText: '',
                              isDense: true,
                              border: InputBorder.none,
                              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                            ),
                            onFieldSubmitted: (value) {
                              final label = value.trim();
                              if (!checkCanvasLabel(context, label)) return;
                              if (label == link.label && link.showLabel == label.isNotEmpty) {
                                panel(CanvasEdgePanel.label);
                                return;
                              }
                              change(() {
                                link.label = label;
                                link.showLabel = label.isNotEmpty;
                              });
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
