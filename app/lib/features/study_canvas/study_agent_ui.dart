import 'canvas_ports.dart';
import 'anchor_graph.dart';
import 'canvas_link_geometry.dart';
import '../../l10n/l10n.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart' show showToast, ToastKind;

import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:collection' show LinkedHashMap;
import 'package:flutter/foundation.dart' show listEquals;
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui';

import 'package:flutter/material.dart' hide DrawerController;

import 'study_document.dart';
import 'study_knowledge_editor.dart';
import 'study_theme.dart';
import 'study_transform.dart';

// A grapheme can contain many code points. Keep overlong edits in the
// field until the user shortens them instead of invalidating a canvas save.
bool checkCanvasLabel(BuildContext context, String label) {
  if (label.length <= 960 && utf8.encode(label).length <= 960) return true;
  showToast(context, l10n.studyCanvasLabelTooLong, kind: ToastKind.warning);
  return false;
}

double selectionRasterRatio(Size viewport) =>
    math.min(4.0, math.sqrt(12000000 / math.max(1, viewport.width * viewport.height)));

Rect normalizeRegion(Rect r, Rect parent) => Rect.fromLTWH(
  ((r.left - parent.left) / parent.width).clamp(0, 1),
  ((r.top - parent.top) / parent.height).clamp(0, 1),
  (r.width / parent.width).clamp(.000001, 1),
  (r.height / parent.height).clamp(.000001, 1),
);

Rect sourceBounds(StudyCard card) {
  if (card.type != 'pdfdoc') return card.rect;
  final area = Rect.fromLTWH(
    card.rect.left,
    card.rect.top + 36,
    card.rect.width,
    math.max(1, card.rect.height - 72),
  );
  var width = area.width, height = width / card.pageAspect;
  if (height > area.height) {
    height = area.height;
    width = height * card.pageAspect;
  }
  return Rect.fromCenter(center: area.center, width: width, height: height);
}

