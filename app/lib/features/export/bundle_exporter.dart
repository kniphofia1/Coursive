import 'dart:io';

import '../../core/api.dart';
import '../study_canvas/study_document.dart';

class BundleExporter {
  const BundleExporter(this.api);
  final Api api;

  Future<void> write(
    String canvasId,
    File destination, {
    bool media = false,
    String mode = 'share',
    StudyDocument? saved,
  }) async {
    final path = api.canvasPath(canvasId);
    final revision = saved?.revision;
    final hash = saved?.baseHash;
    final actual = await api.studyCanvas(canvasId) as Map;
    if (saved != null &&
        (actual['revision'] != revision ||
            (actual['base_hash'] ?? '') != hash)) {
      throw const FormatException('画布版本已变化，请保存后重新导出');
    }
    await api.download('$path/bundle', {
      'revision': '${actual["revision"] ?? 0}',
      if ((actual['base_hash'] ?? '') != '')
        'base': actual['base_hash'] as String,
      if (media) 'media': '1' else 'mode': mode,
    }, destination);
  }
}
