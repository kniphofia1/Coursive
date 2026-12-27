import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show HSLColor;

import 'study_brush.dart';
import 'study_geometry.dart';

enum InkSpace {
  world('world'),pdf('pdf_page_norm'),markdown('md_doc_local');
  const InkSpace(this.wire);
  final String wire;
  static InkSpace parse(Object? value)=>value==null?world:values.firstWhere((s)=>s.wire==value,orElse:()=>throw const FormatException('InkSpace'));
}
class InkPoint {
  const InkPoint(this.p, this.pressure);
  final Offset p;
  final double pressure;
  static InkPoint lerp(InkPoint a, InkPoint b, double t) => InkPoint(
    Offset.lerp(a.p, b.p, t)!,
    a.pressure + (b.pressure - a.pressure) * t,
  );
  List<double> json() => [p.dx, p.dy, pressure];
}

/// Transfer-only view. A typed buffer keeps isolate handoff proportional to
/// the byte count instead of traversing two heap objects per sample. Doubles
/// retain their exact precision. Never retained in the document or its history.
class PackedInkPoints extends ListBase<InkPoint> {
  PackedInkPoints(List<InkPoint> source)
    : data = Float64List(source.length * 3) {
    for (var n = 0, offset = 0; n < source.length; n++) {
      final sample = source[n];
      data[offset++] = sample.p.dx;
      data[offset++] = sample.p.dy;
      data[offset++] = sample.pressure;
    }
  }
  final Float64List data;
  @override
  int get length => data.length ~/ 3;
  @override
  set length(int value) => throw UnsupportedError('read only');
  @override
  InkPoint operator [](int i) =>
      InkPoint(Offset(data[i * 3], data[i * 3 + 1]), data[i * 3 + 2]);
  @override
  void operator []=(int i, InkPoint point) =>
      throw UnsupportedError('read only');
}

class StudyStroke {
  StudyStroke({
    required this.id,
    required this.layer,
    required this.points,
    required this.color,
    required this.width,
    this.tool = 'pen',
    this.anchor = '',
    this.page = 0,
    this.space=InkSpace.world,
    String? gesture,
    this.brush,
  }) : gesture = gesture ?? id;
  final String id, layer, tool, anchor, gesture;
  final int page;
  final InkSpace space;
  final List<InkPoint> points;
  final int color;
  final double width;
  final StudyBrush? brush;

  static const defaultColor=0xff1f3b91;
  factory StudyStroke.pdf(int page,List<Offset> samples,{String? id,String? gesture,String documentId='',String layer='main',int argb=defaultColor,double width=.003,bool square=false,bool marker=false,List? pressures,StudyBrush? brush})=>StudyStroke(
    id:id??studyId(),anchor:documentId,page:page,layer:layer,gesture:gesture,
    color:argb,width:width,tool:marker?'highlighter':'pen',space:InkSpace.pdf,
    brush:brush??StudyBrush(squareTip:square,family:marker?'highlighter':'ballpoint',pressure:0),
    points:[for(final (i,p) in samples.indexed)InkPoint(p,pressures!=null&&i<pressures.length?(pressures[i] as num).toDouble().clamp(0,1):1)],
  );
  double sampleWidth(int i) {
    if(marker)return width;
    final p=points[i].pressure;
    return width*(brush?.radiusScale(p)??(.35+.65*p));
  }
  bool get square=>brush?.squareTip??false;
  bool get marker=>tool=='highlighter';
  Map<String,dynamic> pdfAnnotation()=>{'id':id,'gesture':gesture,'page':page,'width':width,'argb':color,'square':square,'marker':marker,
    'points':[for(final p in points)[p.p.dx,p.p.dy]],'pressure':[for(final p in points)p.pressure]};
  Path? _path;
  Size? _pathSize;
  int _builtPoints = 0;
  Path pathFor(Size size, {bool live = false}) {
    // A stroke is append-only. Shape fitting and erasing create new strokes.
    if (_path == null || size != _pathSize || points.length < _builtPoints) {
      _pathSize = size;
      _builtPoints = 0;
      _path = Path();
    }
    final path = _path!;
    if (_builtPoints == 0) {
      final first = points.first.p;
      path.moveTo(first.dx * size.width, first.dy * size.height);
      path.relativeLineTo(.05, .05);
      _builtPoints = 1;
    }
    for (; _builtPoints < points.length; _builtPoints++) {
      final p = points[_builtPoints].p;
      path.lineTo(p.dx * size.width, p.dy * size.height);
    }
    return path;
  }

