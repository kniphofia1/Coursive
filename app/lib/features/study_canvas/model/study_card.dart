import 'dart:math' as math;
import 'dart:ui';

import '../../../core/models.dart' show MediaRef;
import '../../../l10n/l10n.dart';
import '../../../widgets/ui_fabric/fabric_state.dart';
import '../../plugins/srs.dart';
import 'study_content.dart';
import 'study_geometry.dart';
import 'widget_sandbox.dart';

class StudyLayer {
  StudyLayer(this.id, this.name, {this.visible = true, this.locked = false});
  final String id;
  String name;
  bool visible, locked;
  StudyLayer copy() => StudyLayer(id, name, visible: visible, locked: locked);
  Map<String, Object> json() => {'id': id, 'name': name, 'visible': visible, 'locked': locked};
}

final _officeFile = RegExp(r'\.(?:pptx?|docx?)$', caseSensitive: false);

bool isOfficeFile(String name) => _officeFile.hasMatch(name);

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
    this.paperWidth = 760,
    this.readingMarks = const [],
    this.textBoxes = const [],
    this._generation = '',
    this.conversationId = '',
    this.sourceLectureId = '',
    this.originalPath = '',
    this.pdfColumn = '',
    this.pdfPaged = false,
    this.collapsed = false,
    this.sectionId = '',
    this.sectionColor,
    this.portal = '',
    this.positionLocked = false,
    this.expandedH = 0,
    this.quarterTurns = 0,
    this._rotation = 0,
    this.contentScale = 1,
    this.origin,
    this.originAnchor,
    this.anchorLinks = const [],
    this.termScope = '',
    this.termSlug = '',
    this.srs,
    this.transcript,
    this.mediaRef,
    List<StudyBlock>? blocks,
    List<StudyAnchor>? sources,
    Map<String, String>? responses,
  }) : responses = responses ?? {},
       blocks = blocks ?? [],
       sources = sources ?? [];
  final String id, type;
  final String termScope, termSlug;
  final List<dynamic> anchorLinks;
  String layer, title, headerTitle, text, path, source, format;
  // A card may be shared by a fixture or a second in-memory document.
  final _indexes = <void Function(StudyCard)>{};
  void observeGeometry(void Function(StudyCard) listener) => _indexes.add(listener);
  void stopObservingGeometry(void Function(StudyCard) listener) => _indexes.remove(listener);

  void _geometryChanged() {
    for (final index in _indexes) {
      index(this);
    }
  }

  Rect _rect;
  Rect? _visualBoundsCache;
  Rect get rect => _rect;
  set rect(Rect value) {
    if (_rect == value) return;
    _rect = value;
    _visualBoundsCache = null;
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
  StudyTranscript? transcript;
  final MediaRef? mediaRef;
  bool collapsed;
  // A user gesture or a saved document settles a card's position. Automatic
  // layout only moves asides placed during this session.
  bool settledPlacement = false;
  String sectionId;
  final int? sectionColor;
  bool get isSection => sectionColor != null;
  String portal;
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
    _visualBoundsCache = null;
    _geometryChanged();
  }

  double pageAspect, paperWidth;
  List<Map> readingMarks;
  Offset mapWorld(Offset world, double angle) {
    final v = world - rect.center;
    return rect.center +
        Offset(v.dx * math.cos(angle) - v.dy * math.sin(angle), v.dx * math.sin(angle) + v.dy * math.cos(angle));
  }

  List<Offset> get corners => [
    for (final p in [rect.topLeft, rect.topRight, rect.bottomRight, rect.bottomLeft]) mapWorld(p, rotation),
  ];
  Rect get visualBounds {
    final cached = _visualBoundsCache;
    if (cached != null) return cached;
    if (rotation == 0) {
      _visualBoundsCache = rect;
      return rect;
    }
    final points = corners;
    final bounds = points
        .skip(1)
        .fold(Rect.fromPoints(points.first, points.first), (r, p) => r.expandToInclude(Rect.fromPoints(p, p)));
    _visualBoundsCache = bounds;
    return bounds;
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
        if (segmentsNear(a, b, frame[j], frame[(j + 1) % frame.length], tolerance)) {
          return true;
        }
      }
    }
    return false;
  }

  Rect get contentRect =>
      quarterTurns.isEven ? rect : Rect.fromCenter(center: rect.center, width: rect.height, height: rect.width);
  Offset contentPoint(Offset p) => mapWorld(p, -rotation - quarterTurns * math.pi / 2);
  bool containsWorld(Offset p) =>
      isSection ? (rect.topLeft & Size(rect.width, 42)).contains(p) : rect.contains(mapWorld(p, -rotation));
  List<Map> textBoxes;
  List<StudyBlock> blocks;
  List<StudyAnchor> sources;
  Map<String, String> responses;
  bool get lessonNote =>
      type == 'text' && generation == 'lesson-note' && RegExp(r'^lesson-[0-9a-f]{32}$').hasMatch(documentId);
  bool get linkedNote => type == 'text' && generation == 'linked-note' && documentId.isNotEmpty;
  bool get importControl =>
      transcript != null ||
      const {'import-pending', 'office-original', 'file-original', 'web-link', 'audio-recording'}.contains(generation);
  bool get assistantMarkdown => format == 'markdown' || lessonNote || pinnedAnswer;
  bool get markdownReader =>
      type == 'text' &&
      (format == 'markdown' ||
          format != 'text' &&
              (lessonNote ||
                  linkedNote ||
                  pinnedAnswer ||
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
  bool hiddenBySection = false;
  bool get onCanvas => !hiddenBySection && (type != 'conversation' || canvasAside);
  bool get duplicable => type != 'lecture' && type != 'conversation';

  /// Office pages and their text boxes come from the daemon. The original
  /// stays available to the system handler and cannot be opened by PDFDock.
  bool get officeSource => pdfSheet && isOfficeFile(source);

  /// Fills the card from a page the daemon rendered.
  void showPage(Map page) {
    final count = page['count'];
    if (count is int && count > 0) {
      pageCount = count;
      if (this.page > count) this.page = count;
    }
    path = page['file'] as String;
    text = page['text'] as String;
    textBoxes = (page['boxes'] as List? ?? const []).cast<Map>();
    pageAspect = (page['width'] as num) / (page['height'] as num);
  }

  bool get nativePdf => type == 'pdfdoc' && !officeSource;
  bool get readerCard => generated || markdownReader;
  bool get pdfSheet => type == 'pdf' || type == 'pdfdoc';
  bool get readingSurface => readerCard || canvasAside || type == 'text' || pdfSheet;
  bool get pinnedAnswer => (type == 'text' || type == 'practice') && generation.startsWith('canvas-turn:');
  bool get generated => const {'note', 'explanation', 'knowledge', 'practice'}.contains(type);
  String get contentText {
    if (type == 'widget') return format == 'svg' ? l10n.widgetSvgSummary : l10n.widgetHtmlSummary;
    final value = generated ? blocks.map((b) => b.plainText).join('\n') : text;
    final keys = responses.keys.where((k) => !k.startsWith('_ui.')).toList()..sort();
    return keys.isEmpty ? value : '$value\n用户作答\n${keys.map((k) => '$k: ${responses[k]}').join('\n')}';
  }

  factory StudyCard.fromJson(Map m) {
    final card = StudyCard(
      id: '${m['id']}',
      type: '${m['type']}',
      layer: '${m['layer']}',
      rect: Rect.fromLTWH(studyNumber(m['x']), studyNumber(m['y']), studyNumber(m['w'], 600), studyNumber(m['h'], 440)),
      title: '${m['title'] ?? ''}',
      headerTitle: '${m['header_title'] ?? ''}',
      format: '${m['format'] ?? ''}',
      text: '${m['text'] ?? ''}',
      path: '${m['path'] ?? ''}',
      source: '${m['source'] ?? ''}',
      documentId: '${m['document_id'] ?? m['source'] ?? ''}',
      page: (m['page'] as num? ?? 0).toInt(),
      pageCount: (m['page_count'] as num? ?? 0).toInt(),
      pageAspect: studyNumber(m['page_aspect'], .75),
      paperWidth: studyNumber(m['paper_width'], 760).clamp(240, 2400),
      readingMarks: List.unmodifiable((m['reading_marks'] as List? ?? []).whereType<Map>()),
      textBoxes: (m['text_boxes'] as List? ?? []).cast<Map>(),
      generation: '${m['generation'] ?? ''}',
      conversationId: '${m['conversation_id'] ?? ''}',
      sourceLectureId: '${m['source_lecture_id'] ?? ''}',
      originalPath: '${m['original_path'] ?? ''}',
      pdfColumn: '${m['pdf_column'] ?? ''}',
      pdfPaged: m['pdf_paged'] == true,
      collapsed: m['collapsed'] == true,
      sectionId: m['section_id'] as String? ?? '',
      sectionColor: (m['section'] as Map?)?['color'] as int?,
      portal: m['portal'] as String? ?? '',
      positionLocked: m['position_locked'] == true,
      expandedH: studyNumber(m['expanded_h']),
      rotation: studyNumber(m['rotation']),
      contentScale: studyNumber(m['content_scale'], 1),
      quarterTurns: (m['quarter_turns'] as num? ?? 0).toInt(),
      origin: StudyOrigin.fromJson(m['origin']),
      originAnchor: PdfOrigin.read(m['origin_anchor']),
      srs: StudySrs.read(m['srs']),
      transcript: StudyTranscript.read(m['transcript']),
      mediaRef: MediaRef.read(m['media_ref']),
      anchorLinks: List.unmodifiable(m['anchor_links'] as List? ?? const []),
      termScope: m['term_scope'] as String? ?? '',
      termSlug: m['term_slug'] as String? ?? '',
      responses: Map<String, String>.from(m['responses'] as Map? ?? {}),
      blocks: [for (final b in m['blocks'] as List? ?? []) StudyBlock.fromJson(b as Map)],
      sources: [for (final a in m['sources'] as List? ?? []) StudyAnchor.fromJson(a as Map)],
    );
    if (card.type == 'widget') {
      if (!validWidgetSource(card.format, card.text)) throw FormatException(l10n.widgetInvalid);
      card.pruneFabricState();
    }
    if (card.textPinnedAnswer && !card.collapsed && card.expandedH == 0 && m['fit_content'] != true) {
      final height = card.contentRect.height;
      if ((height - 240).abs() > .01 && (height - 300).abs() > .01) {
        card.expandedH = height;
      }
    }
    return card..settledPlacement = true;
  }

  StudyCard copy({String? id}) =>
      StudyCard(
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
          paperWidth: paperWidth,
          readingMarks: readingMarks,
          textBoxes: [for (final box in textBoxes) Map.of(box)],
          generation: generation,
          conversationId: conversationId,
          sourceLectureId: sourceLectureId,
          originalPath: originalPath,
          pdfColumn: pdfColumn,
          pdfPaged: pdfPaged,
          collapsed: collapsed,
          sectionId: sectionId,
          sectionColor: sectionColor,
          portal: portal,
          positionLocked: positionLocked,
          expandedH: expandedH,
          quarterTurns: quarterTurns,
          rotation: rotation,
          contentScale: contentScale,
          origin: origin,
          originAnchor: originAnchor,
          srs: srs,
          transcript: transcript,
          mediaRef: mediaRef,
          blocks: [for (final block in blocks) block.copy()],
          sources: List.of(sources),
          // Duplicating a card must not mint a second definition or link ID.
          anchorLinks: id == null || id == this.id ? anchorLinks : const [],
          termScope: id == null || id == this.id ? termScope : '',
          termSlug: id == null || id == this.id ? termSlug : '',
          responses: Map.of(responses),
        )
        ..unfoldedLayoutWidth = unfoldedLayoutWidth
        ..settledPlacement = settledPlacement;
  void pruneFabricState() {
    if (type == 'widget') {
      final state = responses['widget_state'];
      if (responses.isNotEmpty && (responses.length != 1 || state == null || !validWidgetState(state))) {
        responses = {if (state != null && validWidgetState(state)) 'widget_state': state};
      }
      return;
    }
    if (linkedNote && text.isEmpty) return;
    final active = savedFabricResponses(responses, [text, for (final b in blocks) b.text]);
    if (active.length != responses.length) responses = active;
  }

  Map<String, dynamic> json() {
    pruneFabricState();
    return fields();
  }

  Map<String, Object?> fields() {
    final frame = collapsed && unfoldedLayoutWidth != null ? withLayoutWidth(unfoldedLayoutWidth!) : rect;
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
      if (markdownReader && paperWidth != 760) 'paper_width': paperWidth,
      if (readingMarks.isNotEmpty) 'reading_marks': readingMarks,
      'text_boxes': textBoxes,
      'generation': generation,
      'conversation_id': conversationId,
      'source_lecture_id': sourceLectureId,
      'original_path': originalPath,
      if (pdfColumn.isNotEmpty) 'pdf_column': pdfColumn,
      if (pdfPaged) 'pdf_paged': true,
      'collapsed': collapsed,
      if (sectionId.isNotEmpty) 'section_id': sectionId,
      if (isSection) 'section': {'color': sectionColor},
      if (portal.isNotEmpty) 'portal': portal,
      if (positionLocked) 'position_locked': true,
      'expanded_h': expandedH,
      if (textPinnedAnswer && fitsAsideHeight) 'fit_content': true,
      if (rotation != 0) 'rotation': rotation,
      if (contentScale != 1) 'content_scale': contentScale,
      if (quarterTurns != 0) 'quarter_turns': quarterTurns,
      if (origin != null) 'origin': origin!.json(),
      if (originAnchor != null) 'origin_anchor': originAnchor!.json(),
      if (anchorLinks.isNotEmpty) 'anchor_links': anchorLinks,
      if (termScope.isNotEmpty) 'term_scope': termScope,
      if (termSlug.isNotEmpty) 'term_slug': termSlug,
      if (srs != null) 'srs': srs!.json(),
      if (transcript != null) 'transcript': transcript!.json(),
      if (mediaRef != null) 'media_ref': mediaRef!.json(),
      'responses': Map.of(responses),
      'blocks': blocks.map((b) => b.json()).toList(),
      'sources': sources.map((a) => a.json()).toList(),
    };
  }
}

