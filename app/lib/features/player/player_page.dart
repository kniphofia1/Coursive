import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/desktop_window.dart';
import '../../core/mobile_platform.dart';

import '../../core/app_state.dart';
import '../../core/format.dart';
import '../../theme/prefs.dart';
import '../../theme/tokens.dart';
import '../../widgets/report_screen.dart';
import '../../widgets/states.dart';
import '../../widgets/coursive_markdown.dart' show openPlainLink;
import '../assistant/assistant_controller.dart';
import '../assistant/assistant_presentation.dart';
import 'lecture_player.dart';
import 'player_view.dart';
import 'recording_page_builder.dart';
import 'playback_focus.dart';
import 'side_panel.dart';
import '../library/markdown_material.dart' show MarkdownNoteFormState;
import '../library/notebooks.dart' show createBlankCanvas;
import '../study_canvas/study_canvas.dart';
import '../study_canvas/study_canvas_surface.dart';
import '../../l10n/l10n.dart';

/// The page route of each open player, so a seek can bring it back on top.
final _playerRoutes = Expando<ModalRoute<dynamic>>('playerRoute');

/// Closes the pages that cover [p]'s player (a note or practice opened from it).
void revealPlayer(PlayerHandle p) {
  final r = _playerRoutes[p];
  if (r != null && r.isActive && !r.isCurrent) {
    // popUntil bypasses PopScope. A reference can seek behind an editor,
    // but must never dismiss a route protecting unsaved work.
    r.navigator?.popUntil(
      (x) => x == r || x.popDisposition == RoutePopDisposition.doNotPop,
    );
  }
}

/// Time references in existing links are expressed in seconds.
void seekOrOpen(BuildContext context, String lectureId, int seconds) =>
    seekOrOpenMs(context, lectureId, seconds * 1000);

