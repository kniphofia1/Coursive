import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:path_provider/path_provider.dart';

import '../../l10n/l10n.dart';
import 'study_document.dart';
import 'study_transform.dart';
import 'widget_sandbox.dart';

// The native renderer is ephemeral, isolated and has no message channel.
// Serialize misses to avoid mounting a classroom of background WebViews.
class _Covers {
  static const channel = MethodChannel('coursive/widget-cover');
  static Future<void> queue = Future.value();
  static final pending = <String, Future<File?>>{};

  static Future<File?> render(String key, String page, int width) {
    return pending.putIfAbsent(key, () {
      final result = queue.then((_) async {
        try {
          final dir = Directory('${(await getTemporaryDirectory()).path}/coursive-covers');
          await dir.create(recursive: true);
          final file = File('${dir.path}/$key.png');
          if (await file.exists() && await file.length() > 8) return file;
          final png = await channel
              .invokeMethod<Uint8List>('capture', {'page': page, 'width': width})
              .timeout(const Duration(seconds: 6));
          if (png == null || png.length < 8 || png.length > 16 << 20) return null;
          final temp = File('${file.path}.tmp');
          await temp.writeAsBytes(png);
          return await temp.rename(file.path);
        } catch (_) {
          return null;
        }
      });
      queue = result.then((_) {
        pending.remove(key);
      });
      return result;
    });
  }
}

// Layout can separate a label and a value even when the source has no
// whitespace between them. Keep that boundary in the text-only cover.
String _coverText(String source) {
  final body = html.parse(source).body;
  if (body == null) return '';
  final pending = <dom.Node>[body];
  final text = StringBuffer();
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (node is dom.Text) {
      text.write(node.data);
      text.write(' ');
    } else if (node is dom.Element &&
        node.localName != 'script' &&
        node.localName != 'style' &&
        node.localName != 'template' &&
        !node.attributes.containsKey('hidden')) {
      pending.addAll(node.nodes.reversed);
    }
  }
  return text.toString().trim().replaceAll(RegExp(r'\s+'), ' ');
}

class WidgetCover extends StatefulWidget {
  const WidgetCover({super.key, required this.card, this.showRun = true, this.unsupported = false});
  final StudyCard card;
  final bool showRun, unsupported;
  @override
  State<WidgetCover> createState() => _WidgetCoverState();
}

class _WidgetCoverState extends State<WidgetCover> {
  String? key;
  Future<File?>? future;
  String description = '';
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _prepare();
  }

  @override
  void didUpdateWidget(WidgetCover oldWidget) {
    super.didUpdateWidget(oldWidget);
    _prepare();
  }

  void _prepare() {
    final card = widget.card;
    final theme = widgetColors(Theme.of(context).colorScheme);
    final width = StudyCardTransform(card).layoutSize.width.round().clamp(280, 1280);
    final source = card.text;
    final next = sha256.convert(utf8.encode(jsonEncode([2, source, theme, width, card.title]))).toString();
    if (next == key) return;
    key = next;
    description = _coverText(source);
    future = null;
    if (!Platform.isMacOS && !Platform.isAndroid) return;
    try {
      final page = widgetPage(source, '{}', theme, title: card.title, preview: true);
      future = _Covers.render(next, page, width);
    } on FormatException {
      description = l10n.widgetInvalid;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return FutureBuilder<File?>(
      key: ValueKey(key),
      future: future,
      builder: (_, snapshot) {
        final image = snapshot.data;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [cs.surface, cs.primaryContainer.withValues(alpha: .27)],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (image != null)
                Image.file(
                  image,
                  fit: BoxFit.contain,
                  alignment: Alignment.topCenter,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, _, _) => Center(child: Text(widget.card.title)),
                )
              else
                Center(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: SizedBox(
                        width: 300,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.tune_rounded, color: cs.primary, size: 26),
                            const SizedBox(height: 8),
                            Text(
                              description.isEmpty ? widget.card.title : description,
                              textAlign: TextAlign.center,
                              maxLines: 4,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyMedium,
                            ),
                            if (widget.showRun || widget.unsupported)
                              Padding(
                                padding: const EdgeInsets.only(top: 10),
                                child: Text(
                                  widget.unsupported ? l10n.widgetUnsupported : l10n.widgetRun,
                                  style: theme.textTheme.labelLarge?.copyWith(color: cs.primary),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              if (image != null && widget.showRun)
                Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(Icons.play_circle_fill_rounded, size: 18, color: cs.primary),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