  // Save validation applies to every chunk, including attached annotations.
  static const minWidth = .1, maxWidth = 200.0;
  double get minScale => minWidth / width;
  double get maxScale => maxWidth / width;
  double scaledWidth(double scale) => (width * scale).clamp(minWidth, maxWidth);

  late final Rect bounds = points.fold<Rect>(
    Rect.fromCircle(center: points.first.p, radius: width),
    (r, p) => r.expandToInclude(Rect.fromCircle(center: p.p, radius: width)),
  );
  List<InkPoint> mappedPoints(Offset Function(Offset) project) => [
    for (final p in points) InkPoint(project(p.p), p.pressure),
  ];

  StudyStroke withPoints(
    List<InkPoint> samples, {
    String? id,
    double? width,
    int? color,
    String? layer,
    String? gesture,
    String? anchor,
    int? page,InkSpace? space,
    StudyBrush? brush,
  }) => StudyStroke(
    id: id ?? this.id,
    layer: layer ?? this.layer,
    points: samples,
    color: color ?? this.color,
    width: width ?? this.width,
    tool: tool,
    anchor: anchor ?? this.anchor,
    page: page??this.page,space:space??this.space,
    gesture: gesture ?? this.gesture,
    brush: brush ?? this.brush,
  );

  // A stroke may outlive its document in history. Borrow the last attached
  // collection's renderer without keeping it or the other strokes alive.
  WeakReference<StrokePictures>? _pictures;
  void attachCache(StrokePictures cache) {
    if (points.length <= 65) _pictures = cache.handle;
  }

  void detachCache(StrokePictures cache) {
    cache.remove(this);
    if (_pictures?.target == cache) _pictures = null;
  }

  void paint(Canvas canvas, {bool dark = false}) {
    final pictures = _pictures?.target;
    if (pictures == null) {
      recordInk(canvas, dark: dark);
    } else {
      pictures.paint(canvas, this, dark);
    }
  }

  /// Record the original samples once, into either a batch or a direct replay.
  void recordInk(Canvas canvas, {bool dark = false}) {
    paintInk(
      canvas,
      points,
      dark ? inkOnDark(color, tool) : color,
      width,
      tool,
      brush: brush,
      darkPaper: dark,
    );
  }

  Map<String, dynamic> json() => {
    'id': id,
    'layer': layer,
    if(space!=InkSpace.world)'space':space.wire,
    if(space==InkSpace.pdf && points.any((p)=>p.p.dx<0||p.p.dx>1||p.p.dy<0||p.p.dy>1))'margin_domain':true,
    'anchor': anchor,
    'page': page,
    'gesture': gesture,
    if (brush != null) 'brush': brush!.json(),
    'color': color,
    'width': width,
    'tool': tool,
    'points': points.map((p) => p.json()).toList(),
  };
  factory StudyStroke.fromJson(Map m) => StudyStroke(
    id: '${m['id']}',
    layer: '${m['layer']}',
    space:InkSpace.parse(m['space']),
    anchor: '${m['anchor'] ?? ''}',
    page: (m['page'] as num? ?? 0).toInt(),
    gesture: m['gesture'] as String?,
    brush: m['brush'] is Map ? StudyBrush.fromJson(m['brush'] as Map) : null,
    color: (m['color'] as num).toInt(),
    width: studyNumber(m['width'], 3),
    tool: '${m['tool']}',
    points: [
      for (final p in m['points'] as List)
        InkPoint(
          Offset(studyNumber(p[0]), studyNumber(p[1])),
          studyNumber(p[2], .5),
        ),
    ],
  );
}

/// The colour ink takes on dark paper: dark ink turns light with its hue
/// kept, so notes written on white paper stay legible in dark mode. Saved
/// colours never change; highlighters and light ink stay as they are.
int inkOnDark(int color, [String tool = 'pen']) {
  if (tool == 'highlighter') return color;
  final hsl = HSLColor.fromColor(Color(color));
  if (hsl.lightness >= .55) return color;
  return hsl
      .withLightness((1 - hsl.lightness).clamp(.74, .92))
      .toColor()
      .toARGB32();
}

/// Whether ink anchored to [type] sits on a printed page (PDF, image) that
/// keeps its light background in dark mode.
bool studyOnPrintedPage(String? type) =>
    type == 'pdf' || type == 'pdfdoc' || type == 'image';

