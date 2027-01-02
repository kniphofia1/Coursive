import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show GptMarkdownTheme;
import 'package:url_launcher/url_launcher.dart';

import '../../core/api.dart' show errorText;
import '../../core/mobile_platform.dart';
import '../../core/models.dart' hide Source;
import '../../l10n/l10n.dart';
import '../../theme/markdown_theme.dart';
import '../../theme/tokens.dart';
import '../../widgets/md_reader.dart' show MdReaderController;
import '../../widgets/states.dart';
import '../library/markdown_focus_reader.dart' show MarkdownFocusReader;
import '../player/lecture_player.dart';
import '../player/pdf_dock.dart';
import '../player/recording_navigation.dart';
import 'model/markdown_passage_locator.dart';
import 'model/study_document.dart';
import 'readers/knowledge_card.dart';
import 'readers/study_paper_reader.dart';
import 'scope/canvas_config.dart';
import 'scope/canvas_ports.dart';
import 'scope/canvas_tool_widgets.dart';
import 'scope/study_canvas_paint.dart';
import 'scope/study_desk_rich.dart';
import 'scope/study_document_parse.dart';
import 'scope/reader_ink.dart';
import 'scope/study_image_reader.dart';
import 'scope/study_pdf_ui.dart';
import 'scope/study_video_reader.dart';
import 'selection/canvas_graph_actions.dart';
import 'selection/study_markdown_reader.dart';
import 'selection/study_pdf_selection.dart';
import 'selection/study_ui_fabric_bridge.dart';
import 'selection/study_widget_card.dart';
import 'study_conversation_ui.dart';
import 'study_drawer_view.dart';

