import 'package:flutter/material.dart' hide DrawerController;

import '../../widgets/states.dart';
import '../chat/chat_canvas_actions.dart';
import 'canvas_chat_actions.dart';
import 'canvas_config.dart';
import 'canvas_ports.dart';
import 'study_brush_ui.dart';
import 'study_canvas_camera.dart';
import 'study_canvas_conversations.dart';
import 'study_canvas_editing.dart';
import 'study_canvas_input.dart';
import 'study_canvas_scene.dart';
import 'study_canvas_storage.dart';
import 'study_desk.dart';
import 'study_document.dart';
import 'study_document_time.dart';
import 'study_evidence.dart';
import 'study_import.dart';
import 'study_material_reader.dart';
import 'study_toolbar_ui.dart';

/// One instance per open canvas. Each controller owns its own interaction
/// state. Retained overlays share this scope, never the Flutter State.
class CanvasWorkspace implements CanvasScope {
  CanvasWorkspace(this.mount) : context = mount.context;
  @override
  final CanvasMount mount;
  @override
  StudyCanvasConfig get widget => mount.widget;
  @override
  final BuildContext context;
  @override
  bool get mounted => mount.mounted;
  @override
  StudyChrome get chrome => StudyChrome.of(context);
  @override
  DocumentModel? get document => edits.document;
  @override
  void update(VoidCallback action) => mount.update(action);
  @override
  void toast(String message, {ToastKind kind = ToastKind.info}) => mount.toast(message, kind: kind);
  @override
  late final ChatCanvasActions chatActions = CanvasChatActions(this);
  @override
  late final repository = DocumentRepository(this);
  @override
  late final viewport = ViewportController(this);
  @override
  late final input = InkInputController(this);
  @override
  late final edits = EditingController(this);
  @override
  late final scene = SceneRenderer(this);
  @override
  late final tools = DrawingTools(this);
  @override
  late final reader = MaterialReaderController(this);
  @override
  late final drawer = DrawerController(this);
  @override
  late final media = MediaController(this);
  @override
  late final bars = CanvasChrome(this);
  @override
  late final transfer = ImportExportService(this);
  @override
  late final desk = DeskController(this);
  @override
  late final evidence = EvidenceController(this);
}