/// The card a copy was made from, at the source canvas's revision then.
class PdfOrigin {
  const PdfOrigin(this.cardId, this.source, this.first, this.last, {this.canvasId, this.spaceId, this.materialId});
  final String? canvasId, spaceId, materialId;
  final String cardId, source;
  final int first, last;

  static PdfOrigin? read(Object? value) => switch (value) {
    {'objectId': String id, 'source': String file, 'first_page': int a, 'last_page': int b}
        when a > 0 && b >= a && b <= 5000 =>
      PdfOrigin(
        id,
        file,
        a,
        b,
        canvasId: value['canvasId'] as String?,
        spaceId: value['spaceId'] as String?,
        materialId: value['materialId'] as String?,
      ),
    _ => null,
  };

  Map<String, Object> json() => {
    'objectId': cardId,
    'spaceId': ?spaceId,
    'materialId': ?materialId,
    'canvasId': ?canvasId,
    'source': source,
    'first_page': first,
    'last_page': last,
  };
}

class StudyOrigin {
  const StudyOrigin(this.canvasId, this.cardId, this.revision, this.forkedAt);
  final String canvasId, cardId;
  final int revision, forkedAt;
  static StudyOrigin? fromJson(Object? m) => m is Map && m['canvas_id'] is String && m['card_id'] is String
      ? StudyOrigin(
          m['canvas_id'] as String,
          m['card_id'] as String,
          (m['revision'] as num? ?? 0).toInt(),
          (m['forked_at'] as num? ?? 0).toInt(),
        )
      : null;
  Map<String, Object> json() => {'canvas_id': canvasId, 'card_id': cardId, 'revision': revision, 'forked_at': forkedAt};
}

