import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide DrawerController;
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../../../core/api.dart';
import '../../../core/chat_core.dart';
import '../../../core/markdown_time.dart';
import '../../../core/models.dart' hide Source;
import '../../../core/platform_drop_target.dart';
import '../../../core/study_reference.dart';
import '../../../theme/prefs.dart';
import '../../../widgets/md_reader.dart';
import '../../../widgets/states.dart';
import '../../../widgets/timestamp_links.dart';
import '../../../widgets/ui_fabric/fabric_parser.dart';
import '../../chat/chat_canvas_actions.dart';
import '../../chat/chat_turn_actions.dart';
import '../../player/lecture_player.dart';
import '../../player/pdf_dock.dart';
import '../../plugins/plugin_actions.dart';
import '../camera/canvas_camera_motion.dart';
import '../camera/canvas_snap.dart';
import '../ink/canvas_ink_gesture.dart';
import '../ink/study_ink_alignment.dart';
import '../ink/study_viewport_culling.dart';
import '../model/study_context.dart';
import '../model/study_document.dart';
import '../model/study_document_index.dart';
import '../model/study_history.dart' show HistorySnapshot, PatchUndo;
import '../model/study_shape.dart';
import '../model/study_transform.dart';
import '../readers/material_shelf.dart';
import '../readers/study_canvas_local_video.dart';
import 'canvas_config.dart';
import 'canvas_pointer_contacts.dart';
import 'canvas_toolbar_layout.dart';

abstract interface class CanvasScope {
  CanvasMount get mount;
  StudyCanvasConfig get widget;
  BuildContext get context;
  bool get mounted;
  StudyChrome get chrome;
  DocumentModel? get document;
  void update(VoidCallback action);
  void toast(String message, {ToastKind kind = ToastKind.info});
  ChatCanvasActions get chatActions;
  DocumentRepositoryBase get repository;
  ViewportBase get viewport;
  InkInputBase get input;
  EditingBase get edits;
  SceneBase get scene;
  DrawingToolsBase get tools;
  MaterialReaderBase get reader;
  DrawerBase get drawer;
  MediaBase get media;
  CanvasChromeBase get bars;
  ImportExportBase get transfer;
  DeskBase get desk;
  EvidenceBase get evidence;
}

abstract class CanvasComponent {
  CanvasComponent(this.canvasScope);
  final CanvasScope canvasScope;
  DocumentModel? get document => canvasScope.document;
  StudyCanvasConfig get widget => canvasScope.widget;
  BuildContext get context => canvasScope.context;
  StudyChrome get chrome => canvasScope.chrome;
  bool get mounted => canvasScope.mounted;
  void update(VoidCallback action) => canvasScope.update(action);
  void toast(String message, {ToastKind kind = ToastKind.info}) => canvasScope.toast(message, kind: kind);
}

abstract class CanvasPdfBase<W extends StatefulWidget> extends State<W> {
  StudyCard get card;
  StudyCard? get root;
  Future<DockPDF> get opening;
  GlobalKey<PDFDockState> get reader;
  Future<bool> flush();
}

abstract class DocumentRepositoryBase extends CanvasComponent {
  DocumentRepositoryBase(super.canvasScope);
  // Keep the desktop focus check's route dependency on the mounted surface.
  @override
  BuildContext get context => canvasScope.input.inputSurface.currentContext ?? super.context;
  CanvasPersistence get persistence;
  bool get remotePending;
  Object? get saveError;
  bool get seedingMaterials;
  set seedingMaterials(bool value);
  int? get initialMaterialsEdit;
  set initialMaterialsEdit(int? value);
  String get status;
  set status(String value);
  bool get importing;
  set importing(bool value);
  bool get disposed;
  set disposed(bool value);
  bool get settled;
  bool get hasUnsavedEdits;
  String get externalView;
  bool get externalAttached;
  set externalAttached(bool value);
  Map<String, Object>? get externalViewport;
  Future<void> touchExternalDesk();
  Future<void> loadDocument({
    Map? synced,
    bool targeted = false,
    int? replacingSeed,
    bool adoptingRemote = false,
    bool preserveHistory = false,
  });
  Future<void> refreshFromSync({bool refreshNotes = false, bool targeted = false});
  Future<void> resolveRemote(bool keepLocal);
  Future<void> showDeletedCards();
  Future<bool> checkpointRecoveryDraft(StudyDocument d);
  void showSaveError(Object error);
  void changed();
  void saveWhenIdle();
  Future<bool> flushCanvas({bool commitEditor = true, bool allowLocalRecovery = false});
  Future<void> exportRecovery();
}

