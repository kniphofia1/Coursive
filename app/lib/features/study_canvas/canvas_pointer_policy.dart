import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/rendering.dart';

import '../../core/stylus_contact.dart';

/// The header is 36 layout pixels tall. Preserve a usable strip when zoomed
/// out, without stealing the body of a thumbnail or a magnified reader.
bool studyHeaderHit(double localY, double height, double scale) =>
    localY >= 0 &&
    localY * scale <
        (36 * scale).clamp(24.0, 48.0).clamp(0.0, height * scale * .48);

enum StudyContactOwner { paper, ink, reading, card, camera, selection }

enum StudyTool { pan, select, pen, highlighter, eraser, region }

/// Resolve once at down. Only a second finger can promote a latched drag
/// to camera navigation. A finger never inherits the drawing tool.
class CanvasPointerPolicy {
  const CanvasPointerPolicy(this.tool);
  final StudyTool tool;
  static const pens = {
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
  static const precise = {PointerDeviceKind.mouse, ...pens};
  bool get draws =>
      tool == StudyTool.pen ||
      tool == StudyTool.highlighter ||
      tool == StudyTool.eraser;
  bool selects(PointerDeviceKind? kind) =>
      tool == StudyTool.select && precise.contains(kind);
  bool activates(PointerDeviceKind? kind) =>
      tool == StudyTool.select || kind == PointerDeviceKind.touch;
  bool followsLinks(PointerDeviceKind kind) => tool == StudyTool.pan || activates(kind);
  bool preempts(PointerEvent event) => isPenKind(event.kind);
  bool readsWithDrag(PointerDeviceKind kind) =>
      kind == PointerDeviceKind.touch ||
      (tool == StudyTool.pan && pens.contains(kind));
  bool marquee(
    PointerEvent event, {
    required bool desktop,
    required bool modified,
  }) =>
      selects(event.kind) && (pens.contains(event.kind) || desktop || modified);

  static Set<PointerDeviceKind> inkDevices(bool enabled) =>
      enabled ? precise : const {};
  static bool inkContact(PointerDownEvent e, bool enabled) =>
      inkDevices(enabled).contains(e.kind) &&
      (pens.contains(e.kind) || e.buttons == kPrimaryButton);

  StudyContactOwner resolve({
    required PointerDeviceKind kind,
    bool header = false,
    bool paper = false,
    bool reading = false,
    bool panOverride = false,
    bool selected = false,
  }) {
    if (panOverride) return StudyContactOwner.camera;
    if (tool == StudyTool.select && header) return StudyContactOwner.card;
    if (readsWithDrag(kind)) {
      return reading || paper
          ? StudyContactOwner.reading
          : StudyContactOwner.camera;
    }
    if (tool == StudyTool.pan) return StudyContactOwner.camera;
    if (precise.contains(kind)) {
      if (tool == StudyTool.region) return StudyContactOwner.selection;
      if (draws) return paper ? StudyContactOwner.paper : StudyContactOwner.ink;
      if (selected && !reading && !paper) return StudyContactOwner.card;
    }
    if (reading || paper) return StudyContactOwner.reading;
    return StudyContactOwner.camera;
  }
}

/// Scroll metrics come from the actual nested viewports, including horizontal
/// tables and paged PDFs. Use only scrollables under the initial contact.
class CanvasReaderSurface extends StatefulWidget {
  const CanvasReaderSurface({
    super.key,
    required this.onDown,
    required this.child,
  });
  final void Function(PointerDownEvent, Set<Axis>) onDown;
  final Widget child;

  @override
  State<CanvasReaderSurface> createState() => _CanvasReaderSurfaceState();
}

class _CanvasReaderSurfaceState extends State<CanvasReaderSurface> {
  final _readers = <ScrollableState>{};

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (event) {
          final reader = Scrollable.maybeOf(event.context);
          if (reader != null) _readers.add(reader);
          return false;
        },
        child: Listener(
          onPointerDown: (event) {
            _readers.removeWhere((s) => !s.mounted);
            final axes = <Axis>{};
            for (final reader in _readers) {
              final p = reader.position;
              final box = reader.context.findRenderObject();
              if (p.hasContentDimensions &&
                  p.maxScrollExtent > p.minScrollExtent &&
                  box is RenderBox &&
                  box.attached &&
                  box.hasSize &&
                  box.size.contains(box.globalToLocal(event.position))) {
                axes.add(p.axis);
              }
            }
            widget.onDown(event, axes);
          },
          child: widget.child,
        ),
      );
}

class CanvasPenSelection extends StatelessWidget {
  const CanvasPenSelection({
    super.key,
    required this.enabled,
    required this.onSelection,
    required this.onCancel,
    required this.child,
  });
  final bool enabled;
  final ValueChanged<String> onSelection;
  final VoidCallback onCancel;
  final Widget child;
  @override
  // SelectionArea reserves direct dragging for a mouse. Drive its registrar
  // with the same character edges for a pen, preserving the native range,
  // mixed math/text mapping and the existing selection menu.
  Widget build(BuildContext context) {
    final registrar = SelectionContainer.maybeOf(context);
    if (registrar is! SelectionContainerDelegate) return child;
    return RawGestureDetector(
      behavior: HitTestBehavior.translucent,
      gestures: {
        if (enabled) PanGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<PanGestureRecognizer>(
              () => PanGestureRecognizer(
                supportedDevices: CanvasPointerPolicy.pens,
              ),
              (r) {
                r.dragStartBehavior = DragStartBehavior.down;
                r.onStart = (d) {
                  registrar.dispatchSelectionEvent(const ClearSelectionEvent());
                  registrar.dispatchSelectionEvent(
                    SelectionEdgeUpdateEvent.forStart(
                      globalPosition: d.globalPosition,
                    ),
                  );
                };
                r.onUpdate = (d) {
                  registrar.dispatchSelectionEvent(
                    SelectionEdgeUpdateEvent.forEnd(
                      globalPosition: d.globalPosition,
                    ),
                  );
                  onSelection(registrar.getSelectedContent()?.plainText ?? '');
                };
                r.onCancel = onCancel;
              },
            ),
      },
      child: child,
    );
  }
}
