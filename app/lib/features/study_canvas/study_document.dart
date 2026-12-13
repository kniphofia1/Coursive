import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show HSLColor;

import '../../l10n/l10n.dart';
import '../../core/ink_erase.dart';
import 'study_content.dart';
import '../plugins/selection_context.dart';
import '../plugins/srs.dart';
import 'spatial_list.dart';
import 'study_brush.dart';
import 'study_plugin_objects.dart';
export 'study_content.dart';
export 'study_brush.dart';
export 'study_plugin_objects.dart';

part 'study_document_index.dart';
part 'study_history.dart';
part 'study_learning.dart';
part 'study_transcript.dart';

String studyId() =>
    '${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${_nextId++}';
int _nextId = 0;
double _n(dynamic v, [double fallback = 0]) =>
    v is num && v.isFinite ? v.toDouble() : fallback;

class StudyLayer {
  StudyLayer(this.id, this.name, {this.visible = true, this.locked = false});
  final String id;
  String name;
  bool visible, locked;
  StudyLayer copy() => StudyLayer(id, name, visible: visible, locked: locked);
  Map<String, dynamic> json() => {
    'id': id,
    'name': name,
    'visible': visible,
    'locked': locked,
  };
}

class StudyCard {
  StudyCard({
    required this.id,
    required this.type,
    required this.layer,
    required this._rect,
    this.title = '',
    this.headerTitle = '',
    this.format = '',
    this.text = '',
    this.path = '',
    this.source = '',
    this.documentId = '',
    this.page = 0,
    this.pageCount = 0,
    this.pageAspect = .75,
    this.textBoxes = const [],
    this._generation = '',
    this.conversationId = '',
    this.sourceLectureId = '',
    this.originalPath = '',
    this.pdfColumn = '',
    this.pdfPaged = false,
    this.collapsed = false,
    this.positionLocked = false,
    this.expandedH = 0,
    this.quarterTurns = 0,
    this._rotation = 0,
    this.contentScale = 1,
    this.origin,
    this.originAnchor,
    this.srs,
    this.transcript,
    List<StudyBlock>? blocks,
    List<StudyAnchor>? sources,
    Map<String, String>? responses,
  }) : responses = responses ?? {},
       blocks = blocks ?? [],
       sources = sources ?? [];
  final String id, type;
  String layer, title, headerTitle, text, path, source, format;
  // A card may be shared by a fixture or a second in-memory document.
  final _indexes = <_CardIndex>{};
  void _geometryChanged() {
    for (final index in _indexes) {
      index.moved(this);
    }
  }
  Rect _rect;
  Rect get rect => _rect;
  set rect(Rect value) {
    if (_rect == value) return;
    _rect = value;
    _geometryChanged();
  }
  String documentId, _generation, conversationId, sourceLectureId, originalPath;
  String get generation => _generation;
  set generation(String value) {
    _generation = value;
    _geometryChanged();
  }
  String pdfColumn;
  bool pdfPaged;
  // Set on a card copied from another canvas.
  final StudyOrigin? origin;
  final PdfOrigin? originAnchor;
  StudySrs? srs;
  final StudyTranscript? transcript;
  bool collapsed;
  bool positionLocked;
  /// Saved expanded height in canvas units, before quarter-turn rotation.
  double expandedH;
  double get expandedLayoutHeight => expandedH / contentScale;
  // A folded aside is drawn at its title width. The saved frame keeps the
  // unfolded layout width so opening an older canvas needs no migration.
  double? unfoldedLayoutWidth;

  Rect withLayoutWidth(double width) {
    final worldWidth = width * contentScale;
    final delta = (worldWidth - contentRect.width) / 2;
    final angle = rotation + quarterTurns * math.pi / 2;
    return Rect.fromCenter(
      center: rect.center + Offset(delta * math.cos(angle), delta * math.sin(angle)),
      width: quarterTurns.isEven ? worldWidth : rect.width,
      height: quarterTurns.isEven ? rect.height : worldWidth,
    );
  }
  int page, pageCount, quarterTurns;
  double _rotation, contentScale;
  double get rotation => _rotation;
  set rotation(double value) {
    if (_rotation == value) return;
    _rotation = value;
    _geometryChanged();
  }
  double pageAspect;
  Offset mapWorld(Offset world, double angle) {
    final v = world - rect.center;
    return rect.center +
        Offset(
          v.dx * math.cos(angle) - v.dy * math.sin(angle),
          v.dx * math.sin(angle) + v.dy * math.cos(angle),
        );
  }

  List<Offset> get corners => [
    for (final p in [
      rect.topLeft,
      rect.topRight,
      rect.bottomRight,
      rect.bottomLeft,
    ])
      mapWorld(p, rotation),
  ];
  Rect get visualBounds {
    if (rotation == 0) return rect;
    final points = corners;
    return points
        .skip(1)
        .fold(
          Rect.fromPoints(points.first, points.first),
          (r, p) => r.expandToInclude(Rect.fromPoints(p, p)),
        );
  }

  /// Contact with the boundary counts, including the lasso's closing segment.
  static const lassoTolerance = 1e-7;

  bool touchesLasso(List<Offset> polygon, Path loop, Rect bounds) {
    if (polygon.length < 3) return false;
    const tolerance = lassoTolerance;
    if (!visualBounds.inflate(tolerance).overlaps(bounds)) return false;
    final frame = corners;
    if (loop.contains(frame.first) || containsWorld(polygon.first)) return true;
    for (var i = 0; i < polygon.length; i++) {
      final a = polygon[i], b = polygon[(i + 1) % polygon.length];
      for (var j = 0; j < frame.length; j++) {
        if (_segmentsNear(a, b, frame[j], frame[(j + 1) % frame.length], tolerance)) {
          return true;
        }
      }
    }
    return false;
  }