abstract class ViewportBase extends CanvasComponent {
  ViewportBase(super.canvasScope);
  CameraController get motion;
  Size get size;
  ValueNotifier<int> get cameraRevision;
  AnimationController get fly;
  StudyViewportCulling get visibility;
  Timer? get viewportTimer;
  set viewportTimer(Timer? value);
  ViewportTransform get transform;
  Offset toWorld(Offset p);
  Offset toScreen(Offset p);
  StudyTool get brushTool;
  bool get inking;
  bool get writing;
  void cameraChanged();
  void flyTo(Offset camera, double zoom);
  void scroll(PointerSignalEvent e);
  void zoomBy(double factor);
  void centerCard(StudyCard card);
  void fit({bool animate = true});
  void fitBounds(Rect r, {bool animate = true});
  Rect get visibleWorld;
  Future<(Offset, double)?> savedViewport();
  void scheduleViewportSave();
  void saveViewport();
}

abstract class InkInputBase extends CanvasComponent {
  InkInputBase(super.canvasScope);
  CanvasGestureArbiter get contacts;
  CanvasInkGesture get inkGesture;
  List<Offset> get eraserLasso;
  List<Offset> get lasso;
  ValueNotifier<int> get cursor;
  Offset? get eraserCursor;
  set eraserCursor(Offset? value);
  double get cursorRadius;
  set cursorRadius(double value);
  double get pressureThreshold;
  set pressureThreshold(double value);
  bool get pressureEraser;
  set pressureEraser(bool value);
  bool get usingTemporaryEraser;
  GlobalKey get inputSurface;
  StreamSubscription? get stylusEvents;
  set stylusEvents(StreamSubscription? value);
  Timer? get predictionExpiry;
  set predictionExpiry(Timer? value);
  bool get predictionEnabled;
  set predictionEnabled(bool value);
  bool get penButtons;
  set penButtons(bool value);
  List<InkPoint> get predicted;
  set predicted(List<InkPoint> value);
  int get acceptedPredictions;
  set acceptedPredictions(int value);
  int? get lastRealStylusTime;
  set lastRealStylusTime(int? value);
  Offset get lastRealStylusPosition;
  set lastRealStylusPosition(Offset value);
  StudyShape? get pendingShape;
  StudyShape? get handleShape;
  bool get movingShapeHandle;
  List<InkPoint>? get shapePreview;
  ValueNotifier<bool> get pinching;
  bool get pdfPinching;
  Rect? get marquee;
  set marquee(Rect? value);
  bool get erasing;
  int? get drawingPointer;
  bool overReader(Offset local);
  bool onPdf(Offset global);
  void clearPaperCursor();
  bool overControls(Offset global, {bool expandedInk = false, bool includePdf = true});
  bool routeContact(PointerDownEvent e);
  void preemptTouch();
  void down(PointerDownEvent e);
  void move(PointerMoveEvent e);
  Widget videoInput(Widget child);
  void cancelInteraction();
  void watchPressure(PointerEvent e);
  void up(PointerEvent e);
  void resetShape();
  void watchShape(PointerEvent event);
  bool cancelShapePreview();
  Future<void> startStylus();
  Future<void> configureStylus();
  void clearPrediction();
  void realStylus(PointerEvent e);
  Future<void> stylusSettings();
}

