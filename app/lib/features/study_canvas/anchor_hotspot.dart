import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'anchor_graph.dart';
import 'canvas_ports.dart';
import 'canvas_pointer_policy.dart';
import 'study_document.dart';

/// Observe taps without entering the selection, scroll or ink gesture arenas.
/// A second contact anywhere, even outside this paragraph, cancels the tap.
class AnchorHotspot extends StatefulWidget {
  const AnchorHotspot({super.key, required this.owner, required this.hit, required this.child});
  final EvidenceBase owner;
  final AnchorLink? Function(Offset) hit;
  final Widget child;

  @override
  State<AnchorHotspot> createState() => _AnchorHotspotState();
}

class _AnchorHotspotState extends State<AnchorHotspot> {
  PointerDownEvent? _down;
  AnchorLink? _edge;

  void _cancel() {
    if (_down != null) GestureBinding.instance.pointerRouter.removeGlobalRoute(_track);
    _down = null;
    _edge = null;
  }

  void _track(PointerEvent event) {
    final down = _down;
    if (down == null) return;
    if (event is PointerDownEvent && event.pointer != down.pointer ||
        event is PointerMoveEvent &&
            event.pointer == down.pointer &&
            (down.position - event.position).distance > 6 ||
        event is PointerPanZoomStartEvent ||
        event is PointerSignalEvent ||
        event is PointerCancelEvent) {
      _cancel();
    }
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: widget.owner,
    child: Listener(
      onPointerHover: (e) {
        if (e.kind != PointerDeviceKind.mouse || e.buttons != 0) return;
        final edge = widget.hit(e.position);
        if (edge != null) widget.owner.previewLink(edge, e.position, tap: false);
      },
      onPointerDown: (e) {
        if (_down != null ||
            widget.owner.canvasScope.input.contacts.active ||
            e.buttons != kPrimaryButton ||
            !CanvasPointerPolicy(widget.owner.canvasScope.tools.activeTool).followsLinks(e.kind)) {
          _cancel();
          return;
        }
        final edge = widget.hit(e.position);
        if (edge == null) {
          widget.owner.closeAnchor();
          return;
        }
        _down = e;
        _edge = edge;
        GestureBinding.instance.pointerRouter.addGlobalRoute(_track);
      },
      onPointerUp: (e) {
        final down = _down, edge = _edge;
        _cancel();
        if (down == null ||
            edge == null ||
            down.pointer != e.pointer ||
            e.timeStamp - down.timeStamp >= kLongPressTimeout ||
            (down.position - e.position).distance > 6 ||
            widget.hit(e.position) != edge) {
          return;
        }
        widget.owner.previewLink(edge, e.position, tap: true);
      },
      onPointerCancel: (_) => _cancel(),
      child: widget.child,
    ),
  );
}

/// Keep native selection for plain text. Never infer the tapped range by
/// rounding to the nearest character in the white space after a line.
class LinkedPlainText extends StatelessWidget {
  const LinkedPlainText({
    super.key,
    required this.card,
    required this.owner,
    required this.style,
    required this.onSelectionChanged,
  });
  final StudyCard card;
  final EvidenceBase owner;
  final TextStyle style;
  final SelectionChangedCallback onSelectionChanged;

  @override
  Widget build(BuildContext context) {
    final ranges = [
      for (final edge in owner.anchorGraph.outgoing(card.id))
        if (edge.source.kind == 'text')
          if (owner.anchorAt(edge.source, edge.id) case final anchor?) (edge: edge, anchor: anchor),
    ]..sort((a, b) => a.anchor.start.compareTo(b.anchor.start));
    if (ranges.isEmpty || owner.canvasScope.transfer.snapshotting) {
      if (owner.canvasScope.tools.activeTool != StudyTool.select) return Text(card.text, style: style);
      return SelectableText(card.text, style: style, onSelectionChanged: onSelectionChanged);
    }
    Widget content(Map? flash, double alpha) {
      final spans = <InlineSpan>[];
      var offset = 0;
      for (final item in ranges) {
        final a = item.anchor;
        if (a.start > offset) spans.add(TextSpan(text: card.text.substring(offset, a.start)));
        if (a.end <= offset) continue;
        final start = a.start > offset ? a.start : offset;
        final color = Theme.of(context).colorScheme.primary;
        final dim = owner.masteredTerms.value?.contains(item.edge.target.card) == true;
        spans.add(
          TextSpan(
            text: card.text.substring(start, a.end),
            style: TextStyle(
              backgroundColor: flash?['id'] == item.edge.id ? color.withValues(alpha: alpha) : null,
              decoration: TextDecoration.underline,
              decorationStyle: TextDecorationStyle.dashed,
              decorationColor: dim ? color.withValues(alpha: .38) : color,
            ),
          ),
        );
        offset = a.end;
      }
      spans.add(TextSpan(text: card.text.substring(offset)));
      return SelectableText.rich(
        TextSpan(children: spans),
        style: style,
        onSelectionChanged: onSelectionChanged,
      );
    }

    AnchorLink? hit(Offset global) {
      RenderEditable? editable;
      void visit(RenderObject object) {
        if (object is RenderEditable) {
          editable = object;
        } else if (editable == null) {
          object.visitChildren(visit);
        }
      }

      visit(context.findRenderObject()!);
      final field = editable;
      if (field == null) return null;
      final point = field.globalToLocal(global);
      for (final item in ranges) {
        final a = item.anchor;
        final boxes = field.getBoxesForSelection(TextSelection(baseOffset: a.start, extentOffset: a.end));
        if (boxes.any((box) => box.toRect().contains(point))) return item.edge;
      }
      return null;
    }

    return AnchorHotspot(
      owner: owner,
      hit: hit,
      child: ListenableBuilder(
        listenable: Listenable.merge([owner.masteredTerms, owner.evidenceFocus]),
        builder: (_, _) {
          final flash = owner.evidenceFocus.value?['anchor'] as Map?;
          final active = flash?['objectId'] == card.id;
          return TweenAnimationBuilder<double>(
            key: ObjectKey(active ? flash : null),
            tween: Tween(begin: active ? .24 : 0.0, end: 0.0),
            duration: const Duration(milliseconds: 1400),
            builder: (_, alpha, _) => content(active ? flash : null, alpha),
          );
        },
      ),
    );
  }
}
