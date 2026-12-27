import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../theme/tokens.dart';
import '../../widgets/states.dart';
import '../player/lecture_player.dart';
import '../player/pdf_dock.dart';
import 'study_content.dart';
import 'study_recovery_draft.dart';
export 'canvas_pointer_policy.dart' show StudyTool;
export 'material_shelf.dart' show StudyAsset;
export 'study_citations.dart';
export 'study_canvas_local_video.dart' show CanvasVideoPlayerBuilder;
export 'study_canvas_paint.dart' show studyPaperTone;
export 'study_edge_dock.dart'
    show StudyDockEdge, studyDockMargin, StudyDockPlacement, StudyEdgeDock, studyDockRect;
export 'study_theme.dart' show StudyChrome;

const studyZoomInset = Space.md;

const studyZoomWidth = 172.0;

enum RecoveryBaseRead { reopenedDraft, rejectedSave }

enum CanvasEdgePanel { label, color, direction }

typedef CanvasMarkdownMark = ({StudyAnchor anchor, bool highlight, String? term,String? style});

const double cardHeaderHeight = 36;

// At less than half a touch target, offer the selected card's actions at
// screen scale as well. This affects only input and floating controls.
bool compactCardControls(double scale) => cardHeaderHeight * scale < kMinInteractiveDimension / 2;

const double asideCollapsedHeight = 40;

const double passageActionWidth = 40;

const double asideOpeningHeight = 160;

const double asideMinHeight = 120;

const double asideMaxHeight = 440;

String drawerHash(String text) => sha256.convert(utf8.encode(text)).toString().substring(0, 32);

class StudyImportFile {
  StudyImportFile(this.name, this.length, this.openRead);
  factory StudyImportFile.local(XFile file) => StudyImportFile(file.name, file.length, file.openRead);
  final String name;
  final Future<int> Function() length;
  final Stream<List<int>> Function() openRead;
}

Uri? webAddress(String? raw) {
  if (raw == null || raw.length > 8192) return null;
  final uri = Uri.tryParse(raw.trim());
  return uri != null &&
          const {'https', 'http'}.contains(uri.scheme) &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? uri
      : null;
}

class CanvasPersistence {
  CanvasPersistence(String key, Api api) : recoveryDraft = StudyRecoveryDraft(key, api.encodeCanvasText);
  Object? loadError, saveError;
  Timer? _saveTimer;
  Timer? syncCheck, syncRetry;
  StreamSubscription? syncSubscription;
  bool remotePending = false, refreshing = false;
  Map? remoteDocument;
  bool adoptingRemote = false, keepingLocal = false;
  RecoveryBaseRead? recoveryBaseRead;
  final StudyRecoveryDraft recoveryDraft;
  Future<bool>? saving;
  int savedEdit = 0;

  void scheduleSave(VoidCallback save, {Duration delay = const Duration(milliseconds: 240)}) {
    cancelSave();
    _saveTimer = Timer(delay, save);
  }

  void cancelSave() => _saveTimer?.cancel();
}

abstract interface class StudyCanvasConfig {
  String? get notebookId;
  String? get title;
  bool get standalone;
  String get workspaceId;
  String get canvasId;
  String get apiWorkspace;
  Map<String, String> get agentWorkspace;
  int get playheadMs;
  String get draftKey;
  String get canvasPath;
  Future<dynamic> load();
  Future<dynamic> save(Map<String, dynamic> document);
  Api get api;
  LecturePlayer? get player;
  LecturePlayer get ctl;
  Widget get video;
  Widget get panel;
  Widget Function(VoidCallback close)? get buildLectureReader;
  VoidCallback? get onClassic;
  VoidCallback? get onNewCanvas;
  bool get seedLessonMaterials;
  String? get pdfLibraryRoot;
  Future<List<String>> Function() get readClipboardFiles;
  Future<Uint8List?> Function() get readClipboardImage;
  Future<DockPDF> Function(String, String) get openCanvasPDF;
  VoidCallback get onBack;
  ValueChanged<String>? get onAsk;
  bool get fullscreen;
  String? get initialCardId;
  List<XFile> get initialFiles;
  VoidCallback? get onInitialCardShown;
}

/// Only the Flutter lifecycle boundary depends on a mounted widget.
abstract interface class CanvasMount implements TickerProvider {
  StudyCanvasConfig get widget;
  BuildContext get context;
  bool get mounted;
  void update(VoidCallback action);
  void toast(String message, {ToastKind kind});
  Future<bool> flush({bool commitEditor, bool allowLocalRecovery});
}
