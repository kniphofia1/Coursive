import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'study_document.dart';

typedef _Key = (Object, bool);
typedef _Batch = ({List<_Key> keys, Picture picture, int samples});

/// Each picture records up to 64 consecutive strokes, in document order.
/// Its first key locates a candidate. Every stroke and tone must still match
/// before playback, including after edits, cropping the view, undo and redo.
class CanvasInkPictures {
  CanvasInkPictures({this.maxPictures = 4096, this.maxPoints = 262144});

  /// Active only in debug builds and never retains the owning document.
  static void Function(int pictures, int points)? debugOnRecord;
  static const batchSize = 64;
  final int maxPictures, maxPoints;
  // A prefix may be a short view of a much larger in-flight list. A weak
  // identity token lets the sample buffer die independently of its picture.
  final _identity = Expando<Object>();
  final _entries = <_Key, _Batch>{};
  // Each reverse reference belongs to a bounded batch. Index tokens, never
  // sample lists, so even a removal of the *first* mark frees its old picture.
  final _owners = <Object, Set<_Key>>{};
  final eraseRevision = ValueNotifier(0);
  int? _frame;

  void scheduleErase() {
    _frame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _frame = null;
      eraseRevision.value++;
    });
  }

  void endErase() {
    if (_frame case final frame?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
      _frame = null;
    }
  }

  void retire(StudyStroke? stroke) {
    if (stroke == null) return clear();
    final owners = _owners.remove(_identity[stroke]);
    if (owners == null) return;
    for (final key in owners) {
      _release(_entries.remove(key)!);
    }
  }

  int _points = 0;
  int get length => _entries.length;
  int get points => _points;

  _Key _key((StudyStroke, bool) row) =>
      (_identity[row.$1] ??= Object(), row.$2);

  bool _matches(_Batch batch, List<(StudyStroke, bool)> ink, int start) {
    if (start + batch.keys.length > ink.length) return false;
    for (int i = 1; i < batch.keys.length; i++) {
      if (batch.keys[i] != _key(ink[start + i])) return false;
    }
    return true;
  }

  void paint(Canvas c, List<(StudyStroke, bool)> ink) {
    for (int i = 0; i < ink.length;) {
      final row = ink[i];
      // Oversize legacy highlighters must still composite in a single pass.
      if (row.$1.points.length > maxPoints || maxPictures < 1) {
        row.$1.recordInk(c, dark: row.$2);
        i++;
        continue;
      }
      final key = _key(row);
      var batch = _entries.remove(key);
      if (batch != null && !_matches(batch, ink, i)) {
        _release(batch);
        batch = null;
      }
      batch ??= _record(ink, i);
      _entries[key] = batch;
      c.drawPicture(batch.picture);
      i += batch.keys.length;
    }
  }

  _Batch _record(List<(StudyStroke, bool)> ink, int start) {
    final keys = <_Key>[];
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    int samples = 0;
    for (var i = start; i < ink.length && keys.length < batchSize; i++) {
      final row = ink[i];
      final key = _key(row);
      // Splice a newly visible prefix without disturbing a cached suffix.
      if (_entries.containsKey(key) ||
          samples + row.$1.points.length > maxPoints) {
        break;
      }
      keys.add(key);
      samples += row.$1.points.length;
      row.$1.recordInk(canvas, dark: row.$2);
    }
    while (_entries.length >= maxPictures || _points + samples > maxPoints) {
      _release(_entries.remove(_entries.keys.first)!);
    }
    for (final key in keys) {
      (_owners[key.$1] ??= {}).add(keys.first);
    }
    _points += samples;
    assert(() {
      debugOnRecord?.call(length + 1, _points);
      return true;
    }());
    return (keys: keys, picture: recorder.endRecording(), samples: samples);
  }

  void _release(_Batch batch) {
    for (final key in batch.keys) {
      final owners = _owners[key.$1];
      owners?.remove(batch.keys.first);
      if (owners != null && owners.isEmpty) _owners.remove(key.$1);
    }
    _points -= batch.samples;
    batch.picture.dispose();
  }

  void dispose() {
    clear();
    eraseRevision.dispose();
  }

  void clear() {
    endErase();
    for (final batch in _entries.values) {
      _release(batch);
    }
    _entries.clear();
  }
}
