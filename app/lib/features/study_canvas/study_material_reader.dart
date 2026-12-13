part of 'study_canvas.dart';

extension _StudyMaterialReader on StudyCanvasState {
  Widget _cardBody(StudyDocument d, StudyCard c) => switch (c.type) {
    _ when c.transcript != null => _transcriptBody(c),
    _ when _textCard == c && _focusedMaterial != c => _textEditor(c),
    'lecture' || 'video' || 'pdfdoc' => _cardMaterial(c),
    _ when _readerHostsAside(c) => const SizedBox.shrink(),
    'conversation' => _passageConversation(c),
    'text' when c.generation == 'audio-recording' => _recordingBody(c),
    'text' when c.generation == 'import-pending' => _importBody(c),
    'text' when c.generation == 'office-original' || c.generation == 'file-original' => Center(child: TextButton.icon(
      onPressed: () => _openOffice(c), icon: const Icon(Icons.open_in_new),
      label: Text(l10n.coursewareOpenOriginal))),
    'text' when c.generation == 'web-link' => Center(child: TextButton.icon(
      onPressed: () async {
        final uri = _webAddress(c.text);
        if (uri == null || !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          if (mounted) _toast(l10n.studyOriginalUnavailable);
        }
      }, icon: const Icon(Icons.open_in_new), label: Text(c.text, maxLines: 1, overflow: TextOverflow.ellipsis))),
    'pdf' when _pdfPageCard(c) => _cardMaterial(c),
    'pdf' => _flatPaper(c),
    'image' => Image(
      image: ResizeImage(
        NetworkImage(widget.api.fileUrl(c.path)),
        width: 1500,
        height: 1500,
        policy: ResizeImagePolicy.fit,
      ),
      fit: BoxFit.contain,
      errorBuilder: (_, error, stack) =>
          Center(child: Text(l10n.studyImageFailed)),
    ),
    'text' => _textReadingBody(c),
    'note' ||
    'explanation' ||
    'knowledge' ||
    'practice' => KeyedSubtree(
      key: ValueKey('${c.id}:$_cardTextEpoch'),
      child: _KnowledgeBody(
        card: c,
        markdown: c.handout
            ? (index, body) =>
                  _markdownPassage(c, body, block: index)
            : null,
        onSource: _focusSource,
        editable: d.editable(c.layer),
        onBeginAnswer: d.checkpoint,
        onExercise: c.handout
            ? (index, review) =>
                  _askAboutHandout(c, index, review: review)
            : null,
        onAnswer: (i, value) {
          if (d.editable(c.layer)) {
            c.responses['$i'] = value;
            d.changed();
          }
        },
      ),
    ),
    _ => SingleChildScrollView(child: _plainCardText(c)),
  };

  void _openMaterialReader(StudyCard card) {
    if (card.type == 'video') {
      unawaited(_openVideo(card, expanded: true));
      return;
    }
    _focusReader(card);
  }

  void _focusReader(StudyCard card) {
    _motion.interrupt();
    FocusManager.instance.primaryFocus?.unfocus();
    _update(() {
      _tool = StudyTool.select;
      if (_returnToMaterial == null) _dismissReaderAside();
      _readerEvidence.value = null;
      _focusedMaterial = card;
      if (card.type == 'video') _activeLocalVideo = card.id;
    });
  }

  void _closeMaterialReader() {
    _frameRequest = null;
    _focusedMarkdown.saveVisiblePosition();
    final card = _focusedMaterial;
    if (card?.type == 'lecture' && _returnToMaterial != null) {
      unawaited(widget.ctl.pause());
    }
    _update(() {
      if (_returnToMaterial == null) _dismissReaderAside();
      _readerEvidence.value = null;
      _focusedMaterial = _returnToMaterial;
      _returnToMaterial = null;
    });
  }