mixin StudyAgentUI on DrawerBase {
  @override
  Future<void> editKnowledge(StudyCard original) async {
    final d = document!;
    final blocks = [for (final block in original.blocks) block.copy()];
    final saved = await showDialog<String>(
      context: context,
      builder: (context) => KnowledgeEditor(
        title: original.title,
        blocks: blocks,
        ready: () {
          if (!mounted || document != d || !d.cards.contains(original)) {
            showToast(context, l10n.studySelectionChanged, kind: ToastKind.warning);
            return false;
          }
          if (!d.editable(original.layer)) {
            showToast(context, l10n.studyLocked, kind: ToastKind.warning);
            return false;
          }
          return true;
        },
      ),
    );
    if (!mounted || saved == null || document != d || !d.cards.contains(original)) return;
    d.checkpoint();
    original
      ..title = saved
      ..blocks = blocks;
    d.changed();
  }

  Future<void> _editConnection(StudyConnection link, Offset globalPoint) async {
    final d = document!;
    bool editable() =>
        d.connections.contains(link) &&
        [link.from, link.to].every((id) => d.cards.any((c) => c.id == id && d.editable(c.layer)));
    if (!editable()) return;
    final overlay = Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
    final point = overlay.globalToLocal(globalPoint);
    final previous = link.label;

    final label = await showMenu<String>(
      context: context,
      position: RelativeRect.fromSize(Rect.fromLTWH(point.dx, point.dy, 0, 0), overlay.size),
      requestFocus: true,
      items: [_ConnectionEditor(previous)],
    );
    if (!mounted) return;

    if (document != d || !editable() || link.label != previous || label == null || label == previous) {
      return;
    }
    d.checkpoint();
    link.label = label;
    link.showLabel = label.isNotEmpty;
    d.changed();
  }

  @override
  Future<void> connectionSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, refresh) => SizedBox(
          height: 420,
          child: Column(
            children: [
              const ListTile(title: Text('知识关联'), subtitle: Text('关系随对象移动；更改与删除都可撤销。')),
              Expanded(
                child: ListView.builder(
                  itemCount: document!.connections.length,
                  itemBuilder: (c, i) {
                    final link = document!.connections[i];
                    final a = document!.cards.where((v) => v.id == link.from).firstOrNull,
                        b = document!.cards.where((v) => v.id == link.to).firstOrNull;
                    final editable =
                        a != null && b != null && document!.editable(a.layer) && document!.editable(b.layer);
                    return Builder(
                      builder: (rowContext) => ListTile(
                        title: Text('${a?.title ?? link.from} → ${b?.title ?? link.to}'),
                        subtitle: link.label.isEmpty ? null : Text(link.label),
                        onTap: editable
                            ? () async {
                                final row = rowContext.findRenderObject() as RenderBox;
                                await _editConnection(link, row.localToGlobal(row.size.center(Offset.zero)));
                                if (c.mounted) refresh(() {});
                              }
                            : null,
                        trailing: IconButton(
                          tooltip: '移除关联',
                          onPressed: editable
                              ? () {
                                  document!.checkpoint();
                                  document!.connections.remove(link);
                                  document!.changed();
                                  refresh(() {});
                                }
                              : null,
                          icon: const Icon(Icons.link_off),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConnectionEditor extends PopupMenuEntry<String> {
  const _ConnectionEditor(this.label);
  final String label;
  @override
  double get height => 64;
  @override
  bool represents(String? value) => false;
  @override
  State<_ConnectionEditor> createState() => _ConnectionEditorState();
}

class _ConnectionEditorState extends State<_ConnectionEditor> {
  late String label = widget.label;
  void save() {
    final value = label.trim();
    if (checkCanvasLabel(context, value)) Navigator.of(context).pop(value);
  }
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    child: SizedBox(
      width: 260,
      child: Row(
        children: [
          Expanded(
            child: TextFormField(
              autofocus: true,
              initialValue: widget.label,
              maxLength: 240,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(labelText: l10n.studyConnectionLabel, counterText: ''),
              onChanged: (value) => label = value,
              onFieldSubmitted: (_) => save(),
            ),
          ),
          IconButton(onPressed: save, tooltip: l10n.commonSave, icon: const Icon(Icons.check)),
        ],
      ),
    ),
  );
}

class CanvasConnectionSurface extends StatefulWidget {
  const CanvasConnectionSurface({super.key, required this.painter, required this.hoverEnabled});
  final CanvasConnectionPainter painter;
  final bool hoverEnabled;

  @override
  State<CanvasConnectionSurface> createState() => _ConnectionSurfaceState();
}

class _ConnectionSurfaceState extends State<CanvasConnectionSurface> with SingleTickerProviderStateMixin {
  late final progress = AnimationController(vsync: this, duration: Motion.short2);
  final starts = <String, double>{};
  String? target;

  double amount(String id) =>
      ui.lerpDouble(starts[id] ?? 0, id == target ? 1 : 0, Motion.emphasized.transform(progress.value))!;

  void hover(String? next) {
    if (next == target) return;
    for (final id in starts.keys.toList()) {
      final value = amount(id);
      if (value == 0) {
        starts.remove(id);
      } else {
        starts[id] = value;
      }
    }
    target = next;
    if (next != null) {
      // Sweep across a dense fan without retaining a tail of stale hover IDs.
      final amount = starts.remove(next) ?? 0;
      if (starts.length >= 8) starts.remove(starts.keys.first);
      starts[next] = amount;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      progress.value = 1;
    } else {
      progress.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(CanvasConnectionSurface old) {
    super.didUpdateWidget(old);
    if (!widget.hoverEnabled ||
        old.painter.stage != widget.painter.stage ||
        old.painter.document != widget.painter.document ||
        widget.painter.editingId != old.painter.editingId) {
      starts.clear();
      target = null;
      progress.stop();
    }
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = widget.painter;
    return MouseRegion(
      opaque: false,
      onExit: (_) => hover(null),
      onHover: (e) {
        if (!widget.hoverEnabled || e.kind != PointerDeviceKind.mouse || e.buttons != 0) {
          return;
        }
        final point = e.localPosition + base.stage.topLeft;
        final radius = 9 / base.document.zoom;
        String? hit;
        final hitBox = Rect.fromCircle(center: point, radius: radius);
        var nearest = double.infinity;
        for (final edge in base.document.connectionsIn(hitBox)) {
          final route = base.routeFor(edge.id);
          final distance = route?.geometry.hit(point, radius, zoom: base.document.zoom);
          if (distance != null && distance <= nearest) {
            nearest = distance;
            hit = edge.id;
          }
        }
        hover(hit);
      },
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            RepaintBoundary(child: CustomPaint(painter: base)),
            for (final layer in base.passageLayers)
              RepaintBoundary(child: CustomPaint(painter: layer)),
            RepaintBoundary(
              child: CustomPaint(
                key: const ValueKey('study-connection-hover'),
                painter: _HoverStrokePainter(this, base),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoverStrokePainter extends CustomPainter {
  _HoverStrokePainter(this.motion, this.base) : super(
    repaint: Listenable.merge([motion.progress, base, ...base.passageLayers]),
  );
  final _ConnectionSurfaceState motion;
  final CanvasConnectionPainter base;

  @override
  void paint(Canvas canvas, Size size) {
    if (motion.starts.isEmpty) return;
    canvas.save();
    canvas.translate(-base.stage.left, -base.stage.top);
    for (final rect in base.allLabels) {
      canvas.clipRect(rect, clipOp: ui.ClipOp.difference);
    }
    for (final id in motion.starts.keys) {
      final t = motion.amount(id);
      final route = base.routeFor(id);
      if (t <= 0 || route == null || id == base.editingId) continue;
      final color = route.link.color == 0 ? base.chrome.accent : Color(route.link.color);
      canvas.drawPath(
        route.geometry.path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeWidth = (1.8 + 1.5 * t) / base.document.zoom
          ..color = color.withValues(alpha: .85 * t),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HoverStrokePainter old) => old.base != base;
}

typedef CanvasSourceEdge = (StudyCard, StudyAnchor);
typedef CanvasEdgeGroup = (List<StudyConnection>, List<CanvasSourceEdge>);

class CanvasConnectionPainter extends CustomPainter {
  CanvasConnectionPainter(
    this.document,
    this.stage,
    Listenable? repaint,
    this.paintZoom,
    this.chrome,
    this.editingId,
    this.editingLabel,
    this.draggingId, {
    this.excluded,
    this.moving,
    CanvasEdgeGroup? passages,
  }) : _edges = passages ?? ([], []),
       super(repaint: Listenable.merge([repaint, paintZoom])) {
    if (passages != null) return;
    if (moving != null) {
      for (final child in document.cardsById(moving!.derived)) {
        for (final anchor in child.sources) {
          _edges.$2.add((child, anchor));
        }
      }
      return;
    }
    // Group by the complete set of readers an edge follows. Revisions remain
    // local even when both ends of a link are attached to scrolling passages.
    final groups = LinkedHashMap<List<StudyCard>, CanvasEdgeGroup>(
      equals: listEquals,
      hashCode: Object.hashAll,
    );
    CanvasEdgeGroup group(Set<StudyCard> readers) {
      if (readers.isEmpty) return _edges;
      final ordered = readers.toList()..sort((a, b) => a.id.compareTo(b.id));
      return groups.putIfAbsent(ordered, () => ([], []));
    }
    StudyCard? paper(String id) {
      final stroke = document.strokeById(id);
      return stroke?.space == InkSpace.markdown ? document.inkCard(stroke!) : null;
    }
    for (final edge in document.connectionsIn(stage)) {
      if (excluded?.edgeIds.contains(edge.id) == true) continue;
      final readers = <StudyCard>{
        ?paper(edge.from),
        ?paper(edge.to),
      };
      final anchor = edge.anchorLink;
      if (anchor != null) {
        for (final locator in [anchor.source, anchor.target]) {
          if (locator.kind == 'text') {
            final card = document.cardById(locator.card);
            if (card != null) readers.add(card);
          } else if (locator.kind == 'ink') {
            readers.addAll(locator.strokeIds.map(paper).nonNulls);
          }
        }
      }
      group(readers).$1.add(edge);
    }
    for (final child in document.derivedCards) {
      if (excluded?.derived.contains(child.id) == true) continue;
      for (final anchor in child.sources) {
        final readers = anchor.kind == 'ink'
            ? anchor.strokeIds.map(paper).nonNulls.toSet()
            : <StudyCard>{};
        group(readers).$2.add((child, anchor));
      }
    }
    for (final entry in groups.entries) {
      final layer = CanvasConnectionPainter(
        document, stage, Listenable.merge([
          for (final card in entry.key) document.passageRevision(card),
        ]), paintZoom, chrome, editingId, editingLabel, draggingId,
        passages: entry.value,
      );
      passageLayers.add(layer);
      for (final edge in entry.value.$1) {
        _owners[edge.id] = layer;
      }
    }
  }
  final Listenable paintZoom;
  final CanvasEdgeGroup _edges;
  final passageLayers = <CanvasConnectionPainter>[];
  final _owners = <String, CanvasConnectionPainter>{};
  ConnectionRoute? routeFor(String id) => (_owners[id] ?? this).visibleRoutes[id];
  Iterable<Rect> get allLabels sync* {
    yield* labelRects;
    for (final layer in passageLayers) {
      yield* layer.labelRects;
    }
  }
  static void Function(String)? debugOnPaintLink;
  final StudyTransformSession? excluded;
  final StudyTransformSession? moving;
  final StudyDocument document;
  final Rect stage;
  final StudyChrome chrome;
  final String? editingId;
  final bool editingLabel;
  final String? draggingId;
  final visibleRoutes = <String, ConnectionRoute>{};
  final labelRects = <Rect>[];

  @override
  void paint(Canvas canvas, Size size) {
    final d = document;
    final endpoints = CanvasConnectionEndpoints(d, moving);
    canvas.save();
    canvas.translate(-stage.left, -stage.top);
    final viewport = stage;
    final dash = Paint()
      ..color = chrome.accent.withValues(alpha: .58)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 / d.zoom;
    for (final (child, anchor) in _edges.$2) {
      final b = endpoints.bounds(child.id);
      if (b == null) continue;
      final a = anchor.kind == 'ink'
          ? (d.linkedInkBounds(anchor.strokeIds, region: anchor.inkRegion, project: moving?.inkBounds) ??
                anchor.region)
          : endpoints.bounds(anchor.objectId);
      if (a == null || !a.expandToInclude(b).overlaps(viewport)) continue;
      final start = _edgeTowards(a, b.center), end = _edgeTowards(b, a.center);
      final mid = (start.dx + end.dx) / 2;
      final curve = Path()
        ..moveTo(start.dx, start.dy)
        ..cubicTo(mid, start.dy, mid, end.dy, end.dx, end.dy);
      // Bound path subdivision even if the two cards are kilometres apart.
      canvas.save();
      canvas.clipRect(viewport);
      for (final m in curve.computeMetrics()) {
        final step = math.max(10 / d.zoom, m.length / 512);
        for (double t = 0; t < m.length; t += step) {
          canvas.drawPath(m.extractPath(t, t + step / 2), dash);
        }
      }
      canvas.restore();
    }
    visibleRoutes.clear();
    labelRects.clear();
    final links = moving?.links ?? _edges.$1;
    // Impeller uses MSAA for these paths. Skia's analytic coverage differs
    // for a multi-contour path, so preserve its individual draw calls.
    final batch = ui.ImageFilter.isShaderFilterSupported
        ? _StraightLinks(canvas, d.zoom)
        : null;
    for (final curve in connectionPaths(d, endpoints, viewport, links: links)) {
      if (curve.link.id == draggingId) continue;
      assert(() {
        debugOnPaintLink?.call(curve.link.id);
        return true;
      }());
      visibleRoutes[curve.link.id] = curve;
      final selected = curve.link.id == editingId;
      final color = curve.link.color == 0 ? chrome.accent : Color(curve.link.color);
      if (batch != null) {
        final edge = curve.link;
        if (!selected &&
            edge.anchorLink == null &&
            !(edge.showLabel && edge.label.isNotEmpty) &&
            edge.direction != 'both' &&
            curve.geometry.straight) {
          batch.add(curve, color);
          continue;
        }
        batch.flush();
      }
      if(curve.link.anchorLink case final a?){
        for(final (p,end) in [(a.source,curve.geometry.start),(a.target,curve.geometry.end)]){
          if(p.kind!='text')continue;
          final line=d.passageViews[p.card]?.passageRect(p);
          if(line==null||(line.center.dy-end.dy).abs()<1)continue;
          final delta=Offset(0,line.center.dy<end.dy?-6/d.zoom:6/d.zoom);
          canvas.drawPath(Path()..moveTo(end.dx-5/d.zoom,end.dy)..lineTo(end.dx,end.dy+delta.dy)..lineTo(end.dx+5/d.zoom,end.dy),Paint()..style=PaintingStyle.stroke..strokeWidth=2/d.zoom..color=color);
        }
      }
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      if (selected) {
        canvas.drawPath(
          curve.geometry.path,
          paint
            ..color = color.withValues(alpha: .15)
            ..strokeWidth = 10 / d.zoom,
        );
      }
      paint
        ..color = color.withValues(alpha: selected ? 1 : .74)
        ..strokeWidth = (selected ? 3.5 : 1.8) / d.zoom;
      final geometry = curve.geometry;
      if (geometry.straight) {
        canvas.drawLine(geometry.start, geometry.end, paint);
      } else {
        canvas.drawPath(geometry.path, paint);
      }
      final metric = curve.geometry.metric;
      if (metric == null) continue;
      drawConnectionArrows(canvas, metric, curve.link.direction, color, d.zoom);
      if (!(selected && editingLabel) && curve.link.showLabel && curve.link.label.isNotEmpty) {
        final center = metric.getTangentForOffset(metric.length / 2)?.position;
        if (center == null) continue;
        final text = TextPainter(
          text: TextSpan(
            text: curve.link.label,
            style: TextStyle(fontSize: 13, color: chrome.ink),
          ),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: 220);
        canvas.save();
        canvas.translate(center.dx, center.dy);
        canvas.scale(1 / d.zoom);
        final rect = Rect.fromCenter(center: Offset.zero, width: text.width + 12, height: text.height + 4);
        labelRects.add(
          Rect.fromCenter(center: center, width: rect.width / d.zoom, height: rect.height / d.zoom),
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(4)),
          Paint()..color = chrome.paper,
        );
        text.paint(canvas, Offset(-text.width / 2, -text.height / 2));
        canvas.restore();
        text.dispose();
      }
    }
    batch?.flush();
    canvas.restore();
  }

  @override
  bool shouldRepaint(CanvasConnectionPainter old) => true;
  @override
  bool shouldRebuildSemantics(CanvasConnectionPainter oldDelegate) => false;
}

Offset _edgeTowards(Rect r, Offset toward) {
  final delta = toward - r.center;
  final scale = math.min(
    delta.dx.abs() < .001 ? double.infinity : r.width / 2 / delta.dx.abs(),
    delta.dy.abs() < .001 ? double.infinity : r.height / 2 / delta.dy.abs(),
  );
  return scale.isFinite ? r.center + delta * scale : r.center;
}

class CanvasConnectionEndpoints {
  CanvasConnectionEndpoints(this.document, [this.moving]);
  final StudyTransformSession? moving;
  final StudyDocument document;
  StudyCard? card(String id) {
    final c = document.cardById(id);
    if (c == null || !c.onCanvas || !document.visible(c.layer)) return null;
    return moving?.cardIds.contains(id) == true ? moving!.projectedCard(c) : c;
  }

  Rect? bounds(String id) => card(id)?.visualBounds ?? document.pluginById(id)?.rect;
}

typedef ConnectionRoute = ({StudyConnection link, LinkCurve geometry});

Iterable<ConnectionRoute> connectionPaths(
  StudyDocument d,
  CanvasConnectionEndpoints endpoints,
  Rect viewport, {
  Iterable<StudyConnection>? links,
}) sync* {
  // Resolve a shared node only once for this pass, including transient poses.
  final nodes = <String, (StudyCard?, Rect?)>{};
  (StudyCard?, Rect?) node(String id) => nodes.putIfAbsent(id, () {
    final card = endpoints.card(id);
    return (card, card?.visualBounds ?? (d.strokeById(id)!=null?d.endpointBounds(id):d.pluginById(id)?.rect));
  });
  for (final link in links ?? d.connectionsIn(viewport)) {
    final (from, a) = node(link.from);
    final (to, b) = node(link.to);
    if (a == null || b == null) continue;
    var start = from != null && link.fromEdge != null
        ? StudyCardTransform(from).edgeCenter(link.fromEdge!)
        : _edgeTowards(a, b.center);
    var end = to != null && link.toEdge != null
        ? StudyCardTransform(to).edgeCenter(link.toEdge!)
        : _edgeTowards(b, a.center);
    Offset attach(Locator p,StudyCard card,Offset other,Offset fallback){
      final body=sourceBounds(card);
      final r=p.region;
      if(r!=null)return body.topLeft+Offset(body.width*r.center.dx,body.height*r.center.dy);
      if(p.kind!='text')return fallback;
      final line=d.passageViews[card.id]?.passageRect(p);
      if(line==null)return fallback;
      return Offset(other.dx<body.center.dx?body.left:body.right,line.center.dy.clamp(body.top+math.min(36,body.height),body.bottom));
    }
    final anchor=link.anchorLink;
    if(anchor!=null){
      if(from!=null)start=attach(anchor.source,from,b.center,start);
      if(to!=null)end=attach(anchor.target,to,a.center,end);
      if(anchor.source.kind=='ink')start=d.linkedInkBounds(anchor.source.strokeIds)?.center??start;
      if(anchor.target.kind=='ink')end=d.linkedInkBounds(anchor.target.strokeIds)?.center??end;
    }
    final fixed = link.fromEdge != null && link.toEdge != null;
    final x = fixed ? from?.rect.center : null, y = fixed ? to?.rect.center : null;
    final geometry = endpoints.moving != null
        ? linkCurve(start, end, x, y, fixed: fixed)
        : d.linkGeometry.resolve(link.id, start, end, x, y, fixed: fixed);
    if (geometry.bounds.inflate(12 / d.zoom).overlaps(viewport)) {
      yield (link: link, geometry: geometry);
    }
  }
}

/// Body presses select only. A reconnection always starts from a visible grip.
StudyConnection? connectionAt(StudyDocument d, Offset point) {
  final radius = 10 / d.zoom;
  final area = Rect.fromCircle(center: point, radius: radius);
  StudyConnection? hit;
  double nearest = double.infinity;
  for (final curve in connectionPaths(d, CanvasConnectionEndpoints(d), area)) {
    final distance = curve.geometry.hit(point, radius, zoom: d.zoom);
    if (distance == null || distance > nearest) continue;
    nearest = distance;
    hit = curve.link;
  }
  return hit;
}

// Preserve paint order by batching only contiguous, disjoint links. A
// union box may reject a safe pair, but checking it is constant time.
class _StraightLinks {
  _StraightLinks(this.canvas, this.zoom);

  final Canvas canvas;
  final double zoom;
  Rect? _bounds;
  late Color _color;
  late ConnectionRoute _first;
  Path? _lines;
  Path? _arrows;

  void add(ConnectionRoute route, Color color) {
    // A 9 px arrow reaches less than 10 px including its side. Leave 2 px
    // for antialiasing, the same conservative extent as connectionPaths.
    final rect = route.geometry.bounds.inflate(12 / zoom);
    final box = _bounds;
    if (box != null && (_color != color || box.overlaps(rect))) flush();
    if (_bounds == null) {
      _bounds = rect;
      _first = route;
      _color = color;
      return;
    }
    _bounds = _bounds!.expandToInclude(rect);
    if (_lines == null) {
      _lines = Path();
      _append(_first);
    }
    _append(route);
  }

  void _append(ConnectionRoute route) {
    final g = route.geometry;
    _lines!
      ..moveTo(g.start.dx, g.start.dy)
      ..lineTo(g.end.dx, g.end.dy);
    if (route.link.direction == 'none') return;
    final metric = g.metric;
    if (metric != null) _arrow(_arrows ??= Path(), metric, metric.length, 9 / zoom);
  }

  void flush() {
    if (_bounds == null) return;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..color = _color.withValues(alpha: .74)
      ..strokeWidth = 1.8 / zoom;
    if (_lines case final lines?) {
      canvas.drawPath(lines, paint);
      if (_arrows case final arrows?) canvas.drawPath(arrows, Paint()..color = _color);
    } else {
      final g = _first.geometry;
      canvas.drawLine(g.start, g.end, paint);
      if (g.metric case final metric?) {
        drawConnectionArrows(canvas, metric, _first.link.direction, _color, zoom);
      }
    }
    _bounds = null;
    _lines = _arrows = null;
  }
}

bool _arrow(Path path, ui.PathMetric metric, double offset, double length) {
  final tangent = metric.getTangentForOffset(offset);
  if (tangent == null) return false;
  final back = tangent.vector * length;
  final base = tangent.position - back;
  final side = Offset(-back.dy, back.dx) * .48;
  path
    ..moveTo(tangent.position.dx, tangent.position.dy)
    ..lineTo(base.dx + side.dx, base.dy + side.dy)
    ..lineTo(base.dx - side.dx, base.dy - side.dy)
    ..close();
  return true;
}

void drawConnectionArrows(Canvas canvas, ui.PathMetric metric, String direction, Color color, double zoom) {
  void arrow(double at, double sign) {
    final path = Path();
    if (_arrow(path, metric, at, sign * 9 / zoom)) canvas.drawPath(path, Paint()..color = color);
  }

  if (direction != 'none') arrow(metric.length, 1);
  if (direction == 'both') arrow(0, -1);
}

Path cardLinkPath(Offset start, Offset end, Offset? from, Offset? to) =>
    linkCurve(start, end, from, to).path;
