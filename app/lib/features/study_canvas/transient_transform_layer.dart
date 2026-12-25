import 'canvas_camera_motion.dart';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'study_document.dart';
import 'study_transform.dart';

/// Applies the current world or selection matrix at paint and hit-test time.
/// Changing the view leaves the child mounted, including embedded readers.
class TransientTransformLayer extends SingleChildRenderObjectWidget {
  TransientTransformLayer({
    super.key,
    required StudyTransformSession? session,
    required Offset origin,
    required super.child,
    bool card = false,
  }) : _source = session,
       _matrix = session == null ? null : (() => session.localMatrix(origin, card: card));

  TransientTransformLayer.camera({
    super.key,
    required Listenable camera,
    required StudyDocument document,
    required Offset origin,
    required super.child,
  }) : _source = camera,
       _matrix = (() => ViewportTransform.of(document).matrix(origin));

  final Listenable? _source;
  final Matrix4 Function()? _matrix;

  @override
  RenderTransform createRenderObject(BuildContext context) => _PreviewTransform(_source, _matrix);

  @override
  void updateRenderObject(BuildContext context, covariant RenderTransform renderObject) {
    (renderObject as _PreviewTransform).bind(_source, _matrix);
  }
}

class _PreviewTransform extends RenderTransform {
  _PreviewTransform(this.source, this.matrix) : super(transform: Matrix4.identity());

  Listenable? source;
  Matrix4 Function()? matrix;

  void bind(Listenable? next, Matrix4 Function()? compute) {
    if (source != next) {
      if (attached) source?.removeListener(_sync);
      source = next;
      if (attached) source?.addListener(_sync);
    }
    if (matrix == compute) return;
    matrix = compute;
    _sync();
  }

  void _sync() {
    // A stationary card needs no inverse matrix for stylus and mouse hits.
    transformHitTests = matrix != null;
    transform = matrix?.call() ?? Matrix4.identity();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    source?.addListener(_sync);
    _sync();
  }

  @override
  void detach() {
    source?.removeListener(_sync);
    super.detach();
  }
}
