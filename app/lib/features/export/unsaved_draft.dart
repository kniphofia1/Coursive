import 'dart:convert';

import '../study_canvas/study_document.dart';

/// Emergency recovery must work without a daemon, flush or persisted revision.
/// Freeze all nested collections on the UI isolate before opening a picker.
class UnsavedDraft {
  UnsavedDraft.capture(StudyDocument document)
    : json = jsonEncode(document.saveSnapshot(includeView: true));
  final String json;
}
