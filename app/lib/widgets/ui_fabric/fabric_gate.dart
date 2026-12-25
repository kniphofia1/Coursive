import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'fabric_context.dart';

/// The canvas receives raw pen events at its ancestor listener. Resolve the
/// gesture arena at touchdown so a tap or slider cannot claim the same stroke.
class FabricGate extends StatefulWidget {
  const FabricGate({super.key, required this.host, required this.child});
  final UiFabricContext host;
  final Widget child;
  @override
  State<FabricGate> createState() => _FabricGateState();
}

class _FabricGateState extends State<FabricGate> {
  final _down = <int>{};
  static const pens = {
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
  void _release(PointerEvent e) {
    if (_down.remove(e.pointer) && _down.isEmpty) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final host = widget.host;
    final blocked = !host.interactive || _down.isNotEmpty;
    final gated = ExcludeFocus(
      excluding: blocked,
      child: IgnorePointer(ignoring: blocked, child: widget.child),
    );
    if (host.surface != UiFabricSurface.canvas &&
        host.surface != UiFabricSurface.aside) {
      return gated;
    }
    return Listener(
      // Keep receiving pen contacts while the first stroke covers the child.
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        if (pens.contains(e.kind) &&
            _down.add(e.pointer) &&
            _down.length == 1) {
          setState(() {});
        }
      },
      onPointerUp: _release,
      onPointerCancel: _release,
      child: RawGestureDetector(
        gestures: {
          EagerGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
                () => EagerGestureRecognizer(supportedDevices: pens),
                (_) {},
              ),
        },
        child: gated,
      ),
    );
  }
}
