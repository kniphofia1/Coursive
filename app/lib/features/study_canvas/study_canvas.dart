import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import '../../core/platform_drop_target.dart';
import '../../core/mobile_platform.dart';
import '../../core/stylus_contact.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:gpt_markdown/gpt_markdown.dart'
    show GptMarkdownAnimation, GptMarkdownTheme, TableOverflow, TableStyle;
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/open_path.dart' show revealPath, openStudyOriginal;

import '../../core/desktop_window.dart';

import '../../core/api.dart';
import '../courses/download_sheet.dart' show showDownloadSheet;
import '../../core/app_state.dart' show AppState;
import '../../core/android_bridge.dart';
import '../../core/clipboard_files.dart';
import '../../core/format.dart';
import '../../core/models.dart' hide Source;
import '../../core/plugins.dart';
import '../../core/plugin_navigation.dart';
import '../../core/profile.dart' show UserProfile;
import '../../core/ui_slots.dart';
import '../../theme/glass.dart';
import '../../theme/tokens.dart';
import '../../core/study_reference.dart';
import '../../widgets/coursive_markdown.dart';
import '../../widgets/loading.dart' show ExpressiveLoader;
import '../../widgets/md_reader.dart' show MdReaderController;
import '../../widgets/reading_selection_menu.dart';
import '../../widgets/user_avatar.dart' show UserAvatar;
import '../../l10n/l10n.dart';
import '../player/lecture_player.dart';
import '../player/recording_page_builder.dart';
import '../player/player_view.dart';
import '../player/playback_focus.dart';
import '../../theme/prefs.dart';
import '../../core/reference_navigation.dart';
import '../library/markdown_focus_reader.dart' show MarkdownFocusReader;
import '../plugins/canvas_fallback.dart';
import '../plugins/plugin_actions.dart' show PluginViewPatch;
import '../plugins/plugin_contributions.dart' show PluginViewPatchScope, PluginRenderFallback;
import '../player/pdf_dock.dart';
import '../settings/models_page.dart' show AssistantModelButton, showModelPicker;
import '../assistant/assistant_aurora.dart'
    show AssistantLiveText, AuroraEdge;
import '../assistant/assistant_controller.dart';
import '../assistant/bot_avatar.dart'
    show BotAvatar, BotMood, kBotMoodLabels, kDefaultBotShape;
import '../assistant/bot_page.dart' show BotPage;

import 'package:path/path.dart' as file_path;

import '../player/video_card_hold.dart';
import '../practice/quiz_models.dart';
import '../practice/quiz.dart';
import '../library/canvas_folder_browser.dart';
import 'study_viewport_culling.dart';
import 'study_canvas_papers.dart';
import 'study_image_reader.dart';
import 'study_paper_reader.dart';
import 'pdf_selection.dart';
import '../plugins/selection_context.dart';
import '../player/recording_navigation.dart';
import 'study_document.dart';
import 'handout_lecture_links.dart';
import '../../core/markdown_time.dart';
import '../../widgets/timestamp_links.dart';
import 'canvas_pointer_contacts.dart';
import 'canvas_snap.dart';
import 'canvas_toolbar_layout.dart';
import 'canvas_ink_gesture.dart';
import 'canvas_ink_pictures.dart';
import 'canvas_selection_transform.dart';
import 'canvas_camera_motion.dart';
import 'study_recovery_draft.dart';
import 'study_query.dart';
import 'study_visual.dart';
import 'study_attachment.dart';
import 'study_pdf_column.dart';
import 'study_shape.dart';
import 'outline_document.dart';
import 'markdown_passage_locator.dart';
import 'reading_glow.dart';
import 'study_selection_geometry.dart';
import 'study_transform.dart';
import 'transient_transform_layer.dart';
import 'study_input_router.dart';

import 'package:val_latex_flutter/val_latex_flutter.dart' hide Segment;