abstract class EditingBase extends CanvasComponent {
  EditingBase(super.canvasScope);
  CanvasSelectionTransform get selectionTransform;
  StudyTransformSession? get transformSession;
  @override
  DocumentModel? get document;
  void attach(DocumentModel model);
  StudyCard? get textCard;
  set textCard(StudyCard? value);
  TextEditingController get textInput;
  FocusNode get textFocus;
  String get textBase;
  set textBase(String value);
  bool get newText;
  set newText(bool value);
  bool get textSaving;
  set textSaving(bool value);
  String? get editingPassage;
  set editingPassage(String? value);
  String? get passageEditCheckpoint;
  set passageEditCheckpoint(String? value);
  GlobalKey get selectionMenuKey;
  GlobalKey get cardActionsKey;
  GlobalKey get compactActionsKey;
  Rect? get selectionBounds;
  set selectionBounds(Rect? value);
  bool get draggingSnapshot;
  set draggingSnapshot(bool value);
  bool get selectionReady;
  set selectionReady(bool value);
  bool get selectionDragging;
  bool get selectionToolbarDocked;
  set selectionToolbarDocked(bool value);
  bool get selectionMeasurePending;
  set selectionMeasurePending(bool value);
  List<Rect> get selectionObstacles;
  set selectionObstacles(List<Rect> value);
  bool get groupTransform;
  set groupTransform(bool value);
  bool get cropOnly;
  set cropOnly(bool value);
  bool get groupSelected;
  bool insideGroup(Offset point);
  bool get lassoRectangle;
  set lassoRectangle(bool value);
  bool get captureLasso;
  set captureLasso(bool value);
  Set<StudySelectionKind> get selectionKinds;
  bool get selectionBusy;
  set selectionBusy(bool value);
  List<StudyAnchor>? get linkStart;
  set linkStart(List<StudyAnchor>? value);
  ConnectionGesture get links;
  String? get editingConnectionId;
  set editingConnectionId(String? value);
  CanvasEdgePanel? get edgePanel;
  set edgePanel(CanvasEdgePanel? value);
  List<Offset> get selectionPolygon;
  set selectionPolygon(List<Offset> value);
  Set<String> get selection;
  StudySelection get detail;
  Rect? get regionSelection;
  set regionSelection(Rect? value);
  Timer? get highlightTimer;
  set highlightTimer(Timer? value);
  Rect? get sourceHighlight;
  set sourceHighlight(Rect? value);
  bool get editingCanvas;
  bool get wholeCardSelected;
  StudyPaperLease acquirePaper(StudyCard root);
  Future<void> setPDFView(StudyCard c, String view);
  Future<dynamic> loadPDFPage(StudyCard card, int page);
  Future<void> expandPDFColumn(StudyCard root);
  Future<void> collapsePDFColumn(String id);
  StudyCard? liveTextCard(StudyDocument doc, StudyCard card);
  Future<void> text([StudyCard? card, TextRange? passage]);
  Future<bool> saveText();
  Widget textEditor(StudyCard card);
  Future<void> ask();
  void openPlayerPanel();
  void layers();
  void moveDock(String id, StudyDockPlacement next);
  Future<void> undo();
  void redo();
  void finishErase({required bool cancel});
  void commitStroke(StudyStroke stroke, List<InkPoint>? shape);
  Rect? compactActionRect(StudyDocument d, StudyCard card);
  Widget compactActions(StudyDocument d, StudyCard card);
  Future<void> cropCardImage(StudyCard card, {required bool free});
  Future<void> setSelectionWidth();
  Future<void> rotateSelected();
  Future<void> levelInk();
  Future<void> copyInk();
  Future<void> editSelectedShape();
  String get canvasId;
  Future<void> forkCard();
  void openOrigin(StudyOrigin origin);
  Future<void> editCardMemory(StudyCard card);
  StudyCard? editableConnectionCard(StudyDocument d, String id);
  bool beginConnectionPress(PointerDownEvent e, StudyDocument d, Offset point);
  void dismissConnection();
  Widget connectionControls(StudyDocument d);
  void updateEraserCursor(Offset local);
  void eraseAt(Offset a, Offset b);
  void startErase(Offset local, Offset p, {StudyStroke? prefix});
  void finishSelection(Offset end);
  void setRegionSelection(Rect r, List<Offset> polygon, {bool keepCrop = false});
  void setSelectionCrop(Rect region, List<Offset> polygon);
  Rect? boundsOfSelection();
  void styleInk(Rect bounds, {int? color, double? width});
  void duplicateSelection({Offset? offset});
  void deleteSelection();
  void removeCards(Set<String> ids, {bool includeSelectedInk = false});
  void clearSelection();
  void resetSelection();
  bool get shouldDockSelection =>
      !canvasScope.transfer.snapshotting &&
      !selectionDragging &&
      transformSession == null &&
      selectionReady &&
      canvasScope.tools.activeTool == StudyTool.region &&
      selectionBounds != null &&
      selectionMenuRect() == null;
  bool get hasSelectedImage;
  void measureSelectionControls();
  Rect? selectionMenuRect();
  Widget selectionToolbar({bool docked = false});
  Widget selectionBar({StudyCard? directCard});
  Future<void> editSelectionFilters();
  bool get canDuplicateSelection;
  Future<void> selectionJob(Future<void> Function() work);
  void checkSelectionEdit(StudyDocument d, int edit);
  Future<List<StudyAnchor>> selectionSources(Map<String, dynamic> query);
  Future<Uint8List> regionImage(Rect region, {List<Offset> polygon = const []});
  Future<void> captureRegionCard();
  Future<void> linkSelection();
  Future<void> recognizeSelectedInk();
  Future<void> beautifyInk({StudyCard? card, bool visible = false});
  bool keyboardTransform(LogicalKeyboardKey key, HardwareKeyboard keys);
  void refreshSelection();
  void finishTransform({bool cancel = false});
  void endCardLink(PointerEvent e);
  Widget cardLinkPreview(StudyDocument d);
  List<Offset> rectCorners(Rect r);
  Rect pointsBounds(List<Offset> points);
  StudyCard? get singleFrameCard;
  bool get regionCanTransform;
  Widget transformFrame(Widget? actions);
}