  Widget _materialReader(StudyCard card) {
    if (card == _textCard && card.markdownReader) {
      return Scaffold(
        appBar: AppBar(automaticallyImplyLeading: false, title: Text(_cardHeader(card))),
        body: _textEditor(card),
      );
    }
    if (card.markdownReader) {
      final related = document!.cards.where((other) =>
          !other.selectionAside && other.derivedAsideCard && document!.visible(other.layer) &&
          other.sources.any((a) => a.objectId == card.id)).toList();
      final aside = related.where(_readerHostsAside).firstOrNull;
      Widget readingPage(Map? mark, ValueChanged<Map<String, dynamic>>? save) => MarkdownFocusReader(
        controller: _focusedMarkdown,
        annotationsMenu: related.isEmpty ? null : SubmenuButton(
          leadingIcon: const Icon(Icons.forum_outlined),
          menuChildren: [
            for (final c in related)
              MenuItemButton(
                leadingIcon: Icon(c.passageNote ? Icons.notes : Icons.forum_outlined),
                onPressed: () => _showPassageCard(c),
                child: SizedBox(width: 190, child: Text(_cardHeader(c),
                    maxLines: 1, overflow: TextOverflow.ellipsis)),
              ),
          ],
          child: Text(l10n.studyReaderAsides),
        ),
        bookmark: mark,
        onBookmark: save,
        decorateSection: (text, offset, child) => _markdownPassage(
          card,
          text,
          sectionOffset: offset,
          rendered: child,
        ),
        document: Note({
          'id': card.documentId,
          'title': card.title,
          'body': card.text,
          'path': card.originalPath.isEmpty ? card.source : card.originalPath,
          'course_id': widget._player?.course?.id ?? '',
          'lecture_id': card.sourceLectureId.isEmpty
              ? widget._player?.lectureId ?? ''
              : card.sourceLectureId,
          'source': card.assistantMarkdown ? 'agent' : '',
        }),
        onBack: _closeMaterialReader,
        onEdit: document!.editable(card.layer) ? () => _text(card) : null,
        onPlay: _playReadingReference,
      );
      final source = card.documentId.isNotEmpty ? 'document/${card.documentId}' :
          card.source.isNotEmpty ? 'source/${card.source}' : 'card/${card.id}';
      final page = _DocumentReadingPosition(
              key: ValueKey((widget.apiWorkspace, source)),
              api: widget.api, board: widget.apiWorkspace, source: source,
              buildPage: readingPage,
            );
      final markdownTheme = GptMarkdownTheme.of(context);
      final tableStyle = markdownTheme.styleSheet.table ?? const TableStyle();
      return GptMarkdownTheme(
        gptThemeData: markdownTheme.copyWith(styleSheet: markdownTheme.styleSheet.copyWith(
          table: tableStyle.copyWith(overflow: TableOverflow.wrap),
        )),
        key: _documentReaders.putIfAbsent(card.id, GlobalKey.new),
        child: LayoutBuilder(builder: (context, constraints) {
          final wide = constraints.maxWidth >= 800;
          if (aside != null &&
              (_positionedReaderAside != aside.id ||
                  (_readerFollowingPassage && _readerWideLayout != wide))) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _readerFollowingPassage && _readerHostsAside(aside)) {
                unawaited(_returnToReaderPassage(card, aside, automatic: true));
              }
            });
          }
          _positionedReaderAside = aside?.id;
          _readerWideLayout = wide;
          final cs = Theme.of(context).colorScheme;
          return Flex(direction: wide ? Axis.horizontal : Axis.vertical,
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: NotificationListener<UserScrollNotification>(
              onNotification: (event) {
                if (event.direction != ScrollDirection.idle) _readerFollowingPassage = false;
                return false;
              },
              child: page,
            )),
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
                  mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    const SizedBox(width: Space.md),
                    Expanded(child: Text(_cardHeader(aside), maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleSmall)),
                    if (_readerPassageAnchor(card, aside) != null)
                      Tooltip(message: l10n.studyBackToPassage, excludeFromSemantics: true,
                        child: TextButton.icon(
                          onPressed: () {
                            _readerFollowingPassage = true;
                            unawaited(_returnToReaderPassage(card, aside));
                          },
                          icon: const Icon(Icons.reply, size: 18),
                          label: Text(l10n.studyBackToPassage),
                        ),
                      ),
                    if (aside.passageNote && document!.editable(aside.layer) &&
                        _editingPassage != aside.id)
                      IconButton(tooltip: l10n.studyEditAnnotation,
                    style: _canvasToolFeedback(context),
                          onPressed: () => _update(() => _editingPassage = aside.id),
                          icon: const Icon(Icons.edit_outlined)),
                    IconButton(tooltip: l10n.commonCollapse,
                    style: _canvasToolFeedback(context),
                        onPressed: () => _update(_dismissReaderAside),
                        icon: Icon(wide ? Icons.chevron_right : Icons.expand_more)),
                  ]),
                  Flexible(child: aside.passageAside
                      ? _passageConversation(aside)
                      : _textReadingBody(aside, sidebar: true)),
                ])),
              ),
          ]);
        }),
      );
    }
    final d = document!;
    final recording = card.type == 'lecture' || card.type == 'video';
    final player = card.type == 'lecture' ? widget.ctl : _localVideoKeys[card.id]?.currentState?._session;
    final body = switch (card.type) {
      'lecture' || 'video' || 'pdfdoc' || 'pdf' => _materialBody(card),
      'image' => StudyImageReader(
        key: ValueKey('study-image-reader/${card.id}'),
        image: NetworkImage(widget.api.fileUrl(card.path)), document: d, card: card,
        border: _selection.contains(card.id) ? 2 : 1, color: _color,
        width: _penWidth, brush: _brush, pressure: (event) => penPressure(event, pencil: _brush.family == 'pencil'),
        onLimit: () => _toast(l10n.studyInkLimit),
      ),
      'conversation' => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 540), child: _cardBody(d, card))),
      _ => _cardBody(d, card),
    };
    return Scaffold(
      backgroundColor: card.type == 'video' || card.type == 'lecture'
          ? Colors.black
          : Theme.of(context).colorScheme.surface,
      appBar: AppBar(
        leading: BackButton(onPressed: _closeMaterialReader),
        actions: [
          if (recording)
            IconButton(tooltip: l10n.studySaveRecordingFrame, icon: const Icon(Icons.add_photo_alternate_outlined),
              onPressed: _frameRequest == null && d.editable(d.activeLayer) ? () => _extractRecordingFrame(d, card) : null),
          if (player != null && player.segments.isNotEmpty)
            IconButton(tooltip: l10n.studySaveCaption, icon: const Icon(Icons.post_add),
              onPressed: d.editable(d.activeLayer) ? () => _extractCaption(d, card, player) : null),
          if (player != null && (player.segments.isNotEmpty || player.chapters.isNotEmpty))
            IconButton(tooltip: l10n.studyShelfPanel, icon: const Icon(Icons.list_alt_outlined),
              onPressed: () => navigateRecording(context, player)),
        ],
        title: Text(_cardHeader(card), maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      body: card.type == 'pdfdoc' || card.type == 'pdf' ? _paperReader(d, card, body)
          : player != null && player.segments.isNotEmpty
              ? Column(children: [Expanded(child: body), _liveCaption(card, player)])
              : body,
    );
  }

  void _extractCaption(StudyDocument d, StudyCard source, LecturePlayer ctl) {
    final ms = ctl.position.value.inMilliseconds;
    final index = ctl.segmentAt(ms);
    if (index < 0 ||
        index >= ctl.segments.length ||
        ctl.segments[index].endMs <= ms) {
      _toast(l10n.studyNoCaptionAtTime);
      return;
    }
    final caption = ctl.segments[index];
    if (d.cards.length >= 2000) { _toast(l10n.studyCardLimit); return; }
    final card = _transcriptCard([caption], source.rect.center, source: source);
    _addExcerpt(d, source, card);
  }

  Future<void> _extractRecordingFrame(StudyDocument d, StudyCard source) async {
    final request = Object();
    final ms = (source.type == 'lecture' ? widget.ctl.position.value.inMilliseconds : _localVideoTimes[source.id] ?? 0);
    final stamp = (source.path, source.originalPath, source.sourceLectureId);
    _update(() => _frameRequest = request);
    void check() {
      if (!mounted ||
          document != d ||
          !d.cards.contains(source) ||
          !d.visible(source.layer) ||
          _focusedMaterial?.id != source.id ||
          _frameRequest != request ||
          (source.path, source.originalPath, source.sourceLectureId) != stamp) {
        throw FormatException(l10n.studySelectionChanged);
      }
      if (!d.editable(d.activeLayer)) {
        throw FormatException(l10n.studyPickLayer);
      }
      if (d.cards.length >= 2000) throw FormatException(l10n.studyCardLimit);
    }

    try {
      check();
      final bytes = await _recordingFrame(source, ms, check);
      check();
      final name = 'frame-$ms.png';
      final result = widget.standalone
          ? await widget.api.upload('${widget.api.notebookCanvasPath(widget.notebookId!)}/assets', {'name': name}, Stream.value(bytes), bytes.length)
          : await widget.api.importStudyAsset(widget.ctl.lectureId, name, Stream.value(bytes), bytes.length);
      check();
      final card = StudyCard.fromJson(
        (result['objects'] as List).single as Map,
      );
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
      if (mounted &&
          _frameRequest == request &&
          _focusedMaterial?.id == source.id) {
        _toast('$e');
      }
    } finally {
      if (mounted && _frameRequest == request) {
        _update(() => _frameRequest = null);
      }
    }
  }

  void _addExcerpt(StudyDocument d, StudyCard source, StudyCard card) {
    card.rect = _placeNear(source.visualBounds, card.rect.size);
    d.checkpoint();
    d.cards.add(card);
    d.changed();
  }

  StudyAnchor? _readerPassageAnchor(StudyCard source, StudyCard aside) =>
      aside.sources
          .where((a) => a.objectId == source.id && a.quote.isNotEmpty)
          .firstOrNull;

  Future<void> _returnToReaderPassage(StudyCard source, StudyCard aside, {bool automatic = false}) async {
    final anchor = _readerPassageAnchor(source, aside);
    if (anchor == null) return;
    final origin = document;
    final body = source.text;
    final revision = PassageRevision(body);
    final sectionOffset = markdownReaderSectionOffset(anchor.id);
    if (sectionOffset != null && anchor.start == 0 && anchor.end == 0) {
      if (anchor.fingerprint != 'source-${revision.hash}') {
        if (!automatic) _toast(l10n.studyEvidenceStale);
        return;
      }
      final section = await _focusedMarkdown.revealSourceOffset(sectionOffset);
      if (section == null ||
          section != sectionOffset ||
          !mounted ||
          document != origin ||
          !_readerHostsAside(aside) ||
          source.text != body) {
        return;
      }
      _readerEvidence.value = {
        'section_offset': section,
        'anchor': anchor.json(),
      };
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    final range = revision.source(anchor.quote, (start: anchor.start, end: anchor.end), anchor.fingerprint);
    if (range == null) {
      if (!automatic) _toast(l10n.studyEvidenceStale);
      return;
    }
    final start = range.start;
    final section = await _focusedMarkdown.revealSourceOffset(start);
    if (section == null || !mounted || document != origin || !_readerHostsAside(aside) ||
        source.text != body) return;
    _readerEvidence.value = {
      'section_offset': section,
      'anchor': {...anchor.json(), 'start': start, 'end': range.end,
        'fingerprint': 'source-${revision.hash}'},
    };
    WidgetsBinding.instance.scheduleFrame();
  }

  bool _readerHostsAside(StudyCard aside) {
    final source = _returnToMaterial ?? _focusedMaterial;
    return source != null && source.markdownReader && source != _textCard &&
        !widget.fullscreen && aside.derivedAsideCard && aside.id == _readerAsideId &&
        aside.sources.any((a) => a.objectId == source.id);
  }

  void _dismissReaderAside() {
    if (_editingPassage == _readerAsideId) {
      _editingPassage = null;
      _passageEditCheckpoint = null;
    }
    _readerAsideId = _positionedReaderAside = null;
    _readerFollowingPassage = false;
  }

  void _showPassageCard(StudyCard card) {
    final source = _focusedMaterial;
    if (source != null && source.markdownReader &&
        card.sources.any((a) => a.objectId == source.id)) {
      _update(() {
        if (_editingPassage != card.id) _editingPassage = null;
        _readerFollowingPassage = true;
        _readerAsideId = card.id;
      });
    } else if (card.canvasAside && card.sources.isEmpty && !card.collapsed) {
      // Keep the source and its selection in place when the new composer fits.
      if (!_visibleWorld.contains(card.rect.topLeft) || !_visibleWorld.contains(card.rect.bottomRight)) {
        _centerInReadingArea(card.visualBounds, fromStart: true);
      }
    } else {
      _revealCard(card);
    }
  }

  Widget _passageConversation(StudyCard card) => card.canvasAside
      ? _readingScroll(
          card,
          _HistoricalAside(
            key: ValueKey(card.conversationId),
            owner: this,
            card: card,
          ),
          canvas: !_readerHostsAside(card) && _focusedMaterial != card,
        )
      : _ConversationBody(
          key: _conversationKeys.putIfAbsent(
            card.id,
            () => GlobalKey<_ConversationBodyState>(),
          ),
          owner: this,
          card: card,
          initial:
              _initialConversations[card.id] ??
              (!card.passageAside || card.sources.isEmpty
                  ? null
                  : {
                      'query': _passageQuery(card.sources.first),
                      'visuals': <Map<String, dynamic>>[],
                    }),
        );

  // Move the live reader between the card body and the expanded view.
  Widget _cardMaterial(StudyCard card) {
    if ((!card.markdownReader &&
            (_focusedMaterial?.id == card.id ||
                _returnToMaterial?.id == card.id)) ||
        (widget.fullscreen && card.type == 'lecture') ||
        (_inlinePDF && card.type == 'pdfdoc' && card.collapsed)) {
      return const SizedBox.shrink();
    }
    final body = _materialBody(card);
    return card.type == 'video' || card.type == 'lecture'
        ? _snapshotVideo(card, _videoInput(body))
        : body;
  }

  Future<LinkedRecording?> _recordingInfo(StudyCard card) {
    final key = (card.sourceLectureId, card.originalPath);
    return _recordings.putIfAbsent(key, () async {
      try {
        final detail = await widget.api.get('/api/lectures/${Uri.encodeComponent(key.$1)}');
        final videos = (detail['assets'] as List? ?? const [])
            .whereType<Map>().where((asset) => asset['kind'] == 'video');
        // The lecture player resolves the first recording. Attachments can
        // share the lecture directory without sharing its timeline.
        if (videos.firstOrNull?['path'] != key.$2) return null;
        final lecture = detail['lecture'] as Map?;
        final playback = detail['playback'] as Map?;
        return (
          lectureId: key.$1,
          paths: {key.$2},
          chapters: [for (final row in jsonList(detail['timeline']).whereType<Map>()) Chapter(row.cast())],
          bookmarks: [for (final row in jsonList(detail['bookmarks']).whereType<Map>()) Bookmark(row.cast())],
          hasCaptions: ((lecture?['segments'] as num?) ?? 0) > 0 ||
              (detail['assets'] as List? ?? const []).whereType<Map>().any((a) => a['kind'] == 'transcript'),
          duration: (lecture?['duration_s'] as num? ?? 0).toInt() * 1000,
          position: (playback?['position_ms'] as num? ?? 0).toInt(),
        );
      } catch (_) {
        _recordings.remove(key); // Retry offline metadata on the next action.
        return null;
      }
    });
  }

  Widget _videoPoster(StudyCard card) {
    final poster = card.source.toLowerCase().endsWith('.jpg')
        ? Image.network(widget.api.fileUrl(card.source), fit: BoxFit.contain,
            cacheWidth: 448, excludeFromSemantics: true,
            errorBuilder: (_, _, _) => const SizedBox.shrink())
        : null;
    final prefs = context.watch<UiPrefs?>();
    return FutureBuilder(
      future: card.sourceLectureId.isEmpty || card.originalPath.isEmpty
          ? null : _recordingInfo(card),
      builder: (_, snapshot) => EmbeddedVideoPreview(
        poster: poster,
        rate: _videoRates[card.id] ?? prefs?.defaultSpeed ?? 1,
        onRate: (rate) => _update(() => _videoRates[card.id] = rate),
        captions: snapshot.data?.hasCaptions == true ? prefs?.showSubtitles : null,
        onCaptions: () => prefs?.update((p) => p.showSubtitles = !p.showSubtitles),
        onBookmark: snapshot.data == null ? null : () async {
          final info = snapshot.data!;
          try {
            final mark = await LecturePlayer.bookmarkAt(widget.api, info.lectureId, _localVideoTimes[card.id] ?? info.position);
            _recordings.remove((card.sourceLectureId, card.originalPath));
            if (mounted) _toast(l10n.playerBookmarkAdded(fmtClock(mark.tMs)));
          } catch (_) {
            if (mounted) _toast(l10n.studyVideoUnavailable);
          }
        },
        durationMs: snapshot.data?.duration ?? 0,
        positionMs: _localVideoTimes[card.id] ?? snapshot.data?.position ?? 0,
        onPlay: () => _openVideo(card, expanded: false),
        onExpand: () => _openVideo(card, expanded: true),
        onSeek: (ms) => _openVideo(card, expanded: false, at: ms),
      ),
    );
  }

  Future<void> _openVideo(
    StudyCard card, {
    required bool expanded,
    int? at,
  }) async {
    final focus = PlaybackFocus.instance;
    final ticket = focus.request();
    try {
      if (expanded) {
        _focusReader(card);
        return;
      }
      _update(() => _activeLocalVideo = card.id);
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && focus.current(ticket) && _activeLocalVideo == card.id) {
        while (_localVideoKeys[card.id]?.currentState == null && _fly.isAnimating) {
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || !focus.current(ticket) || _activeLocalVideo != card.id) return;
        }
        final video = _localVideoKeys[card.id]?.currentState;
        if (video == null || !await video.play(ticket: ticket, at: at)) {
          if (mounted && focus.current(ticket)) _toast(l10n.studyVideoUnavailable);
        }
      }
    } catch (_) {
      if (mounted) _toast(l10n.studyVideoUnavailable);
    }
  }

  Widget _materialBody(StudyCard card) => KeyedSubtree(
    key: _materialReaders.putIfAbsent(card.id, GlobalKey.new),
    child: switch (card.type) {
      'video' when card.generation == 'desk-lecture' => _DeskLecturePreview(api:widget.api,lecture:_lectureLinks.recordingId(card),open:()=>_playReadingReference(_lectureLinks.recordingId(card),0)),
      'lecture' when widget.ctl.mediaLoading && widget.ctl.source == null =>
        const Center(child: CircularProgressIndicator()),
      'lecture' when widget.ctl.mediaError != null => Center(
        child: Text(l10n.playerNoVideo),
      ),
      'lecture' => widget.video,
      'video' when _activeLocalVideo != card.id =>
          _videoPoster(card),
      'video' => _LocalVideo(
        key: _localVideoKeys.putIfAbsent(
          card.id,
          () => GlobalKey<_LocalVideoState>(),
        ),
        url: card.path.isEmpty
            ? widget.api.studyMediaUrl(widget.notebookId ?? widget.ctl.lectureId, card.id)
            : widget.api.fileUrl(card.path),
        api: widget.api,
        title: card.title,
        prepare: flush,
        posterUrl: card.source.toLowerCase().endsWith('.jpg') ? widget.api.fileUrl(card.source) : null,
        linked: () => card.sourceLectureId.isEmpty || card.originalPath.isEmpty
            ? Future.value(null) : _recordingInfo(card),
        rate: _videoRates[card.id],
        onRate: (rate) => _videoRates[card.id] = rate,
        focused: _focusedMaterial?.id == card.id,
        onReady: () { if (mounted && _focusedMaterial == card) _update(() {}); },
        initialMs: _localVideoTimes[card.id],
        onPosition: (ms) {
          _localVideoTimes[card.id] = ms;
          if (_activeLocalVideo == card.id) _publishPosition(card.sourceLectureId, ms);
        },
      ),
      'pdfdoc' when _inlinePDF => _inlinePaper(card),
      'pdfdoc' => _PDFBody(owner: this, card: card),
      'pdf' when _pdfPageCard(card) => _inlinePaper(card, root: document!.cardById(card.pdfColumn)),
      'pdf' => _flatPaper(card),
      _ => _textReadingBody(card),
    },
  );

  Widget _flatPaper(StudyCard card) => Stack(
    fit: StackFit.expand,
    children: [
      Image(
        image: ResizeImage(
          NetworkImage(widget.api.fileUrl(card.path)),
          width: 1500,
          height: 1500,
          policy: ResizeImagePolicy.fit,
        ),
        fit: BoxFit.contain,
        errorBuilder: (_, error, stack) => Center(child: Text(l10n.studyImageFailed)),
      ),
      if (card.pageAspect > 0 && _tool == StudyTool.select)
        Center(
          child: AspectRatio(
            aspectRatio: card.pageAspect,
            child: _pdfTextLayer(card, math.max(1, card.page)),
          ),
        ),
    ],
  );

  Widget _inlinePaper(StudyCard card, {StudyCard? root}) => _CanvasPdf(
    key: _pdfBodies.putIfAbsent(card.id, GlobalKey<_CanvasPdfState>.new),
    owner: this,
    card: card,
    root: root,
  );

  Widget _textReadingBody(StudyCard card, {bool sidebar = false}) {
    final canvas = !sidebar && (_focusedMaterial != card || card.markdownReader);
    if (_editingPassage == card.id) {
      return _passageEditor(card, canvas: canvas);
    }
    final markdown = card.markdownReader || (sidebar && card.textPinnedAnswer);
    Widget body = markdown
        ? Padding(
            padding: const EdgeInsets.all(18),
            child: _markdownPassage(card, card.text),
          )
        : _plainCardText(card);
    if (card.sources.any((a) => a.documentId.startsWith('desk-source/'))) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [body, _deskSourceButtons(card.sources)],
      );
    }
    return _readingScroll(card, body, canvas: canvas);
  }

  Widget _readingScroll(StudyCard card, Widget body, {required bool canvas}) {
    return ValueListenableBuilder<bool>(
      key: ObjectKey(document),
      valueListenable: _pinching,
      child: canvas && !card.collapsed && card.fitsAsideHeight
          ? _AnnotationMeasure(
              onHeight: (h) => _fitAsideHeight(card, h),
              child: body,
            )
          : body,
      builder: (_, pinching, child) => SingleChildScrollView(
        key: PageStorageKey('study-reader/${card.id}'),
        controller: canvas && card.markdownReader
            ? _markdownScroll.putIfAbsent(card.id, _MarkdownScroll.new)
            : null,
        primary: false,
        physics: pinching ? const NeverScrollableScrollPhysics() : null,
        child: child,
      ),
    );
  }

  Future<void> _playReadingReference(
    String lecture,
    int? ms, {
    int? ticket,
  }) async {
    if (!mounted || lecture.isEmpty) return;
    final focus = PlaybackFocus.instance;
    final request = ticket ?? focus.request();
    if (!focus.current(request)) return;
    final recording = widget.standalone || lecture != widget.ctl.lectureId
        ? null
        : document!.cards.where((card) => card.type == 'lecture').firstOrNull;
    if (recording != null &&
        !widget.ctl.mediaLoading &&
        widget.ctl.mediaError == null &&
        widget.ctl.source != null) {
      _returnToMaterial = _focusedMaterial;
      _openMaterialReader(recording);
      try {
        await widget.ctl.playFrom(ms ?? widget.ctl.position.value.inMilliseconds, ticket: request);
      } catch (_) {
        if (mounted) _toast(l10n.studyVideoUnavailable);
      }
      return;
    }
    if (!widget.standalone) await widget.ctl.pause();
    if (!mounted || !focus.current(request) || ModalRoute.isCurrentOf(context) != true) return;
    final buildRecording = context.read<RecordingPageBuilder>();
    final origin = document;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => Provider<CanvasRecordingPosition>.value(
          value: (id, position) {
            if (mounted && document == origin && id == lecture) {
              _publishPosition(id, position.inMilliseconds);
            }
          },
          child: buildRecording(lectureId: lecture, startMs: ms, playbackTicket: request),
        ),
      ),
    );
  }

  Future<void> _importDroppedFiles(List<DropItemFile> files, Offset at) async {
    final access = <Uint8List>[];
    try {
      if (Platform.isMacOS) {
        for (final file in files) {
          if (file.extraAppleBookmark case final bookmark?) {
            if (await DesktopDrop.instance.startAccessingSecurityScopedResource(
              bookmark: bookmark,
            )) {
              access.add(bookmark);
            }
          }
        }
      }
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        await _import(dropped: files, at: at);
      }
    } catch (e) {
      if (mounted) _toast(l10n.studyImportError('$e'));
    } finally {
      for (final bookmark in access) {
        try {
          await DesktopDrop.instance.stopAccessingSecurityScopedResource(
            bookmark: bookmark,
          );
        } on PlatformException {
          // Release the remaining grants even if a source has disappeared.
        }
      }
    }
  }

  Future<void> _seedLessonMaterials(StudyDocument d) async {
    if (_seedingMaterials) return;
    _seedingMaterials = true;
    try {
      final player = widget.ctl;
      final note = player.notes
          .where((n) => n.lectureId == player.lectureId)
          .firstOrNull;
      final cards = <StudyCard>[];
      final video = d.cards.where((c) => c.type == 'lecture').firstOrNull;
      if (video == null) return;
      final right = Offset(video.rect.right + 36, video.rect.top);
      if (note != null) {
        try {
          final card = await _noteCard(note.id);
          if (card != null) {
            card.rect = right & card.rect.size;
            cards.add(card);
          }
        } catch (_) {
          // A note may still be syncing when its catalog entry arrives.
        }
      }
      if (!mounted || document != d || d.edit != 0) return;
      try {
        final files =
            jsonList(
                  await widget.api.get(
                    '/api/lectures/${player.lectureId}/courseware',
                  ),
                )
                .whereType<Map>()
                .map((m) => CoursewareFile(m.cast<String, dynamic>()));
        final pdf = files.where((f) => f.ext == 'pdf').firstOrNull;
        if (pdf != null && mounted && document == d && d.edit == 0) {
          final result = await widget.api.importStudyCourseware(
            player.lectureId,
            pdf.path,
          );
          var position = cards.isEmpty
              ? right
              : video.rect.bottomLeft + const Offset(0, 36);
          for (final data in result['objects'] as List) {
            final card = StudyCard.fromJson(data as Map)..layer = d.activeLayer;
            card.rect = position & card.rect.size;
            cards.add(card);
            position += Offset(card.rect.width + 36, 0);
          }
        }
      } catch (_) {
        // The material shelf keeps files that cannot yet be opened on the canvas.
      }
      if (!mounted || document != d || d.edit != 0 || cards.isEmpty) return;
      d.checkpoint();
      d.cards.addAll(cards);
      _fit(animate: false);
      d.changed();
      _initialMaterialsEdit = d.edit;
    } catch (_) {
      // A missing local file must not block opening the lesson.
    } finally {
      _seedingMaterials = false;
    }
  }
}

class _DocumentReadingPosition extends StatefulWidget {
  const _DocumentReadingPosition({super.key, required this.api, required this.board,
    required this.source, required this.buildPage});
  final Api api;
  final String board, source;
  final Widget Function(Map?, ValueChanged<Map<String, dynamic>>) buildPage;

  @override
  State<_DocumentReadingPosition> createState() => _DocumentReadingPositionState();
}

class _DocumentReadingPositionState extends State<_DocumentReadingPosition> {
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
