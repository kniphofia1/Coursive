import '../../l10n/l10n.dart';
import '../player/pdf_dock.dart';

class StudyPaperLease {
  StudyPaperLease(this.document, this._release);
  final Future<DockPDF> document;
  Future<void> Function()? _release;

  Future<void> release() async {
    final action = _release;
    _release = null;
    await action?.call();
  }
}

class _SharedPaper {
  _SharedPaper(this.document);
  final Future<DockPDF> document;
  int readers = 0;
}

/// A canvas shares one native working copy between a PDF card and its pages.
class StudyCanvasPapers {
  final _files = <(String, String), _SharedPaper>{};
  final _closing = <(String, String), Future<void>>{};
  bool _closed = false;

  StudyPaperLease acquire(String source, String output, Future<DockPDF> Function() open) {
    if (_closed) throw StateError(l10n.pdfDockChanged);
    final key = (source, output);
    final shared = _files.putIfAbsent(key, () {
      final previous = _closing[key];
      return _SharedPaper(() async {
        await previous;
        return open();
      }());
    });
    shared.readers++;
    return StudyPaperLease(shared.document, () async {
      shared.readers--;
      await _retire(key, shared);
    });
  }

  Future<bool> _retire((String, String) key, _SharedPaper shared) async {
    if (shared.readers != 0 || _files[key] != shared) return true;
    late final DockPDF pdf;
    try {
      pdf = await shared.document;
    } catch (_) {
      if (_files[key] == shared) _files.remove(key);
      return true;
    }
    try {
      while (shared.readers == 0 && pdf.dirty) {
        await pdf.save();
      }
    } catch (_) {
      // Keep unsaved ink available when the reader returns to retry the save.
      return false;
    }
    if (shared.readers != 0 || _files[key] != shared) return true;
    _files.remove(key);
    final closing = _closing[key] = pdf.close();
    try {
      await closing;
      return true;
    } finally {
      if (_closing[key] == closing) _closing.remove(key);
    }
  }

  Future<bool> flushIdle() async {
    final results = await Future.wait([
      for (final entry in _files.entries.toList())
        if (entry.value.readers == 0) _retire(entry.key, entry.value),
    ]);
    return results.every((ok) => ok);
  }

  Future<void> releaseForLibrarySwitch() async {
    _closed = true;
    for (final entry in _files.entries.toList()) {
      entry.value.readers = 0;
      if (!await _retire(entry.key, entry.value)) throw StateError(l10n.pdfDockChanged);
    }
    await Future.wait(_closing.values.toList());
  }

  Future<void> close() async {
    _closed = true;
    await flushIdle();
    await Future.wait(_closing.values.toList());
  }
}