abstract class SceneBase extends CanvasComponent {
  SceneBase(super.canvasScope);
  Listenable get settledScale;
  bool get denseScene;
  void cameraMoved();
  String cardHeader(StudyCard card);
  Future<void> renameCard(StudyCard card);
  Future<String?> askCardTitle(String initial);
  void fitFoldedAside(StudyCard card);
  void setCardCollapsed(StudyCard card, bool collapsed);
  void fitAsideHeight(StudyCard card, double bodyHeight);
  Widget plainCardText(StudyCard c);
  Widget buildCard(StudyCard c);
  Set<String> get enabledPlugins;
  set enabledPlugins(Set<String> value);
  bool pdfPageCard(StudyCard c);
  Map<String, GlobalKey> get cardHeaderActions;
  ValueListenable<int> get revision;
  Listenable get liveInk;
  void invalidateScene();
  void repaintInk();
  void dispose();
  GlobalKey get capture;
  int get cardTextEpoch;
  Widget buildWorkspace(BuildContext context);
  bool runningAside(StudyCard card);
  Set<String> activePlugins();
  Widget overlayPanel(StudyDocument d, String key);
  Map<String, dynamic> pluginContext(String pluginId);
  String get studyScope;
  Future<Uint8List?> inkPreview(Rect rect);
  Future<void> exportPluginObject(StudyPluginObject o);
  Widget pluginObject(StudyPluginObject o, Rect stage, bool active);
  Future<void> pluginPatch(String pluginId, PluginViewPatch patch, {bool Function()? current});
}

abstract class DrawingToolsBase extends CanvasComponent {
  DrawingToolsBase(super.canvasScope);
  final revision = ValueNotifier(0), selectMode = ValueNotifier(true);
  StudyTool get activeTool;
  set activeTool(StudyTool value);
  int get penColor;
  set penColor(int value);
  double get penWidth;
  set penWidth(double value);
  List<double> get widthSlots;
  StudyBrush get brush;
  set brush(StudyBrush value);
  double get eraserSize;
  set eraserSize(double value);
  int get presetIndex;
  set presetIndex(int value);
  List<StudyPenPreset> get presets;
  set presets(List<StudyPenPreset> value);
  String get eraserMode;
  set eraserMode(String value);
  String get paperStyle;
  set paperStyle(String value);
  int get paperColor;
  set paperColor(int value);
  StudyDockPlacement canvasPenPlacement = const StudyDockPlacement(StudyDockEdge.bottom);
  StudyDockPlacement readerPenPlacement = const StudyDockPlacement(StudyDockEdge.top);
  bool get readerPens => !const {null, 'video', 'lecture'}.contains(canvasScope.reader.focusedMaterial?.type);
  StudyDockPlacement get penPlacement;
  set penPlacement(StudyDockPlacement value);
  StudyDockPlacement get aiPlacement;
  set aiPlacement(StudyDockPlacement value);
  Map<int, GlobalKey> get penItemKeys;
  GlobalKey get eraserKey;
  Future<void> loadBrushSettings();
  Future<void> saveBrushSettings();
  void pickPen(int index);
  void chooseTool(StudyTool tool);
  void quickPen({int? color, double? width});
  Future<void> advancedPenSettings({bool eraser = false, int tab = 0});
  StudyEdgeDock penDock();
  Future<void> penSettings({bool eraser = false});
}

abstract class MaterialReaderBase extends CanvasComponent {
  MaterialReaderBase(super.canvasScope);
  Widget pageLinks(StudyCard card);
  Future<void> returnToPDF(StudyCard card, StudyAnchor a);
  Future<void> convertPDF(StudyDocument d, StudyCard card);
  Widget markdownPassage(StudyCard card, String body, {int block = -1, int? sectionOffset, Widget? rendered});
  void openMarkdownReference(CoursiveRef ref);
  void rebaseMarkdownNotes(StudyCard card, String next);
  Map<String, dynamic> passageQuery(StudyAnchor a);
  Widget passageEditor(StudyCard card, {required bool canvas});
  StudyCard? get focusedMaterial;
  set focusedMaterial(StudyCard? value);
  String? get readerAsideId;
  set readerAsideId(String? value);
  MdReaderController get focusedMarkdown;
  ValueNotifier<Map?> get readerEvidence;
  bool get readingDocument;
  StudyCard? get returnToMaterial;
  set returnToMaterial(StudyCard? value);
  Map<String, GlobalKey> get documentReaders;
  StudyDocument? get markdownMarksDocument;
  set markdownMarksDocument(StudyDocument? value);
  int get markdownMarksEdit;
  set markdownMarksEdit(int value);
  Map<String, Map<int?, List<CanvasMarkdownMark>>> get markdownMarks;
  set markdownMarks(Map<String, Map<int?, List<CanvasMarkdownMark>>> value);
  bool get inlinePDF;
  Map<String, GlobalKey<CanvasPdfBase>> get pdfBodies;
  StudyCanvasPapers get papers;
  Map<String, MarkdownScroll> get markdownScroll;
  Widget cardBody(StudyDocument d, StudyCard c);
  void openMaterialReader(StudyCard card);
  void closeMaterialReader();
  Widget materialReader(StudyCard card);
  bool readerHostsAside(StudyCard aside);
  void dismissReaderAside();
  void showPassageCard(StudyCard card);
  Future<void> openVideo(StudyCard card, {required bool expanded, int? at, bool paused = false});
  Widget readingScroll(StudyCard card, Widget body, {required bool canvas});
  Future<void> playReadingReference(String lecture, int? ms, {int? ticket});
  Widget paperReader(StudyDocument d, StudyCard card, Widget body);
  Widget pdfTextLayer(StudyCard card, int page, {StudyCard? root, DockPDF? pdf});
}