part 'study_clip_transcript.dart';
part 'study_link_import.dart';
part 'study_paper_focus.dart';
part 'study_pdf_selection.dart';
part 'study_document_parse.dart';
part 'study_assistant.dart';
part 'study_import.dart';
part 'study_audio.dart';
part 'study_export.dart';
part 'study_desk.dart';
part 'study_desk_rich.dart';
part 'study_canvas_storage.dart';
part 'study_canvas_camera.dart';
part 'study_canvas_input.dart';
part 'study_canvas_editing.dart';
part 'study_canvas_scene.dart';
part 'study_canvas_cards.dart';
part 'study_canvas_local_video.dart';
part 'study_canvas_paint.dart';
part 'study_agent_ui.dart';
part 'study_connection_tools.dart';
part 'study_snapshot_capture.dart';
part 'study_source_navigation.dart';
part 'study_handout_time.dart';
part 'study_canvas_conversations.dart';
part 'study_drawer.dart';
part 'study_drawer_view.dart';
part 'study_drawer_workspace.dart';
part 'study_drawer_actions.dart';
part 'study_conversation_card.dart';
part 'study_conversation_sources.dart';
part 'study_conversation_widgets.dart';
part 'study_shelf_ui.dart';
part 'study_brush_ui.dart';
part 'study_interaction.dart';
part 'study_selection_overlay.dart';
part 'study_interaction_widgets.dart';
part 'study_markdown_reader.dart';
part 'study_material_reader.dart';
part 'study_conversation_ui.dart';
part 'study_pdf_ui.dart';
part 'study_toolbar_ui.dart';
part 'study_edge_dock.dart';
part 'study_theme.dart';
part 'study_pen_palette.dart';
part 'study_shape_interaction.dart';
part 'study_stylus.dart';
part 'study_selection_tools.dart';
part 'study_card_actions.dart';
part 'study_card_fork.dart';
part 'study_card_memory.dart';
part 'study_viewport.dart';
part 'study_transforms.dart';
part 'study_evidence.dart';
part 'study_plugin_ui.dart';

const studyZoomInset = Space.md;
const studyZoomWidth = 172.0;

enum StudyTool { pan, select, pen, highlighter, eraser, region }

enum _RecoveryBaseRead { reopenedDraft, rejectedSave }

const double _cardHeaderHeight = 36;
const double _asideCollapsedHeight = 40;
const double _passageActionWidth = 40;
const double _asideOpeningHeight = 160;
const double _asideMinHeight = 120;
const double _asideMaxHeight = 440;

class StudyCanvas extends StatefulWidget {
  const StudyCanvas({
    super.key,
    required this.api,
    required LecturePlayer ctl,
    required this.video,
    required this.panel,
    required this.onClassic,
    this.buildLectureReader,
    this.pdfLibraryRoot,
    this.openCanvasPDF = DockPDF.open,
    this.readClipboardFiles = readMacClipboardFiles,
    this.readClipboardImage = readClipboardBitmap,
    required this.onAsk,
    required this.onBack,
    this.fullscreen = false,
    this.initialCardId,
    this.onInitialCardShown,
    this.onNewCanvas,
    this.seedLessonMaterials = false,
  }) : _player = ctl,
       notebookId = null,
       title = null,
       initialFiles = const [];

  const StudyCanvas.notebook({
    super.key,
    required this.api,
    required String id,
    required String name,
    this.initialCardId,
    this.initialFiles = const [],
    this.pdfLibraryRoot,
    this.openCanvasPDF = DockPDF.open,
    this.readClipboardFiles = readMacClipboardFiles,
    this.readClipboardImage = readClipboardBitmap,
    this.onNewCanvas,
    required this.onBack,
  }) : notebookId = id,
       title = name,
       _player = null,
       video = const SizedBox.shrink(),
       panel = const SizedBox.shrink(),
       onAsk = null,
       onClassic = null,
       buildLectureReader = null,
       fullscreen = false,
       onInitialCardShown = null,
       seedLessonMaterials = false;
  final String? notebookId, title;
  bool get standalone => notebookId != null;
  String get workspaceId => notebookId ?? ctl.lectureId;
  String get apiWorkspace =>
      standalone ? 'notebook:$notebookId' : ctl.lectureId;
  Map<String, String> get agentWorkspace =>
      standalone ? {'notebook_id': notebookId!} : {'lecture_id': ctl.lectureId};
  int get playheadMs => _player?.position.value.inMilliseconds ?? 0;
  String get draftKey => standalone
      ? 'notebook-draft-$notebookId'
      : 'study-draft-${ctl.lectureId}';
  String get canvasPath => standalone
      ? api.notebookCanvasPath(notebookId!)
      : api.lectureCanvasPath(ctl.lectureId);
  Future<dynamic> load() => standalone
      ? api.get('$canvasPath/document')
      : api.studyCanvas(ctl.lectureId);
  Future<dynamic> save(Map<String, dynamic> document) => standalone
      ? api.put('$canvasPath/document', document)
      : api.saveStudyCanvas(ctl.lectureId, document);
  final Api api;
  final LecturePlayer? _player;
  LecturePlayer get ctl => _player!;
  final Widget video, panel;
  final Widget Function(VoidCallback close)? buildLectureReader;
  final VoidCallback? onClassic, onNewCanvas;
  final bool seedLessonMaterials;
  final String? pdfLibraryRoot;
  final Future<List<String>> Function() readClipboardFiles;
  final Future<Uint8List?> Function() readClipboardImage;
  final Future<DockPDF> Function(String, String) openCanvasPDF;
  final VoidCallback onBack;
  final ValueChanged<String>? onAsk;
  final bool fullscreen;
  final String? initialCardId;