enum StudySelectionKind { ink, text, document, video, other }

StudySelectionKind studyCardSelectionKind(StudyCard card) => switch (card.type) {
  'text' || 'note' || 'explanation' || 'knowledge' || 'practice' => StudySelectionKind.text,
  'pdfdoc' || 'pdf' || 'image' => StudySelectionKind.document,
  'lecture' || 'video' => StudySelectionKind.video,
  _ => StudySelectionKind.other,
};

/// Only an explicitly requested card set enters batch review.
bool studyAnswerNeedsDraft(Map turn) => turn['result']?['keep_intent'] == 'cards';

const double cardHeaderHeight = 36;

/// Shared geometry for rendering, title hit testing and rotated corner grips.
class StudyCardTransform {
  StudyCardTransform(this.card);
  final StudyCard card;
  double get angle => card.rotation + card.quarterTurns * math.pi / 2;
  Size get layoutSize => card.contentRect.size / card.contentScale;
  Offset toWorld(Offset local) {
    final p = local * card.contentScale - card.contentRect.size.center(Offset.zero);
    return card.rect.center +
        Offset(p.dx * math.cos(angle) - p.dy * math.sin(angle), p.dx * math.sin(angle) + p.dy * math.cos(angle));
  }

  Offset toLocal(Offset world) {
    final p = world - card.rect.center;
    return (Offset(p.dx * math.cos(angle) + p.dy * math.sin(angle), -p.dx * math.sin(angle) + p.dy * math.cos(angle)) +
            card.contentRect.size.center(Offset.zero)) /
        card.contentScale;
  }