abstract class DrawerBase extends CanvasComponent {
  DrawerBase(super.canvasScope);
  Future<void> editKnowledge(StudyCard original);
  Future<void> connectionSettings();
  Future<void> refreshLinkedNotes(StudyDocument d, {String? noteId});
  void showAssistantCard(StudyCard card);
  Future<bool> runAssistantCommand(Map<String, dynamic> op);
  Set<String> get pendingDrawerPastes;
  GlobalKey<CanvasDrawerBase> get panelKey;
  Map<String, GlobalKey> get conversationKeys;
  Map<String, CanvasThreadSessionBase> get threadSessions;
  void endConversations();
  Map<String, Map> get initialConversations;
  String? get activeConversation;
  set activeConversation(String? value);
  Map<String, Map> get threadSummary;
  ValueNotifier<int> get threadTick;
  Map<String?, ScrollController> get messageScroll;
  List<StudyCard> get threads;
  void adoptThreads(StudyDocument d);
  Future<void> startConversation({
    String? send,
    bool bind = true,
    bool allowImages = false,
    bool captureRegion = true,
    StudySnapshot? snapshot,
    Map<String, dynamic>? sourceQuery,
    StudyCard? beside,
    StudyAnchor? passageAnchor,
    String? passageQuote,
  });
  Rect freeSpot(Size size);
  void pinAnswer(Map turn, String conversation, {String? text, String? title});
  Future<void> askAboutExercise(StudyCard card, int index, {required bool review});
  Rect placeNear(Rect? source, Size size, {StudyCard? except, Rect? preferred});
  StudyCard? pinnedCard(Map turn, String conversation, List turns);
  void revealCard(StudyCard card);
  void activateThread(String? id);
  Map<String, dynamic> selectedQuery();
  Future<void> openConversation({bool newConversation = false, bool bind = true});
  Future<void> chooseConversation(StudyCard source, {bool newConversation = false});

  /// Courses whose files, notes and practice this canvas may use.
  List<String> get courses;
  bool get usesCourses;
  Future<void> loadCourses();
  Future<void> linkCourse();
  Future<void> courseMaterials();
  Future<void> loadLayout();
  Future<void> saveLayout();
  Future<void> videoModules();
  Future<bool> drawerSignal(
    String kind,
    String source, {
    String? session,
    String? card,
    String summary = '',
    String? scope,
    bool quiet = false,
  });
  Future<void> drawerCitation(Map evidence);
  Future<void> keepDrawerBlock(Map turn, String session, FabricBlock block, Map<String, String> localState);
  Future<void> keepDrawerTurn(Map turn, String session);
  CanvasThreadSessionBase openThreadSession(StudyCard card, Map? initial);
}

abstract class MediaBase extends CanvasComponent {
  MediaBase(super.canvasScope);
  Future<void> closeMicrophone(AudioRecorder recorder);
  Future<void> startRecording();
  Future<void> finishRecording();
  Widget recordingBody(StudyCard card);
  Future<void> transcribeClip(StudyDocument doc, StudyCard card);
  AudioRecorder? get microphone;
  set microphone(AudioRecorder? value);
  String? get recordingCard;
  set recordingCard(String? value);
  bool get recordingTransition;
  set recordingTransition(bool value);
  DateTime? get recordingStarted;
  set recordingStarted(DateTime? value);
  String? get activeLocalVideo;
  set activeLocalVideo(String? value);
  Map<String, double> get videoRates;
  Map<String, GlobalKey<CanvasLocalVideoState>> get localVideoKeys;
  Map<(String, String), Future<LinkedRecording?>> get recordings;
  ValueNotifier<bool> get hasLecturePosition;
  ValueNotifier<LecturePosition?> get lecturePosition;
  Map<String, String> get receiptLectures;
  Map<String, Future<void>> get receiptReads;
  DocumentLectureLinks? get documentLinks;
  set documentLinks(DocumentLectureLinks? value);
  Map<String, int> get localVideoTimes;
  DocumentLectureLinks get lectureLinks;
  Future<void> readTimeSources(StudyCard card, TimeRef ref, {bool retry = false});
  void publishPosition(String id, int ms);
  void lessonPosition();
  Future<void> openDocumentTime(StudyCard card, MarkdownTime stamp, int offset, int block);
  void focusDocumentTarget(StudyCard card);
  Future<void> locateDocument(List<StudyCard> cards);
  void insertLectureTime(StudyCard card);
}