double sampleInkWidth(double width, StudyBrush? brush, double a, double b) {
  final pressure = (a + b) * .5;
  return width * (brush?.radiusScale(pressure) ?? (.35 + .65 * pressure));
}

/// Arc-length at segment midpoints is independent of sample density.
/// Preserve punctuation and very short marks at their original pressure.
List<double>? taperProfile(
  List<InkPoint> points,
  double width,
  StudyBrush? brush,
) {
  if (brush == null || !brush.tapered || points.length < 3) return null;
  final arc = List<double>.filled(points.length, 0);
  for (var i = 1; i < points.length; i++) {
    arc[i] = arc[i - 1] + (points[i].p - points[i - 1].p).distance;
  }
  final total = arc.last;
  if (total < math.max(14, width * 5)) return null;
  double weight(double distance, double amount) {
    if (amount <= 0) return 1;
    final length = math.min(total * .42, width * (2 + amount * 6));
    final t = (distance / length).clamp(0.0, 1.0);
    return 1 - .93 * amount * (1 - t) * (1 - t);
  }

  for (var i = arc.length - 1; i > 0; i--) {
    final mid = (arc[i] + arc[i - 1]) * .5;
    arc[i] =
        weight(mid, brush.taperStart) * weight(total - mid, brush.taperEnd);
  }
  return arc;
}

void paintInk(
  Canvas canvas,
  List<InkPoint> points,
  int color,
  double width,
  String tool, {
  bool darkPaper = false,
  Path? markerPath,
  StudyBrush? brush,
}) {
  if (points.isEmpty) return;
  final paint = Paint()
    ..color = Color(color)
        .withValues(alpha: brush?.opacity ?? (tool == 'highlighter' ? .3 : 1))
    ..blendMode = tool == 'highlighter' && !darkPaper
        ? BlendMode.darken
        : BlendMode.srcOver
    ..strokeCap = brush?.squareTip == true ? StrokeCap.square : StrokeCap.round
    ..strokeJoin = StrokeJoin.round;
  if (points.length == 1) {
    if (tool == 'highlighter' && brush?.squareTip == true) {
      canvas.drawRect(
        Rect.fromCenter(center: points.first.p, width: width, height: width),
        paint,
      );
    } else {
      canvas.drawCircle(points.first.p, width * .5, paint);
    }
    return;
  }
  if (tool == 'highlighter') {
    final path =
        markerPath ?? (Path()..moveTo(points.first.p.dx, points.first.p.dy));
    if (markerPath == null) {
      for (final point in points.skip(1)) {
        path.lineTo(point.p.dx, point.p.dy);
      }
    }
    canvas.drawPath(
      path,
      paint
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
    );
    return;
  }
  // A constant-width opaque round pen has the same outline along a single
  // round-joined path. Submit it once, including when replaying legacy ink.
  final taper = taperProfile(points, width, brush);
  final fixedWidth =
      brush?.family == 'ballpoint' ||
      brush?.pressure == 0 ||
      points.every((p) => p.pressure == points.first.pressure);
  if (taper == null &&
      fixedWidth &&
      brush?.family != 'pencil' &&
      brush?.squareTip != true &&
      (brush?.opacity ?? 1) == 1 &&
      points.length > 2) {
    paint.strokeWidth =
        width *
        (brush?.radiusScale(points.first.pressure) ??
            (.35 + .65 * points.first.pressure));
    final path = Path()..moveTo(points.first.p.dx, points.first.p.dy);
    var hasLength = false;
    for (final p in points.skip(1)) {
      hasLength |= p.p != points.first.p;
      path.lineTo(p.p.dx, p.p.dy);
    }
    if (hasLength) {
      canvas.drawPath(path, paint..style = PaintingStyle.stroke);
    } else {
      canvas.drawCircle(points.first.p, paint.strokeWidth / 2, paint);
    }
    return;
  }
  // Adjacent pressure samples with nearly identical radii share a stroked
  // path. The original samples still drive editing, export and subsequent zoom.
  if (points.length >= 4 &&
      brush?.family != 'pencil' &&
      brush?.squareTip != true &&
      (brush?.opacity ?? 1) == 1) {
    final tolerance = math.min(.06, width * .025);
    var path = Path()..moveTo(points.first.p.dx, points.first.p.dy);
    double? runWidth;
    paint.style = PaintingStyle.stroke;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], b = points[i];
      final next =
          sampleInkWidth(width, brush, a.pressure, b.pressure) *
          (taper?[i] ?? 1);
      if (runWidth != null && (runWidth - next).abs() > tolerance) {
        canvas.drawPath(path, paint..strokeWidth = runWidth);
        path = Path()..moveTo(a.p.dx, a.p.dy);
        runWidth = null;
      }
      runWidth ??= next;
      path.lineTo(b.p.dx, b.p.dy);
    }
    canvas.drawPath(path, paint..strokeWidth = runWidth!);
    return;
  }
  for (var i = 1; i < points.length; i++) {
    paint.strokeWidth =
        sampleInkWidth(
          width,
          brush,
          points[i - 1].pressure,
          points[i].pressure,
        ) *
        (taper?[i] ?? 1);
    canvas.drawLine(points[i - 1].p, points[i].p, paint);
    if (brush?.family == 'pencil') {
      final delta = points[i].p - points[i - 1].p;
      if (delta.distance > 0) {
        final normal =
            Offset(-delta.dy, delta.dx) /
            delta.distance *
            paint.strokeWidth *
            .22;
        final grain = Paint()
          ..color = Color(color).withValues(alpha: brush!.opacity * .18)
          ..strokeWidth = math.max(.25, width * .08);
        canvas.drawLine(points[i - 1].p + normal, points[i].p + normal, grain);
      }
    }
  }
}