class MaterialReaderController extends MaterialReaderBase
    with StudyMarkdownEditing, CanvasPaperSelection, StudyPaperFocus, CanvasDocumentParse, StudyVideoReader {
  MaterialReaderController(super.canvasScope);
  @override
  StudyCard? focusedMaterial;
  @override
  String? readerAsideId;
  String? _positionedReaderAside;
  bool? _readerWideLayout;
  bool _readerFollowingPassage = false;
  @override
  final focusedMarkdown = MdReaderController();
  @override
  final readerEvidence = ValueNotifier<Map?>(null);
  @override
  bool get readingDocument => focusedMaterial != null && focusedMaterial?.type != 'lecture';
  @override
  StudyCard? returnToMaterial;
  @override
  final documentReaders = <String, GlobalKey>{};
  Object? _frameRequest;
  final _materialReaders = <String, GlobalKey>{};
  @override
  StudyDocument? markdownMarksDocument;
  @override
  int markdownMarksEdit = -1;
  @override
  Map<String, Map<int?, List<CanvasMarkdownMark>>> markdownMarks = {};
  @override
  bool get inlinePDF =>
      widget.pdfLibraryRoot != null &&
      (Platform.isMacOS || Platform.isWindows || MobilePlatform.mobile || widget.openCanvasPDF != DockPDF.open);
  @override
  final pdfBodies = <String, GlobalKey<CanvasPdfState>>{};
  @override
  final papers = StudyCanvasPapers();
  @override
  final markdownScroll = <String, MarkdownScroll>{};

  @override
  Widget cardBody(StudyDocument d, StudyCard c) {
    if (c.portal.isNotEmpty) return PortalCard(scope: canvasScope, card: c);
    if (c.type == 'video' && c.mediaRef != null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          _cardContent(d, c),
          Positioned(
            top: 4,
            right: 4,
            child: IconButton.filledTonal(
              tooltip: l10n.mediaReconnect,
              icon: const Icon(Icons.link, size: 17),
              onPressed: () => MediaReconnect(canvasScope, c).choose(),
            ),
          ),
        ],
      );
    }
    if (c.transcript == null) return _cardContent(d, c);
    if (c.blocks.isEmpty) return canvasScope.transfer.transcriptBody(c);
    return Column(
      children: [
        Expanded(child: _cardContent(d, c)),
        const Divider(height: 1),
        Expanded(child: canvasScope.transfer.transcriptBody(c)),
      ],
    );
  }

  Widget _cardContent(StudyDocument d, StudyCard c) => switch (c.type) {
    _ when canvasScope.edits.textCard == c && focusedMaterial != c => canvasScope.edits.textEditor(c),
    'lecture' || 'video' || 'pdfdoc' => _cardMaterial(c),
    _ when readerHostsAside(c) => const SizedBox.shrink(),
    'widget' => StudyWidgetCard(key: ObjectKey(c), owner: canvasScope, card: c),
    'conversation' => _passageConversation(c),
    'text' when c.generation == 'audio-recording' => canvasScope.media.recordingBody(c),
    'text' when c.generation == 'import-pending' => canvasScope.transfer.importBody(c),
    'text' when c.generation == 'office-original' || c.generation == 'file-original' => Center(
      child: TextButton.icon(
        onPressed: () => canvasScope.transfer.openOffice(c),
        icon: const Icon(Icons.open_in_new),
        label: Text(l10n.coursewareOpenOriginal),
      ),
    ),
    'text' when c.generation == 'web-link' => Center(
      child: TextButton.icon(
        onPressed: () async {
          final uri = webAddress(c.text);
          if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
            if (mounted) toast(l10n.studyOriginalUnavailable, kind: ToastKind.warning);
          }
        },
        icon: const Icon(Icons.open_in_new),
        label: Text(c.text, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ),
    'pdf' when canvasScope.scene.pdfPageCard(c) => _cardMaterial(c),
    'pdf' => _flatPaper(c),
    'image' => ColoredBox(color: Colors.white, child: _filePreview(c)),
    'text' => _textReadingBody(c),
    'note' || 'explanation' || 'knowledge' || 'practice' => KeyedSubtree(
      key: ValueKey('${c.id}:${canvasScope.scene.cardTextEpoch}'),
      child: CanvasKnowledgeBody(
        card: c,
        navigation: canvasScope.evidence.evidenceFocus,
        markdown: (index, body) => markdownPassage(c, body, block: index),
        onSource: canvasScope.evidence.focusSource,
        editable: d.editable(c.layer),
        onBeginAnswer: d.checkpoint,
        onExercise: (index, review) => canvasScope.drawer.askAboutExercise(c, index, review: review),
        onAnswer: (i, value) {
          if (d.editable(c.layer)) {
            c.responses['$i'] = value;
            d.changed();
          }
        },
      ),
    ),
    _ => SingleChildScrollView(child: canvasScope.scene.plainCardText(c)),
  };

  @override
  void openMaterialReader(StudyCard card) {
    if (card.type == 'video') {
      unawaited(openVideo(card, expanded: true));
      return;
    }
    focusReader(card);
  }

  @override
  void focusReader(StudyCard card) {
    canvasScope.viewport.motion.interrupt();
    FocusManager.instance.primaryFocus?.unfocus();
    update(() {
      canvasScope.tools.activeTool = StudyTool.select;
      if (returnToMaterial == null) dismissReaderAside();
      readerEvidence.value = null;
      focusedMaterial = card;
      if (card.type == 'video') canvasScope.media.activeLocalVideo = card.id;
    });
  }

  @override
  void closeMaterialReader() {
    _frameRequest = null;
    focusedMarkdown.saveVisiblePosition();
    final card = focusedMaterial;
    if (card?.type == 'lecture' && returnToMaterial != null) {
      unawaited(widget.ctl.pause());
    }
    update(() {
      if (returnToMaterial == null) dismissReaderAside();
      readerEvidence.value = null;
      focusedMaterial = returnToMaterial;
      returnToMaterial = null;
    });
  }

  Widget _readerActions(StudyDocument d) {
    final tools = canvasScope.tools;
    return ListenableBuilder(
      listenable: Listenable.merge([d, tools.revision, canvasScope.edits.selectionTransform.controls]),
      builder: (_, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const ValueKey('study-tool-select'),
            tooltip: l10n.studyReadTool,
            icon: const Icon(Icons.near_me_outlined),
            isSelected: tools.activeTool == StudyTool.select,
            onPressed: () => tools.chooseTool(StudyTool.select),
          ),
          IconButton(tooltip: l10n.commonUndo, icon: const Icon(Icons.undo), onPressed: d.canUndo ? d.undo : null),
          IconButton(tooltip: l10n.studyRedo, icon: const Icon(Icons.redo), onPressed: d.canRedo ? d.redo : null),
        ],
      ),
    );
  }

  @override
  Widget materialReader(StudyCard card) {
    final reader = _reader(card);
    if (card.type == 'lecture' || card.type == 'video' || card == canvasScope.edits.textCard) return reader;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        final keys = HardwareKeyboard.instance;
        final focus = FocusManager.instance.primaryFocus?.context;
        if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.keyZ) return KeyEventResult.ignored;
        if (!keys.isControlPressed && !keys.isMetaPressed) return KeyEventResult.ignored;
        if (focus?.widget is EditableText || focus?.findAncestorWidgetOfExactType<EditableText>() != null) {
          return KeyEventResult.ignored;
        }
        if (keys.isShiftPressed) {
          document!.redo();
        } else if (pdfBodies[card.id]?.currentState?.reader.currentState?.cancelShapePreview() != true) {
          unawaited(document!.undo());
        }
        return KeyEventResult.handled;
      },
      child: reader,
    );
  }

  Widget _reader(StudyCard card) {
    if (card == canvasScope.edits.textCard && card.markdownReader) {
      return Scaffold(
        appBar: AppBar(automaticallyImplyLeading: false, title: Text(canvasScope.scene.cardHeader(card))),
        body: canvasScope.edits.textEditor(card),
      );
    }
    if (card.markdownReader) {
      final related = document!.cards
          .where(
            (other) =>
                !other.selectionAside &&
                other.derivedAsideCard &&
                document!.visible(other.layer) &&
                other.sources.any((a) => a.objectId == card.id),
          )
          .toList();
      final aside = related.where(readerHostsAside).firstOrNull;
      Widget readingPage(Map? mark, ValueChanged<Map<String, dynamic>>? save) => MarkdownFocusReader(
        controller: focusedMarkdown,
        headerActions: _readerActions(document!),
        toolbarGap: readerDockGap,
        prefix: pinnedFabricPrefix(card),
        paperBuilder: (sections) {
          final body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: sections);
          final padded = Padding(padding: const EdgeInsets.all(Space.lg + Space.xxs), child: body);
          final ink = ReaderInk(canvasScope, card, space: InkSpace.markdown, child: padded);
          return _annotatedPaper(document!, card, ink);
        },
        fabric: cardFabric(canvasScope, card, reader: true),
        annotationsMenu: related.isEmpty
            ? null
            : SubmenuButton(
                leadingIcon: const Icon(Icons.forum_outlined),
                menuChildren: [
                  for (final c in related)
                    MenuItemButton(
                      leadingIcon: Icon(c.passageNote ? Icons.notes : Icons.forum_outlined),
                      onPressed: () => showPassageCard(c),
                      child: SizedBox(
                        width: 190,
                        child: Text(canvasScope.scene.cardHeader(c), maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ),
                ],
                child: Text(l10n.studyReaderAsides),
              ),
        bookmark: mark,
        onBookmark: save,
        decorateSection: (text, offset, child) => ListenableBuilder(
          listenable: canvasScope.tools.selectMode,
          builder: (_, _) => markdownPassage(card, text, sectionOffset: offset, rendered: child),
        ),
        document: Note({
          'id': card.documentId,
          'title': card.title,
          'body': card.text,
          'path': card.originalPath.isEmpty ? card.source : card.originalPath,
          'course_id': widget.player?.course?.id ?? '',
          'lecture_id': card.sourceLectureId.isEmpty ? widget.player?.lectureId ?? '' : card.sourceLectureId,
          'source': card.assistantMarkdown ? 'agent' : '',
        }),
        onBack: closeMaterialReader,
        onEdit: document!.editable(card.layer) ? () => canvasScope.edits.text(card) : null,
        onPlay: playReadingReference,
      );
      final source = card.documentId.isNotEmpty
          ? 'document/${card.documentId}'
          : card.source.isNotEmpty
          ? 'source/${card.source}'
          : 'card/${card.id}';
      final page = DocumentReadingPosition(
        key: ValueKey((widget.apiWorkspace, source)),
        api: widget.api,
        board: widget.apiWorkspace,
        source: source,
        buildPage: readingPage,
      );
      return MarkdownTheme(
        child: Builder(
          builder: (context) {
            return GptMarkdownTheme(
              gptThemeData: GptMarkdownTheme.of(context),
              key: documentReaders.putIfAbsent(card.id, GlobalKey.new),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 800;
                  if (aside != null &&
                      (_positionedReaderAside != aside.id || (_readerFollowingPassage && _readerWideLayout != wide))) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted && _readerFollowingPassage && readerHostsAside(aside)) {
                        unawaited(_returnToReaderPassage(card, aside, automatic: true));
                      }
                    });
                  }
                  _positionedReaderAside = aside?.id;
                  _readerWideLayout = wide;
                  final cs = Theme.of(context).colorScheme;
                  return Flex(
                    direction: wide ? Axis.horizontal : Axis.vertical,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: NotificationListener<UserScrollNotification>(
                          onNotification: (event) {
                            if (event.direction != ScrollDirection.idle) _readerFollowingPassage = false;
                            return false;
                          },
                          child: page,
                        ),
                      ),
                      if (aside != null)
                        ConstrainedBox(
                          constraints: wide
                              ? BoxConstraints.tightFor(width: (constraints.maxWidth * .32).clamp(280.0, 420.0))
                              : BoxConstraints(maxHeight: constraints.maxHeight * .48),
                          child: Material(
                            color: cs.surfaceContainerLow,
                            shape: wide
                                ? Border(left: BorderSide(color: cs.outlineVariant))
                                : Border(top: BorderSide(color: cs.outlineVariant)),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Row(
                                  children: [
                                    const SizedBox(width: Space.md),
                                    Expanded(
                                      child: Text(
                                        canvasScope.scene.cardHeader(aside),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: Theme.of(context).textTheme.titleSmall,
                                      ),
                                    ),
                                    if (_readerPassageAnchor(card, aside) != null)
                                      Tooltip(
                                        message: l10n.studyBackToPassage,
                                        excludeFromSemantics: true,
                                        child: TextButton.icon(
                                          onPressed: () {
                                            _readerFollowingPassage = true;
                                            unawaited(_returnToReaderPassage(card, aside));
                                          },
                                          icon: const Icon(Icons.reply, size: 18),
                                          label: Text(l10n.studyBackToPassage),
                                        ),
                                      ),
                                    if (aside.passageNote &&
                                        document!.editable(aside.layer) &&
                                        canvasScope.edits.editingPassage != aside.id)
                                      IconButton(
                                        tooltip: l10n.studyEditAnnotation,
                                        style: canvasToolFeedback(context),
                                        onPressed: () => update(() => canvasScope.edits.editingPassage = aside.id),
                                        icon: const Icon(Icons.edit_outlined),
                                      ),
                                    IconButton(
                                      tooltip: l10n.commonCollapse,
                                      style: canvasToolFeedback(context),
                                      onPressed: () => update(dismissReaderAside),
                                      icon: Icon(wide ? Icons.chevron_right : Icons.expand_more),
                                    ),
                                  ],
                                ),
                                Flexible(
                                  child: aside.passageAside
                                      ? _passageConversation(aside)
                                      : _textReadingBody(aside, sidebar: true),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            );
          },
        ),
      );
    }
    final d = document!;
    final recording = (card.type == 'lecture' && widget.player != null) || card.type == 'video';
    final player = card.type == 'lecture'
        ? widget.player
        : canvasScope.media.localVideoKeys[card.id]?.currentState?.session;
    final layout = StudyCardTransform(card).layoutSize;
    final height = card.collapsed ? (card.expandedH > 0 ? card.expandedLayoutHeight : 440.0) : layout.height;
    final body = switch (card.type) {
      'lecture' || 'video' || 'pdfdoc' || 'pdf' => _materialBody(card),
      'image' => StudyImageReader(
        key: ValueKey('study-image-reader/${card.id}'),
        image: NetworkImage(widget.api.fileUrl(card.path)),
        owner: canvasScope,
        card: card,
      ),
      'conversation' => Center(
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 540), child: cardBody(d, card)),
      ),
      _ when card.generated || card.type == 'text' => Center(
        child: FittedBox(
          child: SizedBox.fromSize(
            size: Size(layout.width, math.max(1, height - cardHeaderHeight)),
            child: ListenableBuilder(
              listenable: canvasScope.tools.selectMode,
              builder: (_, _) => ReaderInk(canvasScope, card, child: cardBody(d, card)),
            ),
          ),
        ),
      ),
      _ => cardBody(d, card),
    };
    return Scaffold(
      backgroundColor: card.type == 'video' || card.type == 'lecture'
          ? Colors.black
          : Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        leading: BackButton(onPressed: closeMaterialReader),
        actions: [
          if (card.type != 'lecture' && card.type != 'video') _readerActions(d),
          if (recording)
            IconButton(
              tooltip: l10n.studySaveRecordingFrame,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _frameRequest == null && d.editable(d.activeLayer)
                  ? () => _extractRecordingFrame(d, card)
                  : null,
            ),
          if (player != null && player.segments.isNotEmpty)
            IconButton(
              tooltip: l10n.studySaveCaption,
              icon: const Icon(Icons.post_add),
              onPressed: d.editable(d.activeLayer) ? () => _extractCaption(d, card, player) : null,
            ),
          if (player != null && (player.segments.isNotEmpty || player.chapters.isNotEmpty))
            IconButton(
              tooltip: l10n.studyShelfPanel,
              icon: const Icon(Icons.list_alt_outlined),
              onPressed: () => navigateRecording(context, player),
            ),
        ],
        title: Text(canvasScope.scene.cardHeader(card), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: card.type == 'pdfdoc' || card.type == 'pdf'
          ? paperReader(d, card, body)
          : player != null && player.segments.isNotEmpty
          ? Column(
              children: [
                Expanded(child: body),
                canvasScope.transfer.liveCaption(card, player),
              ],
            )
          : body,
    );
  }

  void _extractCaption(StudyDocument d, StudyCard source, LecturePlayer ctl) {
    final ms = ctl.position.value.inMilliseconds;
    final index = ctl.segmentAt(ms);
    if (index < 0 || index >= ctl.segments.length || ctl.segments[index].endMs <= ms) {
      toast(l10n.studyNoCaptionAtTime, kind: ToastKind.warning);
      return;
    }
    final caption = ctl.segments[index];
    if (!d.canAddObjects()) {
      toast(l10n.studyCardLimit, kind: ToastKind.warning);
      return;
    }
    final card = canvasScope.bars.transcriptCard([caption], source.rect.center, source: source);
    _addExcerpt(d, source, card);
  }

  Future<void> _extractRecordingFrame(StudyDocument d, StudyCard source) async {
    final request = Object();
    final ms = (source.type == 'lecture'
        ? widget.ctl.position.value.inMilliseconds
        : canvasScope.media.localVideoTimes[source.id] ?? 0);
    final stamp = (source.path, source.originalPath, source.sourceLectureId);
    update(() => _frameRequest = request);
    void check() {
      if (!mounted ||
          document != d ||
          !d.cards.contains(source) ||
          !d.visible(source.layer) ||
          focusedMaterial?.id != source.id ||
          _frameRequest != request ||
          (source.path, source.originalPath, source.sourceLectureId) != stamp) {
        throw FormatException(l10n.studySelectionChanged);
      }
      if (!d.editable(d.activeLayer)) {
        throw FormatException(l10n.studyPickLayer);
      }
      if (!d.canAddObjects()) throw FormatException(l10n.studyCardLimit);
    }

    try {
      check();
      final bytes = await canvasScope.transfer.recordingFrame(source, ms, check);
      check();
      final name = 'frame-$ms.png';
      final result = await widget.api.importStudyAsset(widget.canvasId, name, Stream.value(bytes), bytes.length);
      check();
      final card = StudyCard.fromJson((result['objects'] as List).single as Map);
      if (card.type != 'image') {
        throw FormatException(l10n.studySnapshotVideoFailed);
      }
      card.sources = [
        StudyAnchor(
          id: studyId(),
          objectId: source.id,
          kind: 'video',
          workspaceId: widget.apiWorkspace,
          timeStartMs: ms,
          timeEndMs: ms + 1,
        ),
      ];
      card.layer = d.activeLayer;
      _addExcerpt(d, source, card);
    } catch (e) {
      if (mounted && _frameRequest == request && focusedMaterial?.id == source.id) {
        toast(errorText(e), kind: ToastKind.error);
      }
    } finally {
      if (mounted && _frameRequest == request) {
        update(() => _frameRequest = null);
      }
    }
  }

  void _addExcerpt(StudyDocument d, StudyCard source, StudyCard card) {
    card.rect = canvasScope.drawer.placeNear(source.visualBounds, card.rect.size);
    d.checkpoint();
    d.cards.add(card);
    d.changed();
  }

  StudyAnchor? _readerPassageAnchor(StudyCard source, StudyCard aside) =>
      aside.sources.where((a) => a.objectId == source.id && a.quote.isNotEmpty).firstOrNull;

  Future<void> _returnToReaderPassage(StudyCard source, StudyCard aside, {bool automatic = false}) async {
    final anchor = _readerPassageAnchor(source, aside);
    if (anchor == null) return;
    final origin = document;
    final body = source.text;
    final revision = PassageRevision(body);
    final sectionOffset = markdownReaderSectionOffset(anchor.id);
    if (sectionOffset != null && anchor.start == 0 && anchor.end == 0) {
      if (anchor.fingerprint != 'source-${revision.hash}') {
        if (!automatic) toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
        return;
      }
      final section = await focusedMarkdown.revealSourceOffset(sectionOffset);
      if (section == null ||
          section != sectionOffset ||
          !mounted ||
          document != origin ||
          !readerHostsAside(aside) ||
          source.text != body) {
        return;
      }
      readerEvidence.value = {'section_offset': section, 'anchor': anchor.json()};
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    final range = revision.source(anchor.quote, (start: anchor.start, end: anchor.end), anchor.fingerprint);
    if (range == null) {
      if (!automatic) toast(l10n.studyEvidenceStale, kind: ToastKind.warning);
      return;
    }
    final start = range.start;
    final section = await focusedMarkdown.revealSourceOffset(start);
    if (section == null || !mounted || document != origin || !readerHostsAside(aside) || source.text != body) {
      return;
    }
    readerEvidence.value = {
      'section_offset': section,
      'anchor': {...anchor.json(), 'start': start, 'end': range.end, 'fingerprint': 'source-${revision.hash}'},
    };
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  bool readerHostsAside(StudyCard aside) {
    final source = returnToMaterial ?? focusedMaterial;
    return source != null &&
        source.markdownReader &&
        source != canvasScope.edits.textCard &&
        !widget.fullscreen &&
        aside.derivedAsideCard &&
        aside.id == readerAsideId &&
        aside.sources.any((a) => a.objectId == source.id);
  }

  @override
  void dismissReaderAside() {
    if (canvasScope.edits.editingPassage == readerAsideId) {
      canvasScope.edits.editingPassage = null;
      canvasScope.edits.passageEditCheckpoint = null;
    }
    readerAsideId = _positionedReaderAside = null;
    _readerFollowingPassage = false;
  }

  @override
  void showPassageCard(StudyCard card) {
    final source = focusedMaterial;
    if (source != null && source.markdownReader && card.sources.any((a) => a.objectId == source.id)) {
      update(() {
        if (canvasScope.edits.editingPassage != card.id) canvasScope.edits.editingPassage = null;
        _readerFollowingPassage = true;
        readerAsideId = card.id;
      });
    } else if (card.canvasAside && card.sources.isEmpty && !card.collapsed) {
      // Keep the source and its selection in place when the new composer fits.
      if (!canvasScope.viewport.visibleWorld.contains(card.rect.topLeft) ||
          !canvasScope.viewport.visibleWorld.contains(card.rect.bottomRight)) {
        canvasScope.evidence.centerInReadingArea(card.visualBounds, fromStart: true);
      }
    } else {
      canvasScope.drawer.revealCard(card);
    }
  }

  Widget _passageConversation(StudyCard card) => card.canvasAside
      ? readingScroll(
          card,
          CanvasHistoricalAside(key: ValueKey(card.conversationId), owner: canvasScope, card: card),
          canvas: !readerHostsAside(card) && focusedMaterial != card,
        )
      : CanvasConversationBody(
          key: canvasScope.drawer.conversationKeys.putIfAbsent(card.id, () => GlobalKey()),
          owner: canvasScope,
          card: card,
          initial:
              canvasScope.drawer.initialConversations[card.id] ??
              (!card.passageAside || card.sources.isEmpty
                  ? null
                  : {'query': passageQuery(card.sources.first), 'visuals': <Map<String, dynamic>>[]}),
        );

  // Move the live reader between the card body and the expanded view.
  Widget _cardMaterial(StudyCard card) {
    if ((!card.markdownReader && (focusedMaterial?.id == card.id || returnToMaterial?.id == card.id)) ||
        (widget.fullscreen && card.type == 'lecture') ||
        (inlinePDF && card.nativePdf && card.collapsed)) {
      return const SizedBox.shrink();
    }
    final body = _materialBody(card);
    return card.type == 'video' || card.type == 'lecture'
        ? canvasScope.transfer.snapshotVideo(card, canvasScope.input.videoInput(body))
        : body;
  }

  Widget _materialBody(StudyCard card) => KeyedSubtree(
    key: _materialReaders.putIfAbsent(card.id, GlobalKey.new),
    child: switch (card.type) {
      'video' when card.generation == 'desk-lecture' => CanvasDeskLecturePreview(
        api: widget.api,
        lecture: canvasScope.media.lectureLinks.recordingId(card),
        open: () => playReadingReference(canvasScope.media.lectureLinks.recordingId(card), 0),
      ),
      'lecture' when widget.player == null => Center(child: Text(l10n.playerNoVideo)),
      'lecture' when widget.ctl.mediaLoading && widget.ctl.source == null => const Center(
        child: CircularProgressIndicator(),
      ),
      'lecture' when widget.ctl.mediaError != null => Center(child: Text(l10n.playerNoVideo)),
      'lecture' => widget.video,
      'video' => videoBody(card),
      'pdfdoc' when inlinePDF && card.nativePdf => _inlinePaper(card),
      'pdfdoc' => CanvasPDFBody(owner: canvasScope, card: card),
      'pdf' when canvasScope.scene.pdfPageCard(card) => _inlinePaper(card, root: document!.cardById(card.pdfColumn)),
      'pdf' => _flatPaper(card),
      _ => _textReadingBody(card),
    },
  );

  Widget _filePreview(StudyCard card) {
    Widget unavailable() => Center(child: Material(child: Text(l10n.studyImageFailed)));
    // Unresolved attachments have no file to fetch. Avoid a request and a
    // second build of every missing image as a column enters the viewport.
    if (card.path.isEmpty) return unavailable();
    return Image(
      image: ResizeImage(
        NetworkImage(widget.api.fileUrl(card.path)),
        width: 1500,
        height: 1500,
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      errorBuilder: (_, error, stack) => unavailable(),
    );
  }

  Widget _flatPaper(StudyCard card) => Stack(
    fit: StackFit.expand,
    children: [
      const ColoredBox(color: Colors.white),
      CanvasPageImage(key: ValueKey('pdf-page/${card.id}/${card.path}'), owner: canvasScope, card: card),
      if (card.pageAspect > 0)
        Center(
          child: AspectRatio(aspectRatio: card.pageAspect, child: pdfPreviewLayer(canvasScope, card)),
        ),
    ],
  );

  Widget _inlinePaper(StudyCard card, {StudyCard? root}) => CanvasPdf(
    key: pdfBodies.putIfAbsent(card.id, GlobalKey<CanvasPdfState>.new),
    owner: canvasScope,
    card: card,
    root: root,
  );

  Widget _textReadingBody(StudyCard card, {bool sidebar = false}) {
    final canvas = !sidebar && (focusedMaterial != card || card.markdownReader);
    if (canvasScope.edits.editingPassage == card.id) {
      return passageEditor(card, canvas: canvas);
    }
    final markdown = card.markdownReader || (sidebar && card.textPinnedAnswer);
    Widget body = markdown
        ? Padding(padding: const EdgeInsets.all(18), child: markdownPassage(card, card.text))
        : canvasScope.scene.plainCardText(card);
    if (card.sources.any((a) => a.documentId.startsWith('desk-source/'))) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [body, canvasScope.desk.deskSourceButtons(card.sources)],
      );
    }
    final reader = readingScroll(card, body, canvas: canvas);
    if (!canvas || !card.markdownReader || card.fitsAsideHeight) return reader;
    return LayoutBuilder(
      builder: (_, size) =>
          MarkdownPaperWindow(sheet: (height: size.maxHeight, ratio: card.paperWidth / size.maxWidth), child: reader),
    );
  }

  @override
  Widget readingScroll(StudyCard card, Widget body, {required bool canvas}) {
    final child = canvas && !card.collapsed && card.fitsAsideHeight
        ? CanvasAnnotationMeasure(onHeight: (h) => canvasScope.scene.fitAsideHeight(card, h), child: body)
        : body;
    final scroll = canvas && (card.markdownReader || card.anchorLinks.isNotEmpty)
        ? markdownScroll.putIfAbsent(card.id, MarkdownScroll.new)
        : null;
    return KeyedSubtree(
      key: ObjectKey(document),
      child: NotificationListener<ViewportNotificationMixin>(
        onNotification: (event) {
          final d = document;
          if (d != null && event.depth == 0 && card.markdownReader) scroll?.syncPaper(d, card);
          return false;
        },
        child: SingleChildScrollView(
          key: PageStorageKey('study-reader/${card.id}'),
          controller: scroll,
          primary: false,
          child: !card.markdownReader || document == null ? child : _annotatedPaper(document!, card, child),
        ),
      ),
    );
  }

  Widget _annotatedPaper(StudyDocument d, StudyCard card, Widget child) {
    final pictures = canvasScope.viewport.visibility.pictures;
    final dark = inkPaperTone(context, canvasScope.tools.paperColor).card;
    InkRows visible(Iterable<StudyStroke> strokes) => [
      for (final s in strokes)
        if (s.space == InkSpace.markdown && d.visible(s.layer)) (s, dark),
    ];
    return FittedBox(
      fit: BoxFit.fitWidth,
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: card.paperWidth,
        child: RetainedInk(
          changes: d.inkChanges.paper(card.id),
          pictures: pictures,
          paper: card.id,
          stage: Rect.zero,
          project: visible,
          paperHistory: () => visible(d.inkOnCard(card.id)),
          body: child,
        ),
      ),
    );
  }
}