abstract class CanvasChromeBase extends CanvasComponent {
  static double get topBarHeight => CanvasToolbarLayout.height;
  CanvasChromeBase(super.canvasScope);
  final revision = ValueNotifier(0);
  void changeLayout(VoidCallback action) {
    action();
    revision.value++;
    canvasScope.edits.refreshSelection();
  }

  Future<void> paperSettings();
  Future<void> pageIndex();
  Future<void> openMaterialFolder();
  void toggleShelf();
  Widget shelf();
  Widget assetDropTarget();
  Widget dropOutline();
  StudyCard transcriptCard(List<Segment> all, Offset at, {StudyCard? source});
  Future<StudyCard?> noteCard(String id, {Offset? at});
  bool hasChatCard(String id);
  void placeChatCards(List rows);
  bool get dark;
  String? get openOverlay;
  set openOverlay(String? value);
  bool get dockSmall;
  set dockSmall(bool value);
  GlobalKey get draftBarKey;
  GlobalKey get topBarKey;
  GlobalKey get moduleKey;
  GlobalKey get toolbarKey;
  ShelfTab? get shelfTab;
  set shelfTab(ShelfTab? value);
  ShelfTab? get shelfShown;
  set shelfShown(ShelfTab? value);
  GlobalKey get shelfKey;
  GlobalKey get dockKey;
  GlobalKey get zoomKey;
  Future<void> titlebar(bool canvas);
  void revealKeyboardComposer();
  KeyEventResult earlyCanvasKey(KeyEvent event);
  bool handleKey(KeyEvent e);
  Widget buildAction(
    String label,
    IconData icon,
    VoidCallback? action, {
    Key? key,
    bool selected = false,
    bool compact = false,
  });
  Widget divider(bool vertical, {bool compact = false});

  /// Only the chrome yields to an expanded side panel. Panning, page
  /// coordinates and the viewport's zoom anchor must not move as it resizes.
  double get drawerInset {
    final panel = canvasScope.drawer.panelKey.currentState;
    if (panel == null || !panel.expanded) return 0;
    final width = canvasScope.viewport.size.width;
    final inset = panel.drawerWidth(width);
    return width - inset >= studyZoomWidth + studyZoomInset * 2 ? inset : 0;
  }

  double get chromeWidth => canvasScope.viewport.size.width - drawerInset;
  double get topBarsInset;
  bool get showZoomControls;
  // An open drawer can leave just enough room for one control group.
  bool get zoomAbovePens =>
      showZoomControls && chromeWidth < 600 && canvasScope.tools.penPlacement.edge == StudyDockEdge.bottom;
  double get topBarsBottom;
  Widget fixedTopBars();
  Widget toolbarChoice(bool Function() active, Widget Function(bool) button);
}

abstract class ImportExportBase extends CanvasComponent {
  ImportExportBase(super.canvasScope);
  bool showExportTarget(String id);
  Future<void> chooseExport();
  Future<void> exportAnnotatedPdf(StudyCard card);
  Future<void> exportSelectionMarkdown();
  Future<bool> saveCanvasText(
    String content, {
    required String name,
    required String mime,
    List<XTypeGroup> types = const [],
  });
  bool get snapshotting;
  set snapshotting(bool value);
  bool get snapshotPreparing;
  set snapshotPreparing(bool value);
  Map<String, Uint8List> get snapshotFrames;
  ValueNotifier<Rect?> get dropHint;
  Map<String, ValueNotifier<double?>> get importProgress;
  Future<void> import({
    String? courseware,
    bool wholeCourse = false,
    bool fromClipboard = false,
    List<XFile> dropped = const [],
    Offset? at,
    StudyCard? retry,
  });
  Future<void> insertPlainLink(StudyDocument d, Uri uri, Offset? at);
  Future<void> fillImport(
    StudyDocument d,
    StudyCard placeholder,
    StudyImportFile? file,
    String? courseware,
    bool wholeCourse,
  );
  Widget importBody(StudyCard card);
  Future<void> openOffice(StudyCard card);
  Future<void> importDroppedFiles(List<DropItemFile> files, Offset at);
  Future<void> seedLessonMaterials(StudyDocument d);
  Future<void> chooseImport();
  Future<void> importMediaLink({String? selected, Uri? pasted, Offset? at});
  StudyCue? selectedCue(StudyCard card, Map data);
  Future<void> replaySubtitle(StudyCard card, StudyCue cue);
  Widget liveCaption(StudyCard card, LecturePlayer player);
  Widget transcriptBody(StudyCard card);
  Future<StudySnapshot> prepareSelectionSnapshot();
  Future<Uint8List> recordingFrame(StudyCard c, int ms, VoidCallback check);
  Widget snapshotVideo(StudyCard card, Widget child);
  Future<void> attachSnapshot();
  Widget snapshotDragHandle();
  Future<void> acceptSnapshot(StudySelectionDrop drop, {String? threadId});
}

