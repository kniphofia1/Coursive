import 'study_document.dart';

/// A short-lived capability to adjust the most recent fitted gesture.
/// As soon as another edit, undo or layer change occurs, its original
/// checkpoint is no longer at the head of history and must be left alone.
class ShapeTail {
  ShapeTail(this._ink, this._start, [this.document])
    : _last = _ink.last,
      _revision = document?.edit,
      _scroll = document?.paperScroll[_ink.last.anchor];

  final List<StudyStroke> _ink;
  final int _start;
  final StudyDocument? document;
  final double? _scroll;
  int? _revision;
  StudyStroke _last;
  StudyStroke get last => _last;

  bool get valid =>
      _ink.length > _start &&
      identical(_ink.last, _last) &&
      document?.edit == _revision &&
      document?.paperScroll[_last.anchor] == _scroll &&
      (document?.editable(_last.layer) ?? true);

  bool replace(List<StudyStroke> pieces) {
    if (!valid || pieces.length != _ink.length - _start) return false;
    for (final (i, piece) in pieces.indexed) {
      if (_ink[_start + i].id != piece.id || piece.gesture != _last.gesture) {
        return false;
      }
    }
    _ink.replaceRange(_start, _ink.length, pieces);
    _last = pieces.last;
    document?.shapeAdjusted(_last);
    _revision = document?.edit;
    return true;
  }
}
