import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/desktop_window.dart';
import '../../theme/tokens.dart';
import '../../l10n/l10n.dart';
import 'study_brush.dart';
import 'study_ink.dart';
import 'study_theme.dart';

// Stable values written to study.brush-presets.v1.
const brushNames = {
  'ballpoint': '圆珠笔',
  'fountain': '钢笔',
  'pencil': '铅笔',
  'brush': '软笔',
  'highlighter': '荧光笔',
};

Map<String, String> get localizedBrushNames => {
  'ballpoint': l10n.canvasBallpoint,
  'fountain': l10n.canvasFountain,
  'pencil': l10n.canvasPencil,
  'brush': l10n.canvasBrush,
  'highlighter': l10n.canvasHighlighter,
};

const penPalette = [
  0xff26354a,
  0xff000000,
  0xff566473,
  0xff9aa4b0,
  0xffe65365,
  0xffb72c45,
  0xffea7b3c,
  0xffffb449,
  0xffffd34f,
  0xffe4e99a,
  0xffb1d75c,
  0xff3ba97e,
  0xff2d8986,
  0xff43c9d7,
  0xff2382ce,
  0xff3c5bb3,
  0xff6254d7,
  0xff9a68ce,
  0xffc964b3,
  0xfff2a7ca,
  0xffb38e72,
  0xff7d5f4c,
  0xffffffff,
  0xffcbd4e4,
];

Map<int, String> get paperColors => {
  0xffffffff: l10n.canvasPaperWhite,
  0xfffff6dd: l10n.canvasPaperWarm,
  0xffeef5e8: l10n.canvasPaperGreen,
  0xffeef0f4: l10n.canvasPaperGrey,
};

class CanvasBrushPreview extends CustomPainter {
  CanvasBrushPreview(this.color, this.width, this.brush, this.chrome);
  final int color;
  final double width;
  final StudyBrush brush;
  final StudyChrome chrome;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    final paper = Color(color).computeLuminance() > .88 && brush.family != 'highlighter'
        ? const Color(0xff404348)
        : Colors.white;
    canvas.drawRect(Offset.zero & size, Paint()..color = paper);
    final points = [
      for (var i = 0; i < 100; i++)
        InkPoint(
          Offset(
            24 + (size.width - 48) * i / 99,
            size.height / 2 + math.sin(i / 99 * math.pi * 3) * math.min(18, size.height * .3),
          ),
          .1 + .9 * math.sin(i / 99 * math.pi),
        ),
    ];
    paintInk(
      canvas,
      points,
      color,
      width,
      brush.family == 'highlighter' ? 'highlighter' : 'pen',
      brush: brush,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(CanvasBrushPreview old) => true;
}

/// Only the foreground reacts. A selection action has a 44 dp hit target
/// over a 32 dp surface, so painting the target would spill onto the paper.
ButtonStyle canvasToolFeedback(BuildContext context, {Color? color, bool alert = false}) {
  final scheme = Theme.of(context).colorScheme;
  final normal = color ?? scheme.onSurface;
  final active = alert ? Color.lerp(normal, scheme.onSurface, .24)! : scheme.primary;
  final foreground = WidgetStateProperty.resolveWith<Color>((states) {
    if (states.contains(WidgetState.disabled)) {
      return normal.withValues(alpha: .38);
    }
    if (states.contains(WidgetState.pressed)) {
      return active.withValues(alpha: .72);
    }
    if (states.contains(WidgetState.hovered) || states.contains(WidgetState.focused)) {
      return active;
    }
    return normal;
  });
  return ButtonStyle(
    iconColor: foreground,
    foregroundColor: foreground,
    overlayColor: const WidgetStatePropertyAll(Colors.transparent),
    splashFactory: NoSplash.splashFactory,
    animationDuration: Motion.durationOf(context, Motion.short2),
  );
}

/// Pens, swatches and width samples already encode information in their colour.
Widget artworkFeedback(BuildContext context, Set<WidgetState> states, Widget? child) {
  final focused = states.contains(WidgetState.focused);
  final opacity = states.contains(WidgetState.pressed)
      ? .72
      : states.contains(WidgetState.hovered)
      ? .82
      : 1.0;
  return DecoratedBox(
    position: DecorationPosition.foreground,
    decoration: BoxDecoration(
      borderRadius: Corners.all(Corners.xs),
      border: focused ? Border.all(color: Theme.of(context).colorScheme.primary) : null,
    ),
    child: AnimatedOpacity(
      opacity: opacity,
      duration: Motion.durationOf(context, Motion.short2),
      child: child,
    ),
  );
}

/// Feed the same InkWell states to the custom-painted pen controls.
class CanvasInkTool extends StatefulWidget {
  const CanvasInkTool({super.key, this.inkKey, required this.onTap, this.onLongPress, required this.child});
  final Key? inkKey;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget child;