abstract class DeskBase extends CanvasComponent {
  DeskBase(super.canvasScope);
  List<Map> get deskDrafts;
  String? get selectedBatch;
  Iterable<String> retractedCards(Map<String, String> batches);
  Map<String, String> get deskReading;
  Map<String, Timer> get deskReadTimers;
  String? get deskRun;
  set deskRun(String? value);
  String? get deskPreview;
  set deskPreview(String? value);
  Timer? get deskPoll;
  set deskPoll(Timer? value);
  String? get changingDraft;
  set changingDraft(String? value);
  String get deskKind;
  String get deskPath;
  Map? get activeDeskDraft;
  Future<void> manageDeskSessions();
  Future<void> restoreDesk();
  Future<bool> loadDeskDrafts();

  /// The open document now contains these decisions, by task.
  void batchesShown(Map<String, String> batches, {required HistorySnapshot before, required PatchUndo inverse});
  Future<void> deskChanged(Map event);
  Future<void> openDesk();
  Future<void> restoreFolderUndo();
  void folderReceipt(Map r);
  Future<void> decideDesk(String task, String action);
  void deskRead(Map event);
  Widget deskReadingOverlay(StudyDocument doc);
  Widget deskOverlay(Map draft, StudyDocument doc);
  Future<void> openDeskTime(String lecture, int? time, {bool waitForFocus = false});
  Widget deskSourceButtons(List<StudyAnchor> sources);
  Future<Map> deskSourceReceipt(StudyAnchor source);
  Future<void> previewRichDesk(Map draft);
}

abstract class EvidenceBase extends CanvasComponent {
  EvidenceBase(super.canvasScope);
  Map<String, Future<void>> get sourceNavigations;
  List<EvidenceReturnPoint> get bookmarks;
  Map? get locatedEvidence;
  set locatedEvidence(Map? value);
  ValueNotifier<Map?> get evidenceFocus;
  AnimationController get evidenceSweep;
  AnimationController get evidenceLanding;
  bool returnFromSource();
  EvidenceView evidenceView(Map evidence);
  String evidenceLocator(Map evidence);
  void previewEvidence(Map? evidence);
  Future<void> followEvidence(Map evidence, {StudyAnchor? origin});
  AnchorGraph get anchorGraph;
  StudyAnchor? anchorAt(Locator point, String edgeId);
  void previewLink(AnchorLink edge, Offset global, {required bool tap});
  Widget anchorOverlay();
  bool closeAnchor();
  void disposeAnchors();
  ValueListenable<Set<String>?> get masteredTerms;
  void resetMastery();
  Future<void> refreshMastery();
  Rect openArea({bool mayDismiss = true});
  void centerInReadingArea(Rect target, {bool fromStart = false});
  bool goBack();
  Future<void> focusSource(StudyAnchor anchor);
  bool showCanvasRecording(String lecture, int? time, {bool play = false});
  bool followCanvasReference(CoursiveRef ref, String lecture);
  void showCanvasReference(StudyCard card, {int? time});
  Future<void> followCourseEvidence(Map evidence);
}