  Rect get contentRect => quarterTurns.isEven
      ? rect
      : Rect.fromCenter(
          center: rect.center,
          width: rect.height,
          height: rect.width,
        );
  Offset contentPoint(Offset p) =>
      mapWorld(p, -rotation - quarterTurns * math.pi / 2);
  bool containsWorld(Offset p) => rect.contains(mapWorld(p, -rotation));
  List<Map> textBoxes;
  List<StudyBlock> blocks;
  List<StudyAnchor> sources;
  Map<String, String> responses;
  bool get lessonNote => type == 'text' && generation == 'lesson-note' && RegExp(r'^lesson-[0-9a-f]{32}$').hasMatch(documentId);
  bool get linkedNote => type == 'text' && generation == 'linked-note' && documentId.isNotEmpty;
  bool get importControl => transcript != null || const {'import-pending', 'office-original', 'file-original', 'web-link', 'audio-recording'}.contains(generation);
  bool get assistantMarkdown => format == 'markdown' || lessonNote || pinnedAnswer;
  bool get markdownReader =>
      type == 'text' &&
      (format == 'markdown' || format != 'text' && (lessonNote || linkedNote || pinnedAnswer ||
          source.toLowerCase().endsWith('.md') ||
          source.toLowerCase().endsWith('.markdown')));
  bool get passageAside => type == 'conversation' && generation == 'markdown-aside';
  bool get selectionAside => type == 'conversation' && generation == 'selection-aside';
  bool get canvasAside => passageAside || selectionAside;
  // For asides, a zero saved expanded height means fit the content.
  bool get fitsAsideHeight => derivedAsideCard && expandedH == 0;
  bool get passageNote => type == 'text' && (generation == 'markdown-annotation' || generation == 'pdf-annotation');
  bool get passageLinked => canvasAside || passageNote;
  bool get textPinnedAnswer => type == 'text' && pinnedAnswer;
  bool get derivedAsideCard => passageLinked || textPinnedAnswer;
  bool get onCanvas => type != 'conversation' || canvasAside;
  bool get duplicable => type != 'lecture' && type != 'conversation';
  bool get readerCard => generated || markdownReader;
  bool get readingSurface =>
      readerCard || canvasAside || type == 'text' || type == 'pdf' || type == 'pdfdoc';
  bool get pinnedAnswer =>
      (type == 'text' || type == 'practice') &&
      generation.startsWith('canvas-turn:');
  bool get handout => type == 'practice' && pinnedAnswer;
  bool get generated =>
      const {'note', 'explanation', 'knowledge', 'practice'}.contains(type);
  String get contentText {
    final value = generated ? blocks.map((b) => b.plainText).join('\n') : text;
    final keys = responses.keys.toList()..sort();
    return responses.isEmpty
        ? value
        : '$value\n用户作答\n${keys.map((k) => '$k: ${responses[k]}').join('\n')}';
  }

  factory StudyCard.fromJson(Map m) {
    final card = StudyCard(
      id: '${m['id']}',
      type: '${m['type']}',
      layer: '${m['layer']}',
      rect: Rect.fromLTWH(
        _n(m['x']),
        _n(m['y']),
        _n(m['w'], 600),
        _n(m['h'], 440),
      ),
      title: '${m['title'] ?? ''}',
      headerTitle: '${m['header_title'] ?? ''}',
      format: '${m['format'] ?? ''}',
      text: '${m['text'] ?? ''}',
      path: '${m['path'] ?? ''}',
      source: '${m['source'] ?? ''}',
      documentId: '${m['document_id'] ?? m['source'] ?? ''}',
      page: (m['page'] as num? ?? 0).toInt(),
      pageCount: (m['page_count'] as num? ?? 0).toInt(),
      pageAspect: _n(m['page_aspect'], .75),
      textBoxes: (m['text_boxes'] as List? ?? []).cast<Map>(),
      generation: '${m['generation'] ?? ''}',
      conversationId: '${m['conversation_id'] ?? ''}',
      sourceLectureId: '${m['source_lecture_id'] ?? ''}',
      originalPath: '${m['original_path'] ?? ''}',
      pdfColumn: '${m['pdf_column'] ?? ''}',
      pdfPaged: m['pdf_paged'] == true,
      collapsed: m['collapsed'] == true,
      positionLocked: m['position_locked'] == true,
      expandedH: _n(m['expanded_h']),
      rotation: _n(m['rotation']),
      contentScale: _n(m['content_scale'], 1),
      quarterTurns: (m['quarter_turns'] as num? ?? 0).toInt(),
      origin: StudyOrigin.fromJson(m['origin']),
      originAnchor: PdfOrigin.read(m['origin_anchor']),
      srs: StudySrs.read(m['srs']),
      transcript: StudyTranscript.read(m['transcript']),
      responses: Map<String, String>.from(m['responses'] as Map? ?? {}),
      blocks: [
        for (final b in m['blocks'] as List? ?? [])
          StudyBlock.fromJson(b as Map),
      ],
      sources: [
        for (final a in m['sources'] as List? ?? [])
          StudyAnchor.fromJson(a as Map),
      ],
    );
    if (card.textPinnedAnswer &&
        !card.collapsed &&
        card.expandedH == 0 &&
        m['fit_content'] != true) {
      final height = card.contentRect.height;
      if ((height - 240).abs() > .01 && (height - 300).abs() > .01) {
        card.expandedH = height;
      }
    }
    return card;
  }

