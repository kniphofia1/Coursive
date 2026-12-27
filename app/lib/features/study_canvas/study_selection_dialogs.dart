import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';
import 'study_shape.dart';

class InkRecognitionDialog extends StatefulWidget {
  const InkRecognitionDialog({
    super.key,
    required this.api,
    required this.request,
  });
  final Api api;
  final Map<String, dynamic> request;
  @override
  State<InkRecognitionDialog> createState() => _InkRecognitionDialogState();
}

class _InkRecognitionDialogState extends State<InkRecognitionDialog> {
  final text = TextEditingController();
  String? run, error;
  bool busy = true, stopped = false, finished = false;
  Timer? timer;
  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final out = await widget.api.startCanvasRun(widget.request);
      run = '${out['id']}';
      if (!mounted || stopped) {
        await widget.api.cancelCanvasRun(run!);
        return;
      }
      await _poll();
    } catch (e) {
      if (mounted) {
        setState(() {
          error = errorText(e);
          busy = false;
        });
      }
    }
  }

  Future<void> _poll() async {
    try {
      final out = await widget.api.canvasRun(run!);
      if (!mounted || stopped) return;
      if (out['state'] == 'done') {
        finished = true;
        setState(() {
          text.text = '${out['answer'] ?? ''}';
          busy = false;
        });
      } else if (out['state'] == 'error' || out['state'] == 'cancelled') {
        finished = true;
        setState(() {
          error = errorText(
            ApiError(0, '${out['error'] ?? ''}'),
            fallback: l10n.studyRecognizeFailed,
          );
          busy = false;
        });
      } else {
        timer = Timer(const Duration(milliseconds: 700), _poll);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = errorText(e);
          busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    stopped = true;
    timer?.cancel();
    if (!finished && run != null) {
      unawaited(widget.api.cancelCanvasRun(run!).catchError((_) => null));
    }
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(busy ? l10n.studyRecognizeWorking : l10n.studyRecognizeReview),
    content: SizedBox(
      width: 520,
      child: busy
          ? const LinearProgressIndicator()
          : error != null
          ? Text(error!)
          : TextField(
              controller: text,
              minLines: 5,
              maxLines: 12,
              maxLength: 200000,
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.commonCancel),
      ),
      FilledButton(
        onPressed: busy || error != null
            ? null
            : () => Navigator.pop(context, text.text),
        child: Text(l10n.studyRecognizeInsert),
      ),
    ],
  );
}

class ShapeAnchorDialog extends StatefulWidget {
  const ShapeAnchorDialog({super.key, required this.shape});
  final StudyShape shape;
  @override
  State<ShapeAnchorDialog> createState() => _ShapeAnchorDialogState();
}