abstract class CanvasDrawerBase<W extends StatefulWidget> extends State<W> {
  CanvasScope get owner;
  Api get api;
  String get canvas;
  String get workspace;
  String get session;
  ChatCoreController get core;
  TextEditingController get input;
  ScrollController get scroll;
  List<Map<String, dynamic>> get chips;
  Set<String> get approvedImages;
  Map<String, StudySnapshot> get snapshots;
  List<Map<String, dynamic>> get turns;
  set turns(List<Map<String, dynamic>> value);
  List<Map<String, dynamic>> get copied;
  List<String> get matches;
  set matches(List<String> value);
  List<StudyCard> get cardMatches;
  set cardMatches(List<StudyCard> value);
  List<Map> get lessonMatches;
  set lessonMatches(List<Map> value);
  String? get ignoredFocus;
  set ignoredFocus(String? value);
  String get studyMode;
  set studyMode(String value);
  void selectStudyMode(String mode);
  bool get localVisuals;
  set localVisuals(bool value);
  bool get localAutoApply;
  set localAutoApply(bool value);
  Set<String> get activityExpanded;
  bool get visuals;
  bool get autoApply;
  void setVisuals(bool on);
  void toggleDelivery();
  Future<void> undoQuiz(Map turn, Map quiz);
  void toggleActivity(String id);
  void ignoreFocus(String id);
  bool get expanded;
  set expanded(bool value);
  bool get pinned;
  set pinned(bool value);
  bool get busy;
  set busy(bool value);
  bool get loaded;
  set loaded(bool value);
  double get prefWidth;
  set prefWidth(double value);
  bool get resizing;
  set resizing(bool value);
  bool get resizeHover;
  set resizeHover(bool value);
  Map<String, bool> get thinkingExpanded;
  String? get anchorTurnId;
  set anchorTurnId(String? value);
  bool get showScrollDown;
  set showScrollDown(bool value);
  GlobalKey turnKey(String id);
  double drawerWidth(double width);
  void setResizeHover(bool hover);
  void resizeDrawer(double delta, double viewportWidth);
  void finishResizeDrawer(UiPrefs? prefs);
  void scrollToBottom();
  void toggleThinking(String turnId, bool currentOpen);
  Future<void> clearConversation();
  Future<bool> detachFile(Map turn, Map file);
  ChatBranch versionControls(ChatTurn turn);
  Future<void> regenerate(Map<String, dynamic> turn);
  bool get dismissible;
  int get revision;
  set revision(int value);
  int get searchTicket;
  set searchTicket(int value);
  int get binding;
  set binding(int value);
  bool get cancelling;
  set cancelling(bool value);
  void beginFocus();
  void finishFocus();
  Future<void> stop();
  String? get problem;
  set problem(String? value);
  String? get run;
  set run(String? value);
  Future<void>? get loading;
  set loading(Future<void>? value);
  Timer? get debounce;
  set debounce(Timer? value);
  Timer? get draftTimer;
  set draftTimer(Timer? value);
  String? get pendingDraft;
  set pendingDraft(String? value);
  String get observedText;
  set observedText(String value);
  bool get restoringDraft;
  set restoringDraft(bool value);
  Map<String, Future<void>> get writes;
  void persistDraft();
  void open();
  void togglePin();
  void dismiss();
  Future<void> ensureLoaded();
  void attach(List<Map<String, dynamic>> incoming, StudySnapshot? image);
  void allowImage(String key, bool allowed);
  void removeChip(Map chip);
  Future<void> continueFrom(StudyCard card, List history, String draft);
  void search(String value);
  void chooseFile(String path);
  Future<void> send({String? preset, String? intent, Map<String, dynamic>? shortcut, Map<String, dynamic>? retryTurn});
  Widget surface(BuildContext context);
  Map<String, dynamic>? get ambientFocus;
  Widget resourceMenu();
  InkCluster? get previewInk;
  void resizeInk(InkCluster? value);
  Widget suggestions();
  bool get shortcutsHidden;
  Future<void> shortcutAction(String key);
  Widget topicActions();
  Future<void> fairCopySelection(InkCluster ink);
}

abstract class CanvasThreadSessionBase extends ChangeNotifier {
  CanvasScope get owner;
  StudyCard get threadCard;
  set threadCard(StudyCard value);
  Map? get initialData;
  bool get mounted;
  BuildContext get context;
  void change(VoidCallback mutation);
  TextEditingController get input;
  Map<String, dynamic>? get data;
  set data(Map<String, dynamic>? value);
  Map? get preview;
  set preview(Map? value);
  Map? get live;
  set live(Map? value);
  List<StudySnapshot> get pendingSnapshots;
  List get attachments;
  Map<String, Map<String, dynamic>> get visuals;
  Map<String, String> get visualFingerprints;
  String? get error;
  set error(String? value);
  String? get runId;
  set runId(String? value);
  String? get referenceNotice;
  set referenceNotice(String? value);
  bool get busy;
  set busy(bool value);
  bool get loading;
  set loading(bool value);
  Timer? get saveTimer;
  set saveTimer(Timer? value);
  Timer? get pollTimer;
  set pollTimer(Timer? value);
  int get asideAnswerVersion;
  set asideAnswerVersion(int value);
  Map<String, dynamic> get query;
  ChatCoreController get core;
  List get turns;
  bool get usesCourseSources;
  void setCourseScope(bool enabled);
  Future<void> load();
  void summarize();
  Future<bool> flush();
  Future<bool> save();
  Future<void> attachSnapshot(StudySnapshot snapshot);
  Future<void> bind(Map<String, dynamic> added, List<Map<String, dynamic>> images);
  Future<bool> refreshContext();
  Future<void> captureBound();
  Future<void> removeSource(Map source);
  Future<void> start({Map? retry, String? question});
  Future<void> stop();
  Future<void> poll(Map turn);
  Widget view(BuildContext context);
  Future<void> editVideo(Map source);
  void inspectSources();
  Future<void> pickSources();
}
