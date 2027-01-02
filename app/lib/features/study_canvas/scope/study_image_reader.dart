import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../l10n/l10n.dart';
import '../model/study_document.dart';
import 'canvas_ports.dart';
import 'reader_ink.dart';

/// The same centered BoxFit.contain rectangle as the inline card, in the
/// card's unrotated coordinates. Only the header takes up layout space.
Rect studyImagePaper(StudyCard card, Size pixels) {
  final frame = card.contentRect;
  final top = frame.top + cardHeaderHeight * card.contentScale;
  final body = Rect.fromLTWH(
    frame.left,
    top,
    math.max(1, frame.width),
    math.max(1, frame.height - cardHeaderHeight * card.contentScale),
  );
  return Alignment.center.inscribe(applyBoxFit(BoxFit.contain, pixels, body.size).destination, body);
}

Widget studyImageViewport({required Widget child, Key? key}) => InteractiveViewer(key: key, maxScale: 12, child: child);

class StudyImageReader extends StatefulWidget {
  const StudyImageReader({super.key, required this.image, required this.owner, required this.card});

  final ImageProvider image;
  final CanvasScope owner;
  final StudyCard card;

  @override
  State<StudyImageReader> createState() => _StudyImageReaderState();
}

class _StudyImageReaderState extends State<StudyImageReader> {
  ImageInfo? _image;
  ImageStream? _stream;
  late final _listener = ImageStreamListener(_loaded, onError: _error);
  bool _failed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(StudyImageReader old) {
    super.didUpdateWidget(old);
    if (old.image != widget.image) _resolve();
  }

  void _resolve() {
    final next = widget.image.resolve(createLocalImageConfiguration(context));
    if (_stream?.key == next.key) return;
    _stream?.removeListener(_listener);
    _image?.dispose();
    _image = null;
    _failed = false;
    _stream = next;
    next.addListener(_listener);
  }

  void _loaded(ImageInfo info, bool synchronous) {
    _image?.dispose();
    setState(() {
      _image = info;
      _failed = false;
    });
  }

  void _error(Object error, StackTrace? stack) {
    setState(() => _failed = true);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return Center(child: Text(l10n.studyEvidenceMissing));
    switch (_image?.image) {
      case null:
        return const Center(child: CircularProgressIndicator());
      case final image:
        final pixels = Size(image.width.toDouble(), image.height.toDouble());
        return LayoutBuilder(
          builder: (context, box) {
            final size = applyBoxFit(BoxFit.contain, pixels, box.biggest).destination;
            return studyImageViewport(
              key: const ValueKey('study-image-zoom'),
              child: Center(
                child: SizedBox.fromSize(
                  size: size,
                  child: ReaderInk(
                    widget.owner,
                    widget.card,
                    key: const ValueKey('study-image-surface'),
                    image: studyImagePaper(widget.card, pixels),
                    child: ColoredBox(
                      color: Colors.white,
                      child: RawImage(image: image, fit: BoxFit.fill, filterQuality: FilterQuality.high),
                    ),
                  ),
                ),
              ),
            );
          },
        );
    }
  }
}