  /// Files dropped on the home screen to start this canvas with.
  final List<XFile> initialFiles;
  final VoidCallback? onInitialCardShown;
  @override
  State<StudyCanvas> createState() => StudyCanvasState();
}

class StudyCanvasState extends State<StudyCanvas>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  late final _storage = _CanvasPersistence(widget.draftKey, widget.api);
  bool get _remotePending => _storage.remotePending;
  Object? get _saveError => _storage.saveError;
  late final _contacts = CanvasGestureArbiter(editing: () => _textCard != null);
  final _inkGesture = CanvasInkGesture();
  final _transform = CanvasSelectionTransform();
  late final _motion = CameraController(this, _publishCamera);

  Size get _viewport => _motion.viewport;
  ValueNotifier<int> get _camera => _motion.revision;
  AnimationController get _fly => _motion.fly;
  StudyTransformSession? get _transformSession => _transform.transformSession;

  final _pendingDrawerPastes = <String>{};
  String? _drawerCanvasId;
  var _currentDrawerKey = GlobalKey<_CanvasDrawerState>();
  GlobalKey<_CanvasDrawerState> get _drawerKey {
    if (_drawerCanvasId != _canvasId) {
      _drawerCanvasId = _canvasId;
      _currentDrawerKey = GlobalKey<_CanvasDrawerState>();
    }
    return _currentDrawerKey;
  }
  List<Map> _deskDrafts = [];
  // Cards a desk assistant is reading, with who reads them.
  final _deskReading = <String, String>{};
  final _deskReadTimers = <String, Timer>{};
  String? _deskRun, _deskPreview;
  String? _deskRetry;
  Timer? _deskPoll;
  bool _deskBusy = false, _deskChecking = false;
  String? _changingDraft;
  final _undoneFolderReceipts = <String>{};
  final _deskBaselines = <String, String>{};
  int _deskListGeneration = 0;
  StudyCard? _focusedMaterial;
  String? _readerAsideId, _positionedReaderAside;
  bool? _readerWideLayout;
  bool _readerFollowingPassage = false;
  final _focusedMarkdown = MdReaderController();
  final _readerEvidence = ValueNotifier<Map?>(null);
  bool get readingDocument =>
      _focusedMaterial != null && _focusedMaterial?.type != 'lecture';
  StudyCard? _returnToMaterial;
  final _documentReaders = <String, GlobalKey>{};
  Object? _frameRequest;
  final _materialReaders = <String, GlobalKey>{};
  var _seedingMaterials = false;
  int? _initialMaterialsEdit;

  /// Theme-derived chrome colours for the whole workspace.
  StudyChrome get chrome => StudyChrome.of(context);

  /// Dark paper: ink and paper are toned for the dark scheme.
  bool get _dark => Theme.of(context).brightness == Brightness.dark;
  StudyDocument? document;
  StudyDocument? _markdownMarksDocument;
  int _markdownMarksEdit = -1;
  Map<String, Map<int?, List<_MarkdownMark>>> _markdownMarks = {};

  /// Enabled plugins and whether one offers a canvas tool, read in [build].
  Set<String> _enabledPlugins = const {};
  bool _hasCanvasTools = false;
  StudyTool _tool = StudyTool.select;
  int _color = 0xff25344a;
  double _penWidth = 3;
  final _normalWidths = <double>[1, 3, 6];
  final _highlightWidths = <double>[12, 22, 32];
  List<double> get _widthSlots =>
      _brush.family == 'highlighter' ? _highlightWidths : _normalWidths;
  StudyBrush _brush = const StudyBrush();
  double _eraserSize = 18;
  int _presetIndex = 0;
  List<StudyPenPreset> _presets = StudyPenPreset.defaults();
  String _eraserMode = 'partial', _paperStyle = 'ruled';
  int _paperColor = 0xffffffff;
  StudyDockPlacement _penPlacement = const StudyDockPlacement(
    StudyDockEdge.bottom,
  );
  StudyDockPlacement _aiPlacement = const StudyDockPlacement(
    StudyDockEdge.right,
    .34,
  );
  StudyCard? _textCard;
  final _textInput = TextEditingController();
  final _textFocus = FocusNode();
  String _textBase = '';
  int _textOpenRequest = 0;
  bool _newText = false, _textSaving = false;
  String? _editingPassage, _passageEditCheckpoint;
  bool _dockSmall = false;
  final _penItemKeys = <int, GlobalKey>{};
  final _eraserKey = GlobalKey();
  final _eraserLasso = <Offset>[], _lasso = <Offset>[];
  final _cursor = ValueNotifier(0);

  final _selectionMenuKey = GlobalKey();
  final _cardActionsKey = GlobalKey();
  final _overviewActionsKey = GlobalKey();
  Rect? _selectionBounds;
  Offset? _eraserCursor;
  double _cursorRadius = 18, _pressureThreshold = .8;
  bool _pressureEraser = true;
  bool get _temporaryEraser => _erasing && _tool != StudyTool.eraser;
  bool _draggingSnapshot = false;
  bool _selectionReady = false;
  bool get _selectionDragging => _transform.selectionHandle != null ||
      (_selectionReady && _contacts.role == CanvasGesture.objectDragging);
  bool _selectionToolbarDocked = false, _selectionMeasurePending = false;
  List<Rect> _selectionObstacles = [];
  bool _groupTransform = false, _cropOnly = false;
  bool get _groupSelected =>
      _selectionReady &&
      !_cropOnly &&
      _selectionBounds != null &&
      (_selection.length > 1 || _detail.strokeIds.isNotEmpty);
  bool _insideGroup(Offset point) =>
      _groupSelected &&
      _selectionBounds!.contains(point) &&
      (_groupTransform ||
          _selectionPolygon.isEmpty ||
          (Path()..addPolygon(_selectionPolygon, true)).contains(point));
  bool _lassoRectangle = false, _captureLasso = false;
  final _selectionKinds = StudySelectionKind.values.toSet();
  bool _selectionBusy = false;
  List<StudyAnchor>? _linkStart;
  Rect? _linkStartBounds;
  Timer? _shapeTimer;
  final _links = ConnectionGesture();
  String? _editingConnectionId;
  _EdgePanel? _edgePanel;
  final _inputSurface = GlobalKey();
  bool _keyboardFramePending = false;
  StreamSubscription? _stylusEvents;
  Timer? _predictionExpiry;
  bool _predictionEnabled = true, _penButtons = true;
  List<InkPoint> _predicted = [];
  int _acceptedPredictions = 0;
  int? _lastRealStylusTime;
  Offset _lastRealStylusPosition = Offset.zero;
  Offset? _shapeHoldOrigin, _shapeHandle;
  StudyShape? _shape;
  List<InkPoint>? _shapePreview;

  final _draftBarKey = GlobalKey();
  final _topBarKey = GlobalKey();
  final _moduleKey = GlobalKey(), _toolbarKey = GlobalKey();
  final _conversationKeys = <String, GlobalKey<_ConversationBodyState>>{};
  final _initialConversations = <String, Map>{};
  String? _activeConversation;

  /// Conversations mounted this session; a hidden one keeps its run going.

  /// Last known turn count and question per conversation, for thread nodes.
  final _threadSummary = <String, Map>{};
  final _threadTick = ValueNotifier(0);
  bool get _inlinePDF =>
      widget.pdfLibraryRoot != null &&
      (Platform.isMacOS ||
          Platform.isWindows ||
          MobilePlatform.mobile ||
          widget.openCanvasPDF != DockPDF.open);
  final _pdfBodies = <String, GlobalKey<_CanvasPdfState>>{};
  final _papers = StudyCanvasPapers();
  final _visibility = StudyViewportCulling();
  bool _pdfPageCard(StudyCard c) =>
      c.type == 'pdf' &&
      _inlinePDF &&
      c.pdfColumn.isNotEmpty &&
      document!.cardById(c.pdfColumn)?.type == 'pdfdoc';
  final _cardHeaderActions = <String, GlobalKey>{};

  /// True while a stroke, pan or drag is under way; the stage steps back.
  final _sourceNavigations = <String, Future<void>>{};
  final _markdownScroll = <String, _MarkdownScroll>{};
  final _messageScroll = <String?, ScrollController>{};
  bool _snapshotting = false, _snapshotPreparing = false;
  final _snapshotFrames = <String, Uint8List>{};
  List<Offset> _selectionPolygon = [];

  /// The screenshot previewed in the quick composer once 「看图」 is on.

  /// Views left by following citations, newest last; see [_goBack].
  final _bookmarks = <_ViewMark>[];

  /// The citation under the pointer or keyboard focus, or the one just followed.
  final _passageRevisions = Expando<PassageRevision>();
  Map? _locatedEvidence;
  final _evidenceFocus = ValueNotifier<Map?>(null);
  late final _evidenceSweep = AnimationController(
    vsync: this,
    duration: Motion.medium2,
  );
  late final _evidenceLanding = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  );

  /// The open 课次素材 tab, or null when the shelf is away.
  _ShelfTab? _shelfTab, _shelfShown;
  final _shelfKey = GlobalKey();

  /// Where a dragged shelf item would land, in canvas pixels.
  final _dropHint = ValueNotifier<Rect?>(null);
  String _status = l10n.studyOpening;
  bool _importing = false, _disposed = false;
  AudioRecorder? _microphone;
  String? _recordingCard;
  bool _recordingTransition = false;
  DateTime? _recordingStarted;
  final _importProgress = <String, ValueNotifier<double?>>{};
  Timer? _viewportTimer;
  final _scene = ValueNotifier(0), _live = ValueNotifier(0);
  final _selection = <String>{};
  final _detail = StudySelection();
  final _capture = GlobalKey();
  final _dockKey = GlobalKey(), _zoomKey = GlobalKey();

  String? _activeLocalVideo;
  final _videoRates = <String, double>{};
  final _localVideoKeys = <String, GlobalKey<_LocalVideoState>>{};
  final _recordings = <(String, String), Future<LinkedRecording?>>{};
  final _hasLecturePosition = ValueNotifier(false);
  final _lecturePosition = ValueNotifier<LecturePosition?>(null);
  final _receiptLectures = <String, String>{};
  final _receiptReads = <String, Future<void>>{};
  HandoutLectureLinks? _handoutLinks;
  StudyDocument? _linkDocument;
  int? _linkEdit;
  final _localVideoTimes = <String, int>{};
  Rect? _regionSelection, _sourceHighlight;
  void _update(VoidCallback action) => setState(action);
  ValueNotifier<bool> get _pinching => _contacts.pinching;
  bool get _pdfPinching => _pinching.value;

  void _releaseOverviewReaders() {
    if (!_pdfPinching &&
        _visibility.overview &&
        _pdfBodies.values.any((key) => key.currentState != null)) {
      _visibility.revision.value++;
    }
  }

  Rect? _marquee;
  final int _cardTextEpoch = 0;
  bool get _erasing => _contacts.role == CanvasGesture.inkErasing;
  int? get _drawingPointer => _contacts.drawingPointer;

  @override
  void initState() {
    super.initState();
    _pinching.addListener(_releaseOverviewReaders);
    WidgetsBinding.instance.addObserver(this);
    widget._player?.position.addListener(_lessonPosition);
    if (widget._player?.playing == true || widget.playheadMs > 0) _lessonPosition();
    FocusManager.instance.addEarlyKeyEventHandler(_earlyCanvasKey);
    _load();
    unawaited(_restoreDesk());
    _storage.syncCheck = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(_touchExternalDesk());
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle == AppLifecycleState.paused ||
          lifecycle == AppLifecycleState.hidden ||
          lifecycle == AppLifecycleState.detached ||
          !mounted ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      unawaited(_refreshFromSync());
    });
    _storage.syncSubscription = widget.api.sse('/api/events').listen((e) {
      final data = e['data'] as Map?;
      if (e['type'] == 'desk_folder_receipt' && data?['canvas_id'] == (widget.standalone ? 'nb:${widget.workspaceId}' : 'lec:${widget.workspaceId}')) {
        _folderReceipt(data!);
      }
      if (data?['kind'] == _deskKind && data?['id'] == widget.workspaceId) {
        if (e['type'] == 'desk_changed') unawaited(_deskChanged(data!));
        if (e['type'] == 'desk_reading') _deskRead(data!);
        if (e['type'] == 'desk_locate' &&
            data?['anchor'] is Map &&
            !_editingCanvas) {
          unawaited(_focusSource(StudyAnchor.fromJson(data!['anchor'] as Map)));
        }
      }
      if (e['type'] == 'notes_changed' && !widget.standalone) {
        if (data?['card_id'] != null &&
            data?['lecture_id'] == widget.ctl.lectureId) {
          unawaited(_refreshFromSync());
        }
        final d = document;
        if (data?['id'] is String && d != null) {
          unawaited(_refreshLinkedNotes(d, noteId: data!['id'] as String));
        }
      }
      if (e['type'] == 'sync_done' && (data?['downloaded'] as num? ?? 0) > 0) {
        unawaited(_refreshFromSync(refreshNotes: true));
      }
    }, onError: (_) {});
    unawaited(_titlebar(true));
    unawaited(_startStylus());
    _loadBrushSettings();
    _loadLayout();
  }

  Future<void> _titlebar(bool canvas) async {
    try {
      await DesktopWindow.canvasTitleBar(canvas);
      if (canvas && !mounted) {
        await DesktopWindow.canvasTitleBar(false);
      }
    } on PlatformException catch (_) {
      // Window chrome is optional; canvas navigation remains in the toolbar.
    } on MissingPluginException catch (_) {}
  }

  @override
  void didChangeMetrics() => _revealKeyboardComposer();

  void _revealKeyboardComposer() {
    if (!mounted || document == null || _keyboardFramePending) return;
    final view = View.of(context);
    if (view.viewInsets.bottom == 0 && document!.keyboardLift == 0) return;
    _keyboardFramePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _keyboardFramePending = false;
      if (!mounted || document == null) return;
      final doc = document!;
      final stage = FocusManager.instance.primaryFocus?.context
          ?.findAncestorStateOfType<_ConversationCardViewState>();
      final inset = view.viewInsets.bottom;
      var lift = 0.0;
      if (inset > 0 &&
          stage?.owner == this &&
          stage?.widget.thread?.canvasAside == true &&
          _focusedMaterial == null &&
          !widget.fullscreen) {
        Rect? bounds(GlobalKey key) {
          final box = key.currentContext?.findRenderObject();
          return box is RenderBox && box.attached && box.hasSize
              ? MatrixUtils.transformRect(
                  box.getTransformTo(null),
                  Offset.zero & box.size,
                )
              : null;
        }

        final input = bounds(stage!._composer);
        final surface = bounds(_inputSurface);
        if (input != null && surface != null) {
          var bottom = math.min(
            surface.bottom,
            (view.physicalSize.height - inset) / view.devicePixelRatio,
          );
          final dock = bounds(_dockKey);
          if (_penPlacement.edge == StudyDockEdge.bottom &&
              dock != null &&
              dock.left < input.right &&
              input.left < dock.right) {
            bottom = math.min(bottom, dock.top);
          }
          lift = math.max(
            0.0,
            doc.keyboardLift + input.bottom + Space.sm - bottom,
          );
        }
      }
      if ((lift - doc.keyboardLift).abs() < .5) return;
      doc.keyboardLift = lift;
      _motion.queueFrame();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Future<ui.AppExitResponse> didRequestAppExit() async {
    // A cancelable exit can wait for the same save barrier as navigation.
    // Forced disposal only has time to enqueue a detached local checkpoint.
    try {
      final saved = await flush(allowLocalRecovery: true);
      if (saved) return ui.AppExitResponse.exit;
    } catch (error) {
      _showSaveError(error);
    }
    return ui.AppExitResponse.cancel;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _drawerKey.currentState?._persistDraft();
    if (state == AppLifecycleState.resumed) {
      if (_hasUnsavedEdits &&
          !_storage.remotePending &&
          _storage.saving == null) {
        _saveWhenIdle();
      } else {
        unawaited(_refreshFromSync());
      }
    }
    if (state == AppLifecycleState.paused && _recordingCard != null) {
      unawaited(_finishRecording());
    }
    if (state != AppLifecycleState.resumed) {
      _focusedMarkdown.saveVisiblePosition();
      _cancelInteraction();
      if (_hasUnsavedEdits) unawaited(_checkpointRecoveryDraft(document!));
    } else {
      unawaited(_configureStylus());
    }
  }

  /// Whether everything shown is saved on the daemon, with nothing kept only
  /// in a local recovery draft.
  bool get settled =>
      document != null &&
      _storage.loadError == null &&
      !_hasUnsavedEdits &&
      !_storage.remotePending;

  bool get _hasUnsavedEdits =>
      document != null &&
      document!.edit != _storage.savedEdit &&
      document!.edit != _initialMaterialsEdit;

  bool get _editingCanvas =>
      _textCard != null ||
      _transformSession != null ||
      _importing ||
      _selectionBusy ||
      (document != null && document!.edit != _storage.savedEdit) ||
      _storage.saving != null ||
      _drawingPointer != null ||
      _erasing ||
      _transform.rotatePivot != null ||
      _pdfPinching;

  bool get _wholeCardSelected =>
      _selection.isNotEmpty && _detail.objectId == null;

  late final String _externalView = List.generate(
    16,
    (_) => _viewRandom.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final _viewRandom = math.Random.secure();
  bool _externalAttached = false, _externalRefreshing = false;

  bool _visitRecorded = false;
  bool _initialFilesImported = false;

  /// The system back action first returns from a followed citation.
  bool returnFromSource() {
    if (_focusedMaterial != null && !widget.fullscreen) {
      if (_readerAsideId != null && _focusedMaterial!.markdownReader) {
        _update(_dismissReaderAside);
      } else {
        _closeMaterialReader();
      }
      return true;
    }
    return document != null && _goBack();
  }

  // macOS text-selection shortcuts can consume Paste before the player Focus
  // receives it. Route only the active canvas gesture before normal dispatch.
  KeyEventResult _earlyCanvasKey(KeyEvent event) {
    if (event is! KeyDownEvent ||
        !mounted ||
        document == null ||
        widget.fullscreen ||
        _focusedMaterial != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _contacts.active) {
      _cancelInteraction();
      return KeyEventResult.handled;
    }
    if (Platform.isIOS || event.logicalKey != LogicalKeyboardKey.keyV ||
        !_commandOnly()) {
      return KeyEventResult.ignored;
    }
    final contextWithFocus = FocusManager.instance.primaryFocus?.context;
    final field = contextWithFocus?.widget is EditableText
        ? contextWithFocus!.widget as EditableText
        : contextWithFocus?.findAncestorWidgetOfExactType<EditableText>();
    if (field != null && !field.readOnly) return KeyEventResult.ignored;
    unawaited(_import(fromClipboard: true));
    return KeyEventResult.handled;
  }

  bool _commandOnly() {
    // Remote keyboards and accessibility input can report Command without a
    // left/right flag on macOS. The native raw event preserves that flag.
    final pressed = LogicalKeyboardKey.collapseSynonyms({
      ...HardwareKeyboard.instance.logicalKeysPressed,
      // ignore: deprecated_member_use
      ...RawKeyboard.instance.keysPressed,
    });
    final modifier = Platform.isMacOS
        ? LogicalKeyboardKey.meta
        : LogicalKeyboardKey.control;
    return pressed.contains(modifier) &&
        !pressed.contains(LogicalKeyboardKey.shift) &&
        !pressed.contains(
          Platform.isMacOS
              ? LogicalKeyboardKey.control
              : LogicalKeyboardKey.meta,
        ) &&
        !pressed.contains(LogicalKeyboardKey.alt);
  }

  bool handleKey(KeyEvent e) {
    if (document == null || (e is! KeyDownEvent && e is! KeyRepeatEvent)) return false;
    if (e.logicalKey == LogicalKeyboardKey.escape &&
        _contacts.active) {
      _cancelInteraction();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape &&
        _editingConnectionId != null) {
      _dismissConnection();
      return true;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape &&
        _drawerKey.currentState?.expanded == true) {
      _drawerKey.currentState?.dismiss();
      return true;
    }
    // Typing in the composer or a card must not switch tools.
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus != null &&
        (focus.widget is EditableText ||
            focus.findAncestorWidgetOfExactType<EditableText>() != null)) {
      return false;
    }
    final k = e.logicalKey;
    final keys = HardwareKeyboard.instance;
    if (_focusedMaterial != null) {
      if (widget.fullscreen) return false;
      if (k != LogicalKeyboardKey.escape) return false;
      return returnFromSource();
    }
    // Esc steps back one level: composer, selection, then a followed citation.
    if (k == LogicalKeyboardKey.escape) {
      if (_selectionReady || _selection.isNotEmpty) {
        _clearSelection();
        return true;
      }
      return _goBack();
    }
    if (_contacts.active) return false;
    if (!keys.isAltPressed && _keyboardTransform(k, keys)) return true;
    if (e is KeyRepeatEvent) return false;
    if ((keys.isAltPressed && k == LogicalKeyboardKey.arrowLeft) ||
        (keys.isMetaPressed && k == LogicalKeyboardKey.bracketLeft)) {
      return _goBack();
    }
    if ((k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter) &&
        _tool == StudyTool.region &&
        _selectionReady) {
      unawaited(_ask());
      return true;
    }
    if ((keys.isMetaPressed || keys.isControlPressed) &&
        k == LogicalKeyboardKey.keyZ) {
      keys.isShiftPressed ? document!.redo() : document!.undo();
      return true;
    }
    if (keys.isMetaPressed || keys.isControlPressed || keys.isAltPressed) {
      return false;
    }
    final tool = {
      LogicalKeyboardKey.keyV: StudyTool.select,
      LogicalKeyboardKey.keyH: StudyTool.pan,
      LogicalKeyboardKey.keyD: StudyTool.pen,
      LogicalKeyboardKey.keyE: StudyTool.eraser,
    }[k];
    if (tool != null) {
      _chooseTool(tool);
      return true;
    }
    return false;
  }

  @override
  void didUpdateWidget(StudyCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._player != widget._player || oldWidget.notebookId != widget.notebookId) {
      oldWidget._player?.position.removeListener(_lessonPosition);
      widget._player?.position.addListener(_lessonPosition);
      _lecturePosition.value = null;
      _hasLecturePosition.value = false;
      _handoutLinks = null;
      _receiptLectures.clear();
      _receiptReads.clear();
      if (widget._player?.playing == true || widget.playheadMs > 0) _lessonPosition();
    }
  }

  @override
  void dispose() {
    unawaited(widget.api.flushSync());
    widget._player?.position.removeListener(_lessonPosition);
    _lecturePosition.dispose();
    _hasLecturePosition.dispose();
    final recorder = _microphone;
    _microphone = null;
    if (recorder != null) unawaited(_closeMicrophone(recorder));
    unawaited(_titlebar(false));
    FocusManager.instance.removeEarlyKeyEventHandler(_earlyCanvasKey);
    WidgetsBinding.instance.removeObserver(this);
    if (_externalAttached) {
      unawaited(
        widget.api
            .post('$_deskPath/focus/$_externalView/close', _externalViewport)
            .then<void>((_) {}, onError: (_) {}),
      );
    }
    _deskPoll?.cancel();
    _storage.syncCheck?.cancel();
    if (_viewportTimer?.isActive ?? false) _saveViewport();
    for (final timer in _deskReadTimers.values) {
      timer.cancel();
    }
    document?.finishErase(cancel: true);
    _disposed = true;
    _storage.cancelSave();
    if (_hasUnsavedEdits) {
      unawaited(_checkpointRecoveryDraft(document!));
    }
    _storage.syncSubscription?.cancel();
    _shapeTimer?.cancel();
    _predictionExpiry?.cancel();
    unawaited(_stylusEvents?.cancel());
    _transform.dispose();
    _pinching.removeListener(_releaseOverviewReaders);
    _visibility.dispose();
    _motion.dispose();
    _contacts.dispose();
    _cursor.dispose();
    _threadTick.dispose();
    _textInput.dispose();
    _textFocus.dispose();
    for (final c in _markdownScroll.values) { c.dispose(); }
    _evidenceFocus.dispose();
    _readerEvidence.dispose();
    _focusedMarkdown.dispose();
    _evidenceSweep.dispose();
    _evidenceLanding.dispose();
    _links.dispose();
    _dropHint.dispose();
    unawaited(_papers.close());
    document?.removeListener(_changed);
    document?.dispose();
    _inkGesture.dispose();
    _scene.dispose();
    _live.dispose();
    super.dispose();
  }

  // Pointer samples can arrive several times before the display paints.
  // Keep the world transform current for hit testing, publish once per vsync.
  @visibleForTesting
  Listenable get cameraUpdates => _camera;

  void _toast(String s) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(s), duration: const Duration(seconds: 2)),
        );
    }
  }

  Future<bool> flush({
    bool commitEditor = true,
    bool allowLocalRecovery = false,
  }) async {
    final drawer = _drawerKey.currentState;
    if (drawer != null) {
      drawer._persistDraft();
      await drawer._writes[drawer.session];
    }
    return _flushCanvas(commitEditor:commitEditor,allowLocalRecovery:allowLocalRecovery);
  }

  Future<void> exportRecovery() => _exportRecovery();

  @override
  Widget build(BuildContext context) {
    final workspace = PluginViewPatchScope(onPatch: _pluginPatch, child: _buildWorkspace(context));
    if (!widget.standalone) return workspace;
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) => handleKey(event) ? KeyEventResult.handled : KeyEventResult.ignored,
      child: workspace,
    );
  }
}