  StudyCard copy({String? id}) => StudyCard(
    id: id ?? this.id,
    type: type,
    layer: layer,
    rect: rect,
    title: title,
    headerTitle: headerTitle,
    format: format,
    text: text,
    path: path,
    source: source,
    documentId: documentId,
    page: page,
    pageCount: pageCount,
    pageAspect: pageAspect,
    textBoxes: [for (final box in textBoxes) Map.of(box)],
    generation: generation,
    conversationId: conversationId,
    sourceLectureId: sourceLectureId,
    originalPath: originalPath,
    pdfColumn: pdfColumn,
    pdfPaged: pdfPaged,
    collapsed: collapsed,
    positionLocked: positionLocked,
    expandedH: expandedH,
    quarterTurns: quarterTurns,
    rotation: rotation,
    contentScale: contentScale,
    origin: origin,
    originAnchor: originAnchor,
    srs: srs,
    transcript: transcript,
    blocks: [for (final block in blocks) block.copy()],
    sources: List.of(sources),
    responses: Map.of(responses),
  )..unfoldedLayoutWidth = unfoldedLayoutWidth;
  Map<String, dynamic> json() {
    final frame = collapsed && unfoldedLayoutWidth != null
        ? withLayoutWidth(unfoldedLayoutWidth!)
        : rect;
    return {
    'id': id,
    'type': type,
    'layer': layer,
    'x': frame.left,
    'y': frame.top,
    'w': frame.width,
    'h': frame.height,
    'title': title,
    if (headerTitle.isNotEmpty) 'header_title': headerTitle,
    if (format.isNotEmpty) 'format': format,
    if (!linkedNote) 'text': text,
    'path': path,
    'source': source,
    'document_id': documentId,
    'page': page,
    'page_count': pageCount,
    'page_aspect': pageAspect,
    'text_boxes': textBoxes,
    'generation': generation,
    'conversation_id': conversationId,
    'source_lecture_id': sourceLectureId,
    'original_path': originalPath,
    if (pdfColumn.isNotEmpty) 'pdf_column': pdfColumn,
    if (pdfPaged) 'pdf_paged': true,
    'collapsed': collapsed,
    if (positionLocked) 'position_locked': true,
    'expanded_h': expandedH,
    if (textPinnedAnswer && fitsAsideHeight) 'fit_content': true,
    if (rotation != 0) 'rotation': rotation,
    if (contentScale != 1) 'content_scale': contentScale,
    if (quarterTurns != 0) 'quarter_turns': quarterTurns,
    if (origin != null) 'origin': origin!.json(),
    if (originAnchor != null) 'origin_anchor': originAnchor!.json(),
    if (srs != null) 'srs': srs!.json(),
    if (transcript != null) 'transcript': transcript!.json(),
    'responses': responses,
    'blocks': blocks.map((b) => b.json()).toList(),
    'sources': sources.map((a) => a.json()).toList(),
    };
  }
}

/// The card a copy was made from, at the source canvas's revision then.
class PdfOrigin {
  const PdfOrigin(this.cardId, this.source, this.first, this.last);
  final String cardId, source;
  final int first, last;

  static PdfOrigin? read(Object? value) => switch (value) {
    {'object_id': String id, 'source': String file, 'first_page': int a, 'last_page': int b}
        when a > 0 && b >= a && b <= 5000 => PdfOrigin(id, file, a, b),
    _ => null,
  };

  Map<String, dynamic> json() => {
    'object_id': cardId,
    'source': source,
    'first_page': first,
    'last_page': last,
  };
}