class _ShapeAnchorDialogState extends State<ShapeAnchorDialog> {
  late List<Offset> points = List.of(widget.shape.points);
  late final Rect bounds = points
      .map((p) => Rect.fromCircle(center: p, radius: 1))
      .reduce((a, b) => a.expandToInclude(b))
      .inflate(35);
  int? drag;
  List<Offset>? baseline;
  bool get ellipse => const {'circle', 'ellipse'}.contains(widget.shape.kind);
  List<Offset> get anchors {
    if (ellipse) {
      final b = points
          .map((p) => Rect.fromPoints(p, p))
          .reduce((a, b) => a.expandToInclude(b));
      return [b.topLeft, b.bottomRight];
    }
    return points.toSet().toList();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(l10n.studyEditShape),
    content: SizedBox(
      width: 560,
      height: 360,
      child: Column(
        children: [
          Text(l10n.studyShapeDragHint),
          Expanded(
            child: LayoutBuilder(
              builder: (ctx, constraints) {
                final scale = math.min(
                  constraints.maxWidth / bounds.width,
                  constraints.maxHeight / bounds.height,
                );
                final offset =
                    Offset(
                      (constraints.maxWidth - bounds.width * scale) / 2,
                      (constraints.maxHeight - bounds.height * scale) / 2,
                    ) -
                    bounds.topLeft * scale;
                Offset world(Offset p) => (p - offset) / scale;
                return GestureDetector(
                  key: const ValueKey('study-shape-editor'),
                  onPanStart: (e) {
                    final p = world(e.localPosition), list = anchors;
                    final nearby = [
                      for (var i = 0; i < list.length; i++)
                        if ((list[i] - p).distance * scale < 24) i,
                    ];
                    drag = nearby.firstOrNull;
                    baseline = List.of(points);
                  },
                  onPanUpdate: (e) {
                    if (drag == null) return;
                    final old = anchors[drag!];
                    var target = world(e.localPosition);
                    for (final p in anchors) {
                      if (p == old) continue;
                      if ((p.dx - target.dx).abs() * scale < 6) {
                        target = Offset(p.dx, target.dy);
                      }
                      if ((p.dy - target.dy).abs() * scale < 6) {
                        target = Offset(target.dx, p.dy);
                      }
                    }
                    if (!ellipse &&
                        anchors.any(
                          (p) => p != old && (p - target).distance * scale < 4,
                        )) {
                      return;
                    }
                    setState(() {
                      if (ellipse) {
                        final box = Rect.fromPoints(
                          anchors.first,
                          anchors.last,
                        );
                        final next = Rect.fromPoints(
                          anchors[1 - drag!],
                          target,
                        );
                        if (next.width < 4 / scale || next.height < 4 / scale) {
                          return;
                        }
                        points = [
                          for (final p in points)
                            Offset(
                              next.left +
                                  (p.dx - box.left) * next.width / box.width,
                              next.top +
                                  (p.dy - box.top) * next.height / box.height,
                            ),
                        ];
                      } else {
                        points = [
                          for (final p in points) p == old ? target : p,
                        ];
                      }
                    });
                  },
                  onPanEnd: (_) {
                    drag = null;
                    baseline = null;
                  },
                  onPanCancel: () {
                    if (baseline != null) setState(() => points = baseline!);
                    drag = null;
                    baseline = null;
                  },
                  child: CustomPaint(
                    size: constraints.biggest,
                    painter: _ShapeAnchorPainter(
                      points,
                      anchors,
                      offset,
                      scale,
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(l10n.commonCancel),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, points),
        child: Text(l10n.commonSave),
      ),
    ],
  );
}

class _ShapeAnchorPainter extends CustomPainter {
  _ShapeAnchorPainter(this.points, this.anchors, this.offset, this.scale);
  final List<Offset> points, anchors;
  final Offset offset;
  final double scale;
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xff42639a)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..moveTo(
        (points.first * scale + offset).dx,
        (points.first * scale + offset).dy,
      );
    for (final p in points.skip(1)) {
      final v = p * scale + offset;
      path.lineTo(v.dx, v.dy);
    }
    canvas.drawPath(path, line);
    for (final p in anchors) {
      final v = p * scale + offset;
      final guide = Paint()
        ..color = const Color(0x3342639a)
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 10) {
        canvas.drawLine(
          Offset(x, v.dy),
          Offset(math.min(size.width, x + 4), v.dy),
          guide,
        );
      }
      for (var y = 0.0; y < size.height; y += 10) {
        canvas.drawLine(
          Offset(v.dx, y),
          Offset(v.dx, math.min(size.height, y + 4)),
          guide,
        );
      }
      canvas.drawCircle(v, 7, Paint()..color = const Color(0xff42639a));
    }
  }

  @override
  bool shouldRepaint(_ShapeAnchorPainter old) => true;
}

class SelectionWidthDialog extends StatelessWidget {
  const SelectionWidthDialog({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      shape: RoundedSuperellipseBorder(borderRadius: Corners.all(Corners.xl)),
      scrollable: true,
      title: Text(l10n.studySelectionWidth),
      content: SizedBox(
        width: 256,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final width in [1.0, 2.0, 3.0, 5.0, 8.0, 12.0])
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: Corners.all(Corners.md),
                  ),
                ),
                onPressed: () => Navigator.pop(context, width),
                child: Row(
                  children: [
                    SizedBox(
                      width: Space.xl,
                      child: Text(
                        '${width.toInt()}',
                        style: fabricFigures(theme.textTheme.labelLarge!),
                      ),
                    ),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Container(
                        height: width,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.onSurface,
                          borderRadius: Corners.all(Corners.full),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.commonCancel),
        ),
      ],
    );
  }
}