  List<Offset> get corners => [
    toWorld(Offset.zero),
    toWorld(Offset(layoutSize.width, 0)),
    toWorld(Offset(layoutSize.width, layoutSize.height)),
    toWorld(Offset(0, layoutSize.height)),
  ];

  StudyCardEdge nearestEdge(Offset point) => StudyCardEdge.values.reduce(
    (a, b) => (edgeCenter(a) - point).distanceSquared <= (edgeCenter(b) - point).distanceSquared ? a : b,
  );

  Offset edgeCenter(StudyCardEdge edge) {
    final size = layoutSize;
    return toWorld(switch (edge) {
      StudyCardEdge.top => Offset(size.width / 2, 0),
      StudyCardEdge.right => Offset(size.width, size.height / 2),
      StudyCardEdge.bottom => Offset(size.width / 2, size.height),
      StudyCardEdge.left => Offset(0, size.height / 2),
    });
  }

  /// Only an explicit change to an open aside's local height overrides auto-fit.
  double expandedHeightForFrame(Rect frame) {
    if (!card.derivedAsideCard || card.collapsed) return card.expandedH;
    final height = card.quarterTurns.isEven ? frame.height : frame.width;
    return (height - card.contentRect.height).abs() > .5 ? height : card.expandedH;
  }

  /// Changes the local height while leaving the top edge in place.
  Rect withLayoutHeight(double height) {
    final worldHeight = math.max(24.0, height * card.contentScale);
    return Rect.fromCenter(
      center: toWorld(Offset(layoutSize.width / 2, worldHeight / card.contentScale / 2)),
      width: card.quarterTurns.isEven ? card.rect.width : worldHeight,
      height: card.quarterTurns.isEven ? worldHeight : card.rect.height,
    );
  }
}