Path studyStrokeOutline(StudyStroke stroke) {
  final outline = Path();
  final points = stroke.points;
  final taper = taperProfile(points, stroke.width, stroke.brush);
  if (points.isEmpty) return outline;
  if (points.length == 1) {
    final dab = Rect.fromCircle(center: points.first.p, radius: stroke.width / 2);
    if (stroke.marker && stroke.square) return outline..addRect(dab);
    return outline..addOval(dab);
  }
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    final pressure = (a.pressure + b.pressure) / 2;
    final radius =
        (taper?[i] ?? 1) *
        stroke.width /
        2 *
        (stroke.tool == 'highlighter'
            ? 1
            : stroke.brush?.radiusScale(pressure) ?? (.35 + .65 * pressure));
    final delta = b.p - a.p;
    if (delta.distance == 0) {
      outline.addOval(Rect.fromCircle(center: a.p, radius: radius));
      continue;
    }
    final tangent = delta / delta.distance;
    final normal = Offset(-tangent.dy, tangent.dx) * radius;
    final square = stroke.brush?.squareTip == true;
    final start =
        a.p -
        (square && (stroke.tool != 'highlighter' || i == 1)
            ? tangent * radius
            : Offset.zero);
    final end =
        b.p +
        (square && (stroke.tool != 'highlighter' || i == points.length - 1)
            ? tangent * radius
            : Offset.zero);
    // Clockwise contours share a winding with addOval.
    outline.addPolygon([
      start - normal,
      end - normal,
      end + normal,
      start + normal,
    ], true);
    if (!square || stroke.tool == 'highlighter' && i > 1) {
      outline.addOval(Rect.fromCircle(center: a.p, radius: radius));
    }
    if (!square || stroke.tool == 'highlighter' && i < points.length - 1) {
      outline.addOval(Rect.fromCircle(center: b.p, radius: radius));
    }
  }
  return outline;
}

// Readers draw individual document strokes. The canvas records batches via
// recordInk instead, so recording a batch never populates this cache.
class StrokePictures {
  static const _limit = 2048;
  Map<StudyStroke, (Picture, bool)>? _live = Map.identity();
  late final handle = WeakReference(this);

  void paint(Canvas canvas, StudyStroke ink, bool dark) {
    final entries = _live;
    if (entries == null) {
      ink.recordInk(canvas, dark: dark);
      return;
    }
    final old = entries[ink];
    if (old != null && old.$2 == dark) {
      canvas.drawPicture(old.$1);
      return;
    }
    if (old != null) remove(ink);
    if (entries.length >= _limit) remove(entries.keys.first);
    final recorder = PictureRecorder();
    ink.recordInk(Canvas(recorder), dark: dark);
    final picture = recorder.endRecording();
    entries[ink] = (picture, dark);
    canvas.drawPicture(picture);
  }

  void remove(StudyStroke ink) => _live?.remove(ink)?.$1.dispose();

  void dispose() {
    final entries = _live;
    if (entries == null) return;
    _live = null;
    for (final entry in entries.values) {
      entry.$1.dispose();
    }
  }
}