class StudyOrigin {
  const StudyOrigin(this.canvasId, this.cardId, this.revision, this.forkedAt);
  final String canvasId, cardId;
  final int revision, forkedAt;
  bool get notebook => canvasId.startsWith('nb:');
  String get rawCanvasId => canvasId.substring(canvasId.indexOf(':') + 1);
  static StudyOrigin? fromJson(Object? m) => m is Map && m['canvas_id'] is String && m['card_id'] is String
      ? StudyOrigin(
          m['canvas_id'] as String,
          m['card_id'] as String,
          (m['revision'] as num? ?? 0).toInt(),
          (m['forked_at'] as num? ?? 0).toInt(),
        )
      : null;
  Map<String, dynamic> json() => {
    'canvas_id': canvasId,
    'card_id': cardId,
    'revision': revision,
    'forked_at': forkedAt,
  };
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
class _PackedPoints extends ListBase<InkPoint> {
  _PackedPoints(List<InkPoint> source) : data = Float64List(source.length * 3) {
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
    String? gesture,
    this.brush,
  }) : gesture = gesture ?? id;
  final String id, layer, tool, anchor, gesture;
  final int page;
  final List<InkPoint> points;
  final int color;
  final double width;
  final StudyBrush? brush;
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
  }) => StudyStroke(
    id: id ?? this.id,
    layer: layer ?? this.layer,
    points: samples,
    color: color ?? this.color,
    width: width ?? this.width,
    tool: tool,
    anchor: anchor ?? this.anchor,
    page: page,
    gesture: gesture ?? this.gesture,
    brush: brush,
  );

  // A stroke may outlive its document in history. Borrow the last attached
  // collection's renderer without keeping it or the other strokes alive.
  WeakReference<_StrokePictures>? _pictures;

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
    anchor: '${m['anchor'] ?? ''}',
    page: (m['page'] as num? ?? 0).toInt(),
    gesture: m['gesture'] as String?,
    brush: m['brush'] is Map ? StudyBrush.fromJson(m['brush'] as Map) : null,
    color: (m['color'] as num).toInt(),
    width: _n(m['width'], 3),
    tool: '${m['tool']}',
    points: [
      for (final p in m['points'] as List)
        InkPoint(Offset(_n(p[0]), _n(p[1])), _n(p[2], .5)),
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
    final path = markerPath ?? (Path()..moveTo(points.first.p.dx, points.first.p.dy));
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
  final fixedWidth =
      brush?.family == 'ballpoint' ||
      brush?.pressure == 0 ||
      points.every((p) => p.pressure == points.first.pressure);
  if (fixedWidth &&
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
  if (points.length >= 4 && brush?.family != 'pencil' &&
      brush?.squareTip != true && (brush?.opacity ?? 1) == 1) {
    final tolerance = math.min(.06, width * .025);
    var path = Path()..moveTo(points.first.p.dx, points.first.p.dy);
    double? runWidth;
    paint.style = PaintingStyle.stroke;
    for (var i = 1; i < points.length; i++) {
      final a = points[i-1], b = points[i];
      final pressure = (a.pressure + b.pressure) * .5;
      final next = width * (brush?.radiusScale(pressure) ?? (.35 + .65 * pressure));
      if (runWidth != null && (runWidth-next).abs() > tolerance) {
        canvas.drawPath(path, paint..strokeWidth = runWidth);
        path = Path()..moveTo(a.p.dx, a.p.dy);
        runWidth = null;
      }
      runWidth ??= next;
      path.lineTo(b.p.dx,b.p.dy);
    }
    canvas.drawPath(path, paint..strokeWidth = runWidth!);
    return;
  }
  for (var i = 1; i < points.length; i++) {
    paint.strokeWidth =
        width *
        (brush != null
            ? brush.radiusScale(
                (points[i].pressure + points[i - 1].pressure) / 2,
              )
            : tool == 'highlighter'
            ? 1
            : .35 + .65 * (points[i].pressure + points[i - 1].pressure) / 2);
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

class StudyDocument extends ChangeNotifier {
  static const currentFormatVersion = 9;
  static const _positionLockFormat = 8;
  int revision = 0, edit = 0, formatVersion = 3;

  /// The plugin-object revision a plugin batch is checked against. It moves on
  /// every change to [pluginObjects], undo and redo included, and is not saved.
  int pluginRevision = 0;
  String baseHash = "";
  // Historical receipts survive saves but do not participate in canvas edits.
  Set<String> _legacyAppliedRuns = const {};
  Offset _savedCamera = const Offset(40, 70);
  // A soft keyboard briefly reveals the focused composer on this device.
  double keyboardLift = 0;
  Offset get camera => _savedCamera - Offset(0, keyboardLift);
  set camera(Offset value) {
    _savedCamera = value;
    keyboardLift = 0;
  }
  double zoom = .75;
  String activeLayer = 'main';
  List<StudyLayer> layers = [StudyLayer('main', l10n.studyDefaultLayer)];
  final _cards = _CardIndex();
  List<StudyCard> get cards => _cards;
  set cards(List<StudyCard> values) =>
      _cards.replaceRange(0, _cards.length, values);
  Iterable<StudyCard> get derivedCards => _cards.ordered(_cards.derived);
  StudyCard? cardById(String id) => _cards.byId(id);
  Iterable<StudyCard> cardsIn(Rect area, {Iterable<String> include = const []}) =>
      _cards.within(area, include: include);
  Iterable<StudyCard> cardsInLasso(List<Offset> polygon, Rect bounds) {
    // The narrow test includes tangencies. A strict bounds overlap would
    // discard a card when the lasso touches exactly one of its corners.
    final loop = Path()..addPolygon(polygon, true);
    return cardsIn(bounds.inflate(StudyCard.lassoTolerance)).where(
      (card) => card.onCanvas && visible(card.layer) && card.touchesLasso(polygon, loop, bounds),
    );
  }

  Iterable<StudyCard> cardsById(Iterable<String> ids) => _cards.ordered(ids);
  StudyCard? cardAt(Offset p) => cardsIn(Rect.fromCircle(center: p, radius: .001))
      .where((c) => c.onCanvas && visible(c.layer) && c.containsWorld(p))
      .lastOrNull;
  int inkPage(String id) {
    final card = cardById(id);
    return card?.type == 'pdfdoc' ? card!.page : 0;
  }
  StudyStroke? strokeById(String id) => _ink.byId(id);
  int strokeSlot(String id) => _ink.indexOfId(id);
  List<StudyStroke> selectedInk(Set<String> cards, Set<String> ink) {
    final ids = {...ink, for (final id in cards) ...?_ink._anchors[id]};
    return _ink.ordered(ids).toList();
  }

  _IndexedStrokes _ink = _IndexedStrokes(const []);
  List<StudyStroke> get strokes => _ink;
  set strokes(List<StudyStroke> value) {
    _ink.pictures.dispose();
    _ink = _IndexedStrokes(value);
  }
  Rect? linkedInkBounds(Iterable<String> ids, {Rect? region, Rect Function(StudyStroke)? project}) {
    Rect? bounds;
    for (final id in ids) {
      final stroke = _ink.byId(id);
      if (stroke == null || !visible(stroke.layer)) return null;
      final box = project?.call(stroke) ?? stroke.bounds;
      bounds = bounds?.expandToInclude(box) ?? box;
    }
    if (bounds == null || region == null) return bounds;
    return Rect.fromLTWH(
      bounds.left + region.left * bounds.width,
      bounds.top + region.top * bounds.height,
      region.width * bounds.width,
      region.height * bounds.height,
    ).intersect(bounds);
  }

  int get inkPointCount => _ink.pointCount;
  Iterable<StudyStroke> inkIn(Rect area, {Iterable<String> include = const []}) =>
      _ink.within(area, include: include);
  Iterable<StudyStroke> inkOnCard(String id) => _ink.anchored(id);
  late final _edges = _ConnectionIndex((id) =>
      cardById(id)?.visualBounds ?? _plugins.byId(id)?.rect);
  List<StudyConnection> get connections => _edges;
  set connections(List<StudyConnection> values) =>
      _edges.replaceRange(0, _edges.length, values);
  int connectionSlot(String id) => _edges.indexOfId(id);
  StudyConnection? connectionById(String id) => _edges.byId(id);
  Iterable<StudyConnection> connectionsFor(Iterable<String> ids) =>
      _edges.ordered({for (final id in ids) ...?_edges.adjacent[id]});
  Iterable<StudyConnection> connectionsIn(Rect area) =>
      _edges.within(area.inflate(math.max(120 / zoom, 60)));


  /// Persistent plugin output (`pluginfabric.CanvasObject`), saved as
  /// `plugin_objects` in format 5. The canvas draws them and never hit-tests
  /// them, so they cannot take a stroke or a selection.
  final _plugins = SpatialList<StudyPluginObject>((o) => o.id, (o) => o.rect);
  List<StudyPluginObject> get pluginObjects => _plugins;
  set pluginObjects(List<StudyPluginObject> values) =>
      _plugins.replaceRange(0, _plugins.length, values);
  StudyPluginObject? pluginById(String id) => _plugins.byId(id);
  Iterable<StudyPluginObject> pluginsIn(Rect area) => _plugins.within(area);
  List<_UndoStep> _undo = [];
  final _redo = <_DocumentUndo>[];

  void inheritUndo(StudyDocument previous, {required bool keepSnapshots}) {
    _undo = previous._undo;
    if (!keepSnapshots) discardSnapshotUndo();
  }

  void discardSnapshotUndo() {
    _undo.removeWhere((step) => step is _DocumentUndo);
    _redo.clear();
  }

  void addReceiptUndo(String key, int time, Future<void> Function() apply) {
    if (_undo.whereType<_ReceiptUndo>().any((s) => s.key == key)) return;
    final step = _ReceiptUndo(key, apply, time);
    final next = _undo.indexWhere((s) => s.time > time);
    _undo.insert(next < 0 ? _undo.length : next, step);
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
  }

  void removeReceiptUndo(String key) {
    _undo.removeWhere((s) => s is _ReceiptUndo && s.key == key);
    _redo.clear();
  }

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool visible(String id) => layers.any((a) => a.id == id && a.visible);
  bool strokeVisible(StudyStroke s) {
    if (!visible(s.layer)) return false;
    if (s.anchor.isEmpty) return true;
    final card = cardById(s.anchor);
    return card == null ||
        (!card.collapsed && (s.page == 0 || card.page == s.page));
  }

  bool editable(String id) =>
      layers.any((a) => a.id == id && a.visible && !a.locked);
  bool canTransformCard(StudyCard card) =>
      !card.positionLocked &&
      editable(card.layer) &&
      (!layers.any((l) => l.locked) ||
          !inkOnCard(card.id).any(
            (s) => layers.any((l) => l.id == s.layer && l.locked),
          ));
  bool canRemoveCard(StudyCard card) {
    bool removable(StudyCard c) => canTransformCard(c) &&
        inkOnCard(c.id).every((stroke) => editable(stroke.layer));
    return removable(card) && (card.pdfColumn != card.id ||
        cards.where((c) => c.pdfColumn == card.id).every(removable));
  }

  factory StudyDocument.fromJson(Map m) {
    final version = m['version'];
    if (version is! int || version < 1 || version > currentFormatVersion) {
      throw FormatException(l10n.studyUnknownVersion);
    }
    final d = StudyDocument();
    d.formatVersion = math.max(3, version);
    d.revision = (m['revision'] as num).toInt();
    d.baseHash = m['base_hash'] as String? ?? '';
    d._legacyAppliedRuns = Set.unmodifiable(
      (m['applied_runs'] as List? ?? []).cast<String>(),
    );
    if (m['camera'] case final Map c) {
      d.camera = Offset(_n(c['x']), _n(c['y']));
      d.zoom = _n(c['z'], 1).clamp(.05, 8);
    }
    d.layers = [
      for (final a in m['layers'] as List)
        StudyLayer(
          '${a['id']}',
          '${a['name']}',
          visible: a['visible'] == true,
          locked: a['locked'] == true,
        ),
    ];
    d.activeLayer = d.layers.first.id;
    d.cards = [
      for (final a in m['objects'] as List) StudyCard.fromJson(a as Map),
    ];
    d.connections = [
      for (final a in m['connections'] as List? ?? [])
        StudyConnection.fromJson(a as Map),
    ];
    // Older files may contain long strokes; normalize their render/erase work into bounded chunks.
    d.strokes = [
      for (final a in m['strokes'] as List)
        ...chunks(StudyStroke.fromJson(a as Map)),
    ];
    d.pluginObjects = [
      for (final a in m['plugin_objects'] as List? ?? [])
        StudyPluginObject.fromJson(a),
    ];
    // A candidate wrote position locks before assigning them a format.
    if (d.cards.any((card) => card.positionLocked)) {
      d.formatVersion = math.max(d.formatVersion, _positionLockFormat);
    }
    return d;
  }
  StudyDocument() {
    _cards.boundsChanged = _edges.moved;
    _plugins.boundsChanged = _edges.moved;
  }

  @override
  void dispose() {
    _ink.pictures.dispose();
    _cards.release();
    _plugins.boundsChanged = null;
    super.dispose();
  }

  /// Detach mutable records at one revision. Pack samples for transfer, then
  /// defer row projection and JSON allocation to the background encoder.
  Map<String, dynamic> saveSnapshot({bool includeView = false}) =>
      _payload(includeView, _StudySnapshot(this));

  Map<String, dynamic> json({bool includeView = true}) =>
      _payload(includeView, null);

  // Never downgrade a file that already uses a newer schema. A single pass
  // chooses the highest geometry requirement across all card types.
  int get _wireVersion {
    var version = math.max(formatVersion, pluginObjects.isEmpty ? 3 : 5);
    if (version >= _positionLockFormat) return version;
    for (final card in cards) {
      if (card.positionLocked) return _positionLockFormat;
      if (card.contentScale != 1) version = 7;
      // Once rotation is supported, only scaling or a lock can raise the floor.
      if (version >= 6) continue;
      if (card.rotation != 0) {
        version = 6;
      } else if (card.quarterTurns != 0) {
        version = math.max(version, card.type == 'image' ? 4 : 6);
      }
    }
    return version;
  }

  Map<String, dynamic> _payload(bool includeView, _StudySnapshot? snapshot) {
    List<Map<String, dynamic>> rows<T>(
      List<T> items,
      Map<String, dynamic> Function(T) encode,
    ) {
      final values = items.map(encode);
      return snapshot == null ? values.toList() : UnmodifiableListView(values);
    }

    return {
      'version': _wireVersion,
      'revision': revision,
      if (baseHash.isNotEmpty) 'base_hash': baseHash,
      if (_legacyAppliedRuns.isNotEmpty)
        'applied_runs': _legacyAppliedRuns.toList(),
      if (includeView)
        'camera': {'x': _savedCamera.dx, 'y': _savedCamera.dy, 'z': zoom},
      'layers': rows(snapshot?.layers ?? layers, (a) => a.json()),
      'objects': rows(snapshot?.cards ?? cards, (a) => a.json()),
      'strokes': rows(
        snapshot == null
            ? _committedInk
            : [
                for (final s in snapshot.strokes)
                  s.withPoints(_PackedPoints(s.points)),
              ],
        (a) => a.json(),
      ),
      'connections': rows(
        snapshot?.connections ?? connections,
        (a) => a.json(),
      ),
      if (pluginObjects.isNotEmpty)
        'plugin_objects': rows(
          snapshot?.pluginObjects ?? pluginObjects,
          (a) => a.json(),
        ),
    };
  }

  static List<StudyStroke> chunks(StudyStroke s) {
    // A translucent gesture must composite once, including after reopening.
    if (s.tool == 'highlighter' || s.points.length <= 65) return [s];
    return [
      for (var i = 0; i < s.points.length - 1; i += 64)
        s.withPoints(
          s.points.sublist(i, math.min(i + 65, s.points.length)),
          id: '${s.id}-$i',
        ),
    ];
  }

  void checkpoint() => _record(_StudySnapshot(this));

  void checkpointTransform(List<StudyCard> cards, List<StudyStroke> ink) =>
      _record(_TransformUndo(cards, ink));

  void checkpointConnection(String id) =>
      _record(_ConnectionUndo.capture(this, id));

  void checkpointAppend() =>
      _record(_AppendUndo(strokes.length, const [], cardStart: cards.length));

  void checkpointInkTail(int start) =>
      _record(_AppendUndo(start, strokes.sublist(start)));

  void _record(_DocumentUndo step) {
    _undo.add(step);
    if (_undo.length > 40) _undo.removeAt(0);
    _redo.clear();
  }

  void changed() {
    edit++;
    notifyListeners();
  }

  Future<void> undo() async {
    if (_erase != null || !canUndo) return;
    final last = _undo.last;
    if (last is _ReceiptUndo) {
      await last.apply();
      return;
    }
    final step = _undo.removeLast() as _DocumentUndo;
    _redo.add(step.inverse(this));
    step.restore(this);
  }

  void redo() {
    if (_erase != null || !canRedo) return;
    final step = _redo.removeLast();
    _undo.add(step.inverse(this));
    step.restore(this);
  }

  void addStroke(StudyStroke s) {
    if (s.points.isEmpty) return;
    _record(_AppendUndo(strokes.length, const []));
    strokes.addAll(chunks(s));
    changed();
  }

  /// Checks a plugin's `CanvasBatch` against the current objects and
  /// [pluginRevision] without changing anything; see [commitPluginBatch].
  StudyPluginBatch checkPluginBatch(String pluginId, Object? raw) {
    final batch = StudyPluginBatch.check(
      pluginId,
      raw,
      {for (final o in pluginObjects) o.id: o},
      pluginRevision,
      taken: (id) => cardById(id) != null || strokeById(id) != null || connectionById(id) != null,
      card: (id) => cardById(id) != null,
      links: connections,
      edit: edit,
    );
    if (cards.length +
            pluginObjects.length +
            batch.created.length -
            batch.deleted.length >
        2000)
      throw const FormatException('画布对象数量超过限制');
    return batch;
  }

  /// Commits a checked batch as one undo entry. A batch checked before
  /// another change to the plugin objects is refused whole.
  void commitPluginBatch(StudyPluginBatch batch) {
    if (batch.revision != pluginRevision || batch.edit != edit)
      throw const FormatException('画布已改变，请重新读取后再试');
    final updated = {for (final o in batch.updated) o.id: o};
    final deleted = {for (final o in batch.deleted) o.id};
    checkpoint();
    pluginObjects = [
      for (final o in pluginObjects)
        if (!deleted.contains(o.id)) updated[o.id] ?? o,
      ...batch.created,
    ];
    final removed = batch.removedEdges.map((e) => e.id).toSet();
    connections.removeWhere(
      (c) => deleted.contains(c.from) || deleted.contains(c.to) || removed.contains(c.id),
    );
    connections.addAll(batch.edges);
    pluginRevision++;
    changed();
  }

  void movePluginObject(StudyPluginObject object, Offset delta) {
    if (!object.movable || delta == Offset.zero || pluginById(object.id) != object) return;
    final value = object.json();
    value['geometry']['x'] = object.rect.left + delta.dx;
    value['geometry']['y'] = object.rect.top + delta.dy;
    value['revision'] = object.revision + 1;
    commitPluginBatch(checkPluginBatch(object.pluginId, {
      'objects': [value],
      'revision': pluginRevision,
    }));
  }

  void renamePluginObject(StudyPluginObject object, String title) {
    final index = pluginObjects.indexOf(object);
    if (index < 0 || object.title == title) return;
    final raw = object.json();
    raw['content']['title'] = title;
    raw['revision'] = object.revision + 1;
    final renamed = StudyPluginObject.fromJson(raw);
    checkpoint();
    pluginObjects = [...pluginObjects]..[index] = renamed;
    pluginRevision++;
    changed();
  }

  /// Removes one plugin object at the user's request, as one undo entry.
  void removePluginObject(String id) {
    if (!pluginObjects.any((o) => o.id == id)) return;
    checkpoint();
    pluginObjects = [
      for (final o in pluginObjects)
        if (o.id != id) o,
    ];
    connections.removeWhere((c) => c.from == id || c.to == id);
    pluginRevision++;
    changed();
  }

  void transformCards(Set<String> ids, Rect from, Rect to) {
    final movable = cardsById(ids).where(canTransformCard).toList();
    final sx = to.width / from.width, sy = to.height / from.height;
    Offset move(Offset p) =>
        Offset(to.left + (p.dx - from.left) * sx, to.top + (p.dy - from.top) * sy);
    for (final c in movable) {
      c.rect = Rect.fromPoints(move(c.rect.topLeft), move(c.rect.bottomRight));
    }
    final ink = selectedInk({for (final c in movable) c.id}, const {});
    for (final s in ink) {
      strokes[strokeSlot(s.id)] = s.withPoints(
        s.mappedPoints(move),
        width: s.width * math.sqrt(sx * sy),
      );
    }
    changed();
  }

  /// Cards and attached ink share the selection pivot. A locked member blocks the group.
  bool canRotateSelection(Set<String> cardsIds, Set<String> inkIds) {
    final selected = cardsById(cardsIds).toList();
    return (selected.isNotEmpty || inkIds.isNotEmpty) &&
        selected.every(
          (card) =>
              canTransformCard(card) &&
              (!layers.any((layer) => !layer.visible) ||
                  inkOnCard(card.id).every((stroke) => editable(stroke.layer))),
        ) &&
        (inkIds.isEmpty ||
            !layers.any((layer) => layer.locked || !layer.visible) ||
            _ink.ordered(inkIds)
                .every((stroke) => editable(stroke.layer)));
  }

  void rotateSelection(
    Set<String> cardIds,
    Set<String> inkIds,
    Offset pivot, {
    double? radians,
    bool recordUndo = true,
  }) {
    if (!canRotateSelection(cardIds, inkIds)) return;
    final quarter = radians == null;
    final angle = radians ?? math.pi / 2;
    if (!angle.isFinite || angle == 0) return;
    final cs = math.cos(angle), sn = math.sin(angle);
    Offset turn(Offset p) {
      final v = p - pivot;
      return pivot +
          (quarter ? Offset(-v.dy, v.dx) : Offset(cs * v.dx - sn * v.dy, sn * v.dx + cs * v.dy));
    }

    final selected = cardsById(cardIds).toList();
    final ink = selectedInk(cardIds, inkIds);
    if (recordUndo) checkpointTransform([for (final c in selected) c.copy()], ink);
    for (final c in selected) {
      c.rect = Rect.fromCenter(
        center: turn(c.rect.center),
        width: quarter ? c.rect.height : c.rect.width,
        height: quarter ? c.rect.width : c.rect.height,
      );
      if (quarter) {
        c.quarterTurns = (c.quarterTurns + 1) % 4;
      } else {
        c.rotation = math.atan2(math.sin(c.rotation + angle), math.cos(c.rotation + angle));
      }
      formatVersion = math.max(formatVersion, quarter && c.type == 'image' ? 4 : 6);
    }
    for (final s in ink) {
      strokes[strokeSlot(s.id)] = s.withPoints(s.mappedPoints(turn));
    }
    changed();
  }

  _EraseUndo? _erase;
  // An in-flight save or recovery checkpoint must never see provisional cuts.
  List<StudyStroke> get _committedInk {
    final journal = _erase;
    if (journal == null) return strokes;
    final original = strokes.toList();
    journal.apply(original);
    return original;
  }

  void beginErase({StudyStroke? prefix}) {
    if (_erase != null) throw StateError('Erase already in progress');
    _erase = _EraseUndo([]);
    if (prefix != null) {
      _replaceInk(strokes.length, 0, chunks(prefix));
    }
  }

  void _replaceInk(int at, int count, List<StudyStroke> pieces) {
    _erase?._changes.add((at, strokes.sublist(at, at + count), pieces));
    if (count == pieces.length) {
      for (var i = 0; i < count; i++) {
        _ink[at + i] = pieces[i];
      }
    } else {
      _ink.replaceRange(at, at + count, pieces);
    }
  }

  void finishErase({required bool cancel}) {
    final step = _erase;
    _erase = null;
    if (step == null || step._changes.isEmpty) return;
    if (cancel) {
      step.apply(strokes);
    } else {
      _record(step);
      changed();
    }
  }

  bool erase(Offset a, Offset b, double radius) {
    final hit = Rect.fromPoints(a, b).inflate(radius);
    final replacements = <(int, List<StudyStroke>)>[];
    InkEraser? eraser;
    for (final i in _ink.intersecting(hit)) {
      final s = strokes[i];
      if (!editable(s.layer) || !strokeVisible(s)) continue;
      final reach = radius + s.width / 2;
      if (eraser == null || eraser.radius != reach) {
        eraser = InkEraser([a, b], const Size(1, 1), reach, 'partial');
      }
      final fragments = eraser.clipSamples(
        s.points,
        position: (sample) => sample.p,
        interpolate: InkPoint.lerp,
        bounds: s.bounds,
      );
      if (fragments.length == 1 && identical(fragments.first, s.points)) {
        continue;
      }
      replacements.add((i, [
        for (final fragment in fragments)
          s.withPoints(fragment, id: studyId()),
      ]));
    }
    if (replacements.isEmpty) return false;
    _applyCuts(replacements);
    if (_erase == null) changed();
    return true;
  }

  void _removeGestures(Set<String> ids) {
    _applyCuts([
      for (final s in _ink.gestures(ids))
        if (editable(s.layer)) (strokeSlot(s.id), const <StudyStroke>[]),
    ]);
  }

  // Both queries return document order. Splice each contiguous run once so a
  // cut through stacked strokes shifts the tail only once, including on undo.
  void _applyCuts(List<(int, List<StudyStroke>)> cuts) {
    var end = cuts.length;
    while (end > 0) {
      var start = end - 1;
      while (start > 0 && cuts[start - 1].$1 + 1 == cuts[start].$1) {
        start--;
      }
      final count = end - start;
      final pieces = count == 1
          ? cuts[start].$2
          : [for (var i = start; i < end; i++) ...cuts[i].$2];
      _replaceInk(cuts[start].$1, count, pieces);
      end = start;
    }
  }

  bool eraseWhole(Offset a, Offset b, double radius) {
    final hit = Rect.fromPoints(a, b).inflate(radius), gestures = <String>{};
    for (final s in inkIn(hit)) {
      if (!editable(s.layer) || !strokeVisible(s))
        continue;
      if (s.points.length == 1 &&
          _distanceToSegment(s.points.first.p, a, b) <= radius + s.width / 2)
        gestures.add(s.gesture);
      for (var i = 1; i < s.points.length; i++) {
        if (_segmentsNear(
          s.points[i - 1].p,
          s.points[i].p,
          a,
          b,
          radius + s.width / 2,
        )) {
          gestures.add(s.gesture);
          break;
        }
      }
    }
    if (gestures.isEmpty) return false;
    _removeGestures(gestures);
    if (_erase == null) changed();
    return true;
  }

  bool eraseLasso(List<Offset> polygon) {
    if (polygon.length < 3) return false;
    var bounds = Rect.fromPoints(polygon.first, polygon.first);
    for (final p in polygon)
      bounds = bounds.expandToInclude(Rect.fromPoints(p, p));
    bool inside(Offset p) {
      var yes = false;
      for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
        final a = polygon[i], b = polygon[j];
        if ((a.dy > p.dy) != (b.dy > p.dy) &&
            p.dx < (b.dx - a.dx) * (p.dy - a.dy) / (b.dy - a.dy) + a.dx)
          yes = !yes;
      }
      return yes;
    }

    final hit = <String>{};
    for (final s in inkIn(bounds)) {
      if (editable(s.layer) &&
          strokeVisible(s) &&
          s.points.any((p) => inside(p.p)))
        hit.add(s.gesture);
    }
    if (hit.isEmpty) return false;
    _removeGestures(hit);
    if (_erase == null) changed();
    return true;
  }

  /// Select whole physical strokes, including sparse segments crossing the loop.
  Set<String> strokesInPolygon(List<Offset> polygon) {
    if (polygon.length < 3) return {};
    var region = Rect.fromPoints(polygon.first, polygon.first);
    for (final p in polygon)
      region = region.expandToInclude(Rect.fromPoints(p, p));
    final loop = Path()..addPolygon(polygon, true);
    final hit = <String>{};
    for (final s in inkIn(region).where(strokeVisible)) {
      if (hit.contains(s.gesture) || s.points.isEmpty) continue;
      // An ink sample inside the lasso already proves an intersection.
      // Only edge grazes and segments crossing between samples need path ops.
      if (s.width > 0 && s.points.any((point) => loop.contains(point.p))) {
        hit.add(s.gesture);
        continue;
      }
      final intersection = Path.combine(
        PathOperation.intersect,
        loop,
        studyStrokeOutline(s),
      );
      if (!intersection.getBounds().isEmpty) hit.add(s.gesture);
    }
    if (hit.isEmpty) return {};
    return _ink.gestures(hit)
        .where(strokeVisible)
        .map((s) => s.id)
        .toSet();
  }

  /// Caller owns the gesture checkpoint; source IDs survive edits and undo.
  void transformInk(Set<String> ids, Rect from, Rect to, {int? color, double? width}) {
    final sx = to.width / math.max(.001, from.width);
    final sy = to.height / math.max(.001, from.height);
    final selection = _ink.ordered(ids).where((s) => editable(s.layer)).toList();
    if (selection.isEmpty) return;
    for (final s in selection) {
      strokes[strokeSlot(s.id)] = s.withPoints(
        from == to
            ? s.points
            : s.mappedPoints(
                (p) => Offset(to.left + (p.dx - from.left) * sx, to.top + (p.dy - from.top) * sy),
              ),
        color: color,
        width: (width ?? s.width * math.sqrt(sx * sy)).clamp(.2, 80),
      );
    }
    changed();
  }

  String contextText(Set<String> ids) {
    final out = StringBuffer('画布材料（文字内容，不含手写识别）：\n');
    for (final c in cards.where(
      (a) => visible(a.layer) && (ids.isEmpty || ids.contains(a.id)),
    )) {
      out.writeln('${c.title}\n${c.text}');
      if (out.length > 12000) break;
    }
    final value = out.toString();
    return value.length <= 12000 ? value : value.substring(0, 12000);
  }
}

double _distanceToSegment(Offset p, Offset a, Offset b) {
  final v = b - a;
  final t = v.distanceSquared == 0
      ? 0.0
      : (((p - a).dx * v.dx + (p - a).dy * v.dy) / v.distanceSquared).clamp(
          0.0,
          1.0,
        );
  return (p - a - v * t).distance;
}

bool _segmentsNear(Offset a, Offset b, Offset c, Offset d, double r) {
  double cross(Offset p, Offset q) => p.dx * q.dy - p.dy * q.dx;
  final v = b - a, w = d - c, denominator = cross(v, w);
  if (denominator.abs() > 1e-8) {
    final t = cross(c - a, w) / denominator, u = cross(c - a, v) / denominator;
    if (t >= 0 && t <= 1 && u >= 0 && u <= 1) return true;
  }
  return math.min(
        math.min(_distanceToSegment(a, c, d), _distanceToSegment(b, c, d)),
        math.min(_distanceToSegment(c, a, b), _distanceToSegment(d, a, b)),
      ) <=
      r;
}

/// Filled hit geometry matches the segment widths and caps used by paintInk.
/// Chunk grouping remains a separate selection policy in strokesInPolygon.
Path studyStrokeOutline(StudyStroke stroke) {
  final outline = Path();
  final points = stroke.points;
  if (points.isEmpty) return outline;
  if (points.length == 1) {
    return outline..addOval(
      Rect.fromCircle(center: points.first.p, radius: stroke.width / 2),
    );
  }
  for (var i = 1; i < points.length; i++) {
    final a = points[i - 1], b = points[i];
    final pressure = (a.pressure + b.pressure) / 2;
    final radius =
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
    if (!square || stroke.tool == 'highlighter' && i > 1)
      outline.addOval(Rect.fromCircle(center: a.p, radius: radius));
    if (!square || stroke.tool == 'highlighter' && i < points.length - 1)
      outline.addOval(Rect.fromCircle(center: b.p, radius: radius));
  }
  return outline;
}

enum StudySelectionKind { ink, text, document, video, other }

StudySelectionKind studyCardSelectionKind(StudyCard card) =>
    switch (card.type) {
      'text' ||
      'note' ||
      'explanation' ||
      'knowledge' ||
      'practice' => StudySelectionKind.text,
      'pdfdoc' || 'pdf' || 'image' => StudySelectionKind.document,
      'lecture' || 'video' => StudySelectionKind.video,
      _ => StudySelectionKind.other,
    };

/// Only an explicitly requested handout or card set enters batch review.
bool studyAnswerNeedsDraft(Map turn) =>
    const {'handout', 'cards'}.contains(turn['result']?['keep_intent']);