  @override
  State<CanvasInkTool> createState() => _CanvasInkToolState();
}

class _CanvasInkToolState extends State<CanvasInkTool> {
  final states = WidgetStatesController();
  @override
  void dispose() {
    states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<Set<WidgetState>>(
    valueListenable: states,
    builder: artworkFeedback,
    child: InkWell(
      key: widget.inkKey,
      statesController: states,
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      splashFactory: NoSplash.splashFactory,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: widget.child,
    ),
  );
}

/// Leave native macOS window controls free to receive clicks.
class CanvasMacWindowDragStrip extends StatelessWidget {
  const CanvasMacWindowDragStrip({super.key});

  @override
  Widget build(BuildContext context) => const Padding(
    padding: EdgeInsets.only(left: 80),
    child: DragToMoveArea(child: SizedBox.expand()),
  );
}

class DocumentReadingPosition extends StatefulWidget {
  const DocumentReadingPosition({
    super.key,
    required this.api,
    required this.board,
    required this.source,
    required this.buildPage,
  });
  final Api api;
  final String board, source;
  final Widget Function(Map?, ValueChanged<Map<String, dynamic>>) buildPage;

  @override
  State<DocumentReadingPosition> createState() => _DocumentReadingPositionState();
}

class _DocumentReadingPositionState extends State<DocumentReadingPosition> {
  late final material = sha256.convert(utf8.encode(widget.source)).toString();
  Map? _initial, _lastWrite;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final mark = await widget.api.studyReadingPosition(widget.board, material);
      if (mounted && mark != null && _lastWrite == null) setState(() => _initial = mark);
    } catch (e) {
      debugPrint('Could not restore Markdown reading position: $e');
    }
  }

  Future<void> _write(Map<String, dynamic> mark) async {
    if (mapEquals(_lastWrite, mark)) return;
    _lastWrite = mark;
    try {
      await widget.api.saveStudyReadingPosition(widget.board, material, mark);
    } catch (e) {
      if (identical(_lastWrite, mark)) _lastWrite = null;
      debugPrint('Could not save Markdown reading position: $e');
    }
  }

  @override
  Widget build(BuildContext context) => widget.buildPage(_initial, (m) => unawaited(_write(m)));
}

String canvasHex(int color) => (color & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase();

/// Shared by recoloring a lasso selection and saving a pen preset.
class CanvasSwatches extends StatelessWidget {
  const CanvasSwatches({super.key, required this.onPick, this.selected});
  final ValueChanged<int> onPick;
  final int? selected;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        for (final color in penPalette)
          Semantics(
            selected: color == selected,
            child: IconButton(
              tooltip: l10n.canvasColorHint(canvasHex(color)),
              style: canvasToolFeedback(context).copyWith(backgroundBuilder: artworkFeedback),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 44, height: 44),
              onPressed: () => onPick(color),
              icon: Container(
                width: Space.xxl,
                height: Space.xxl,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Color(color),
                  border: Border.all(color: cs.outlineVariant),
                ),
                child: color == selected
                    ? Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: Color(color).computeLuminance() > .18 ? Colors.black : Colors.white,
                      )
                    : null,
              ),
            ),
          ),
      ],
    );
  }
}