const currentCanvasFormat = 10, anchorFormat = 9, positionLockFormat = 8;

bool hasAnchorData(StudyCard card) =>
    card.anchorLinks.isNotEmpty || card.termScope.isNotEmpty || card.termSlug.isNotEmpty;

/// The oldest format that can hold a canvas, so older apps keep opening it.
/// [floor] is the format it already had.
int writtenFormat({
  required int floor,
  required List<StudyCard> cards,
  required bool plugins,
  required bool surfaceInk,
  required bool linkAnchors,
}) {
  if (surfaceInk || cards.any((c) => c.paperWidth != 760 || c.readingMarks.isNotEmpty) || linkAnchors) {
    return currentCanvasFormat;
  }
  var version = math.max(floor, plugins ? 5 : 3);
  if (version >= anchorFormat) return version;
  // A later card may need anchors even after a geometry lock raised the floor.
  for (final card in cards) {
    if (hasAnchorData(card)) return anchorFormat;
    if (card.positionLocked) version = positionLockFormat;
    if (version >= positionLockFormat) continue;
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

// Rect width and height subtract two world coordinates. A rotation at a
// limit can turn 24 into 23.99999999999997. Keep larger errors observable.
Map<String, Object?> cardRow(StudyCard card) {
  final row = card.json();
  for (final key in const ['w', 'h']) {
    final size = row[key] as double;
    if (size < 24 && size >= 24 - 1e-7) row[key] = 24.0;
    if (size > 100000 && size <= 100000 + 1e-7) row[key] = 100000.0;
  }
  return row;
}