/// Seeks a matching player (any lecture when empty) or opens the cited lecture.
/// An explicit zero starts at the beginning even when a saved position exists.
void seekOrOpenMs(BuildContext context, String lectureId, int milliseconds) {
  final startMs = milliseconds < 0 ? 0 : milliseconds;
  final p = context.read<PlayerHub>().value;
  if (p != null && (lectureId.isEmpty || p.lectureId == lectureId)) {
    revealPlayer(p);
    if (p is LecturePlayer) {
      unawaited(p.openCitedTime(startMs));
    } else {
      p.seekTo(startMs);
    }
    return;
  }
  if (lectureId.isEmpty) {
    showToast(context, l10n.playerNoLectureAtTime, kind: ToastKind.warning);
    return;
  }
  Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute(
      builder: (_) => PlayerPage(
        lectureId: lectureId,
        startMs: startMs,
        openCitedSource: true,
      ),
    ),
  );
}

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.lectureId,
    this.startMs,
    this.canvasCardId,
    this.startInCanvas = false,
    this.openTranscript = false,
    this.openCitedSource = false,
    this.playbackTicket,
    this.onClosed,
  });
  /// Called after the final playback position has finished saving.
  final VoidCallback? onClosed;
  final String lectureId;
  final int? startMs, playbackTicket;
  final String? canvasCardId;
  final bool startInCanvas, openTranscript, openCitedSource;
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late final LecturePlayer ctl;
  VoidCallback? _reportRecordingPosition;
  final _view = GlobalKey<PlayerViewState>();
  final _focus = FocusNode(debugLabel: 'player');
  bool _fullscreen = false;
  late bool _canvasMode = widget.startInCanvas || widget.canvasCardId != null;
  bool _allowPop = false;
  late bool _seedMaterials = widget.startInCanvas;
  String? _initialCanvasCard;
  final _canvas = GlobalKey<StudyCanvasState>();
  // Keep the active tab and its draft when the panel moves below the video.
  final _panelKey = GlobalKey();
  final _noteEditor = GlobalKey<MarkdownNoteFormState>();
  bool _panel = true;
  StreamSubscription? _sub;
  late final PlayerHub _hub;
  bool _resumeShown = false;
  PlayerHandle? _previousPlayer;

  // Arrow-key hold → speed boost (Kazumi style).
  Timer? _holdTimer;
  bool _held = false;

  bool get _desktop => MobilePlatform.desktop;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _hub = context.read<PlayerHub>();
    _previousPlayer = _hub.value;
    _initialCanvasCard = widget.canvasCardId;
    ctl = LecturePlayer(
      api: app.api,
      lectureId: widget.lectureId,
      initialPositionMs: widget.startMs,
      opensInCanvas: _canvasMode,
      prefs: context.read<UiPrefs>(),
    );
    if (widget.openTranscript) ctl.panelTab.value = 'transcript';
    ctl.canvasCommand = (op) async {
      final state = _canvas.currentState;
      return state != null && await state.runAssistantCommand(op);
    };
    ctl.onOpenSource = (url) async {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final open = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(l10n.recordingOpenSource),
          content: Text(url.host),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(l10n.commonOpen),
            ),
          ],
        ),
      );
      if (open == true && mounted && ModalRoute.isCurrentOf(context) == true) {
        await openPlainLink(context, url.toString());
      }
    };
    final reportPosition = context.read<CanvasRecordingPosition?>();
    if (reportPosition != null) {
      _reportRecordingPosition = () => reportPosition(ctl.lectureId, ctl.position.value);
      ctl.position.addListener(_reportRecordingPosition!);
    }
    ctl.addListener(_onCtl);
    final ticket = widget.playbackTicket;
    ctl.load(playbackTicket: ticket).then((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      _hub.value = ctl;
      // A canvas playback ticket with a time comes from an explicit reading reference.
      if (widget.startMs != null && ctl.media?.transcriptOnly == true &&
          (widget.openCitedSource || ticket != null && PlaybackFocus.instance.current(ticket))) {
        unawaited(ctl.openCitedTime(ctl.positionMs));
      }
    });
    _sub = app.events.listen((e) {
      final d = e['data'];
      if (e['type'] == 'lecture_changed' && d is Map && d['reason'] == 'sync') {
        unawaited(ctl.reloadSyncedState());
        return;
      }
      if (d is Map && d['lecture_id'] == widget.lectureId) {
        if (e['type'] == 'lecture_changed') {
          switch (d['what']) {
            case 'timeline':
              ctl.reloadTimeline();
            case 'courseware':
              ctl.reloadCourseware();
            default:
              ctl.reloadTranscript();
              ctl.reloadCourseware();
          }
        } else if (e['type'] == 'notes_changed') {
          ctl.reloadNotes();
        }
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _playerRoutes[ctl] = ModalRoute.of(context);
    // Keep the panel visible after expanding back to desktop so an editor
    // opened in the compact layout stays reachable.
    if (MediaQuery.sizeOf(context).width < 900) _panel = true;
  }

  void _onCtl() {
    if (_resumeShown ||
        ctl.loading ||
        ctl.resumedFrom <= 0 ||
        widget.startMs != null) {
      return;
    }
    _resumeShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _view.currentState?.showResume(ctl.resumedFrom);
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    FocusManager.instance.removeListener(_checkArrowFocus);
    _holdTimer?.cancel();
    _focus.dispose();
    if (_reportRecordingPosition case final listener?) ctl.position.removeListener(listener);
    ctl.removeListener(_onCtl);
    // Route disposal locks the widget tree. Restore a previous live player
    // only after unlock, and never displace a newer one.
    final previous = _previousPlayer;
    if (previous != null && _hub.value == ctl) {
      scheduleMicrotask(() {
        if (_hub.value == ctl && _playerRoutes[previous]?.isActive == true) {
          _hub.value = previous;
        }
      });
    }
    _hub.detach(ctl);
    if (_fullscreen) _setFullscreen(false);
    final onClosed = widget.onClosed;
    unawaited(ctl.close().whenComplete(() => onClosed?.call()));
    super.dispose();
  }

  Future<void> _setFullscreen(bool v) async {
    if (v && (!await _canHidePanel() || !mounted)) return;
    if (_desktop) {
      await DesktopWindow.fullscreen(v);
    } else {
      await SystemChrome.setEnabledSystemUIMode(
        v ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
      await SystemChrome.setPreferredOrientations(
        v
            ? [
                DeviceOrientation.landscapeLeft,
                DeviceOrientation.landscapeRight,
              ]
            : [],
      );
    }
    if (mounted) setState(() => _fullscreen = v);
  }

  bool _typing() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        (ctx.widget is EditableText ||
            ctx.findAncestorStateOfType<EditableTextState>() != null);
  }

  void _checkArrowFocus() {
    if (!_focus.hasFocus || _typing() || _canvas.currentState?.readingDocument == true) {
      _releaseRightArrow();
    }
  }

  void _releaseRightArrow() {
    FocusManager.instance.removeListener(_checkArrowFocus);
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_held) ctl.endBoost();
    _held = false;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // A card nudge consumes key down. Only a press started by this player
    // may seek on release, even if the selection has changed in between.
    if (e.logicalKey == LogicalKeyboardKey.arrowRight && e is KeyUpEvent) {
      if (_holdTimer == null) return KeyEventResult.ignored;
      final seek = !_held && !_typing() && _canvas.currentState?.readingDocument != true;
      _releaseRightArrow();
      if (seek) _view.currentState?.seekBy(context.read<UiPrefs>().seekStepSec);
      return KeyEventResult.handled;
    }
    if (_typing()) return KeyEventResult.ignored;
    if (_canvasMode && (_canvas.currentState?.handleKey(e) ?? false)) {
      return KeyEventResult.handled;
    }
    if (_canvas.currentState?.readingDocument == true) return KeyEventResult.ignored;
    final prefs = context.read<UiPrefs>();
    final k = e.logicalKey;
    final v = _view.currentState;
    if (k == LogicalKeyboardKey.arrowRight) {
      if (e is KeyDownEvent) {
        _releaseRightArrow();
        FocusManager.instance.addListener(_checkArrowFocus);
        _holdTimer = Timer(const Duration(milliseconds: 350), () {
          _checkArrowFocus();
          if (_holdTimer == null) return;
          _held = true;
          ctl.startBoost();
        });
      }
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (k == LogicalKeyboardKey.space || k == LogicalKeyboardKey.keyK) {
      if (e is KeyDownEvent) ctl.togglePlayback();
    } else if (k == LogicalKeyboardKey.arrowLeft ||
        k == LogicalKeyboardKey.keyJ) {
      v?.seekBy(-prefs.seekStepSec);
    } else if (k == LogicalKeyboardKey.keyL) {
      v?.seekBy(prefs.seekStepSec);
    } else if (k == LogicalKeyboardKey.arrowUp) {
      v?.volumeBy(5);
    } else if (k == LogicalKeyboardKey.arrowDown) {
      v?.volumeBy(-5);
    } else if (k == LogicalKeyboardKey.bracketRight) {
      v?.cycleSpeed(1);
    } else if (k == LogicalKeyboardKey.bracketLeft) {
      v?.cycleSpeed(-1);
    } else if (k == LogicalKeyboardKey.keyF && e is KeyDownEvent) {
      _setFullscreen(!_fullscreen);
    } else if (k == LogicalKeyboardKey.escape && e is KeyDownEvent) {
      if (_fullscreen) {
        _setFullscreen(false);
      } else {
        return KeyEventResult.ignored;
      }
    } else if (k == LogicalKeyboardKey.keyM && e is KeyDownEvent) {
      ctl.setVolume(ctl.volume > 0 ? 0 : 100);
    } else if (k == LogicalKeyboardKey.keyC && e is KeyDownEvent) {
      prefs.update((p) => p.showSubtitles = !p.showSubtitles);
    } else if (k == LogicalKeyboardKey.keyB && e is KeyDownEvent) {
      ctl.addBookmark().then((b) {
        if (b != null) {
          v?.toast(
            l10n.playerBookmarkAdded(fmtClock(b.tMs)),
            Icons.bookmark_added_rounded,
          );
        }
      });
    } else if (k == LogicalKeyboardKey.keyP && e is KeyDownEvent &&
        !_canvasMode && !_fullscreen && MediaQuery.sizeOf(context).width >= 900) {
      unawaited(_togglePanel());
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _leave() async {
    if (_fullscreen) {
      await _setFullscreen(false);
      return;
    }
    if (!_canvasMode) {
      await Navigator.of(context).maybePop();
      return;
    }
    if (!await _flushCanvas() || !mounted) return;
    setState(() => _allowPop = true);
    Navigator.of(context).pop();
  }

  Future<bool> _flushCanvas() async {
    final ok = await _canvas.currentState?.flush(allowLocalRecovery: true) ?? true;
    if (ok || !mounted) return ok;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l10n.studyUnsaved),
        content: Text(l10n.studyUnsavedBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(l10n.studyKeepEditing),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(c);
              _canvas.currentState?.exportRecovery();
            },
            child: Text(l10n.studyExportRecovery),
          ),
        ],
      ),
    );
    return false;
  }

  Future<void> _classic() async {
    if (!await _flushCanvas() || !mounted) return;
    setState(() => _canvasMode = false);
  }

  Future<bool> _canHidePanel() async =>
      await _noteEditor.currentState?.confirmLeave() ?? true;

  Future<void> _togglePanel() async {
    if (!await _canHidePanel() || !mounted) return;
    setState(() => _panel = !_panel);
  }

  Future<void> _toCanvas() async {
    if (!await _canHidePanel() || !mounted) return;
    setState(() {
      _seedMaterials = true;
      _canvasMode = true;
    });
  }

  void _ask(String text) {
    final a = context.read<AssistantController>();
    a.send(text);
  }

  Widget _classicLayout(double width, ColorScheme cs, Widget view, Widget panel) {
    if (width >= 900) {
      return Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      Space.md,
                      Space.md,
                      _panel ? 0 : Space.md,
                      Space.md,
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(Corners.xl),
                      child: view,
                    ),
                  ),
                ),
                AnimatedSize(
                  duration: Motion.durationOf(context, Motion.short4),
                  curve: Motion.emphasized,
                  child: SizedBox(
                    width: _panel ? (width >= 1400 ? 440 : 380) : 0,
                    child: _panel
                        ? Padding(
                            padding: const EdgeInsets.all(Space.md),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(Corners.xl),
                              child: ColoredBox(
                                color: cs.surfaceContainerLow,
                                child: panel,
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
              ],
            );
    }
    return SafeArea(
      child: LayoutBuilder(builder: (context, size) => Column(
        children: [
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: size.maxHeight * .60),
            child: AspectRatio(aspectRatio: 16 / 9, child: view),
          ),
          Expanded(child: ColoredBox(color: cs.surface, child: panel)),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= 900;
    return ListenableBuilder(
      listenable: ctl,
      builder: (context, _) {
        final l = ctl.lecture;
        Widget body;
        if (ctl.loading) {
          body = ColoredBox(
            color: Colors.black,
            child: CenteredLoader(label: l10n.playerPreparing),
          );
        } else if (ctl.loadError != null || (!_canvasMode && ctl.mediaError != null)) {
          body = Scaffold(
            appBar: AppBar(),
            body: ErrorState(error: (ctl.loadError ?? ctl.mediaError)!, onRetry: ctl.load),
          );
        } else {
          PlayerView playerView({VoidCallback? closeReader}) => PlayerView(
            key: _view,
            embedded: closeReader == null && _canvasMode && !_fullscreen,
            ctl: ctl,
            fullscreen: _fullscreen,
            onFullscreen: () => _setFullscreen(!_fullscreen),
            onBack: closeReader ?? () {
              if (!_fullscreen && (_canvas.currentState?.returnFromSource() ?? false)) return;
              unawaited(_leave());
            },
            panelOpen: wide ? _panel : null,
            onTogglePanel: wide && !_fullscreen ? _togglePanel : null,
            onCanvas: _canvasMode || _fullscreen ? null : _toCanvas,
          );
          final view = playerView();
          final panel = PlayerSidePanel(
            key: _canvasMode ? null : _panelKey,
            noteEditorKey: _canvasMode ? null : _noteEditor,
            ctl: ctl,
            onAsk: _ask,
            assistant: buildAssistantView(context, AssistantPlacement.embedded),
          );
          if (_canvasMode) {
            body = StudyCanvasSurface(
              prefs: context.watch<UiPrefs>(),
              fullscreen: _fullscreen,
              child: StudyCanvas(
                key: _canvas,
                seedLessonMaterials: _seedMaterials,
                initialCardId: _initialCanvasCard,
                onInitialCardShown: () => _initialCanvasCard = null,
                pdfLibraryRoot: context.read<AppState>().daemon.libraryRoot,
                api: ctl.api,
                ctl: ctl,
                video: view,
                buildLectureReader: (close) => _classicLayout(
                  width, cs, playerView(closeReader: close), panel,
                ),
                panel: panel,
                fullscreen: _fullscreen,
                onClassic: _classic,
                onNewCanvas: () async {
                  if (!await _flushCanvas() || !context.mounted) return;
                  await createBlankCanvas(context, ctl.lecture!.courseId);
                },
                onBack: _leave,
                onAsk: (text) {
                  ctl.panelTab.value = 'assistant';
                  _ask(text);
                },
              ),
            );
          } else if (_fullscreen) {
            body = view;
          } else {
            body = _classicLayout(width, cs, view, panel);
          }
        }
        return PopScope(
          canPop: !_canvasMode || _allowPop,
          onPopInvokedWithResult: (didPop, result) {
            // In classic mode the note editor handles a blocked route pop.
            if (didPop || !_canvasMode) return;
            // System back returns from a followed citation before leaving.
            if (_canvas.currentState?.returnFromSource() ?? false) return;
            _leave();
          },
          child: ReportScreen(
            value: {
              'screen': l10n.screenPlayer,
              'lecture_id': widget.lectureId,
              if (_canvasMode) 'study_canvas': 'yes',
              if (l != null) 'lecture': '${l.date} ${l.shortTitle}',
              if (ctl.course != null) 'course': ctl.course!.title,
              if (ctl.course != null) 'course_id': ctl.course!.id,
              'has_transcript': ctl.segments.isNotEmpty ? 'yes' : 'no',
            },
            child: Focus(
              focusNode: _focus,
              autofocus: true,
              onKeyEvent: _onKey,
              child: Scaffold(
                backgroundColor: _fullscreen
                    ? Colors.black
                    : cs.surfaceContainer,
                body: body,
              ),
            ),
          ),
        );
      },
    );
  }
}
