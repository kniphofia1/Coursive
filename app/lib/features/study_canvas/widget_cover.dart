import '../../theme/tokens.dart';
import '../../widgets/ui_fabric/fabric_chrome.dart';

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

  static Future<File?> render(String key, String page, int width, {bool reload = false}) {
    return pending.putIfAbsent(key, () {
      final result = queue.then((_) async {
        try {
          final dir = Directory('${(await getTemporaryDirectory()).path}/coursive-covers');
          await dir.create(recursive: true);
          final file = File('${dir.path}/$key.png');
          if (!reload && await file.exists() && await file.length() > 8) return file;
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

  void _prepare({bool reload = false}) {
    final card = widget.card;
    final theme = widgetColors(Theme.of(context).colorScheme);
    final width = StudyCardTransform(card).layoutSize.width.round().clamp(280, 1280);
    final source = card.text;
    final next = sha256.convert(utf8.encode(jsonEncode([2, source, theme, width, card.title]))).toString();
    if (!reload && next == key) return;
    key = next;
    description = _coverText(source);
    future = null;
    if (!Platform.isMacOS && !Platform.isAndroid) return;
    try {
      final page = widgetPage(source, '{}', theme, title: card.title, preview: true);
      future = _Covers.render(next, page, width, reload: reload);
    } on FormatException {
      description = l10n.widgetInvalid;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    Widget fallback({bool retry = false}) => Stack(
      fit: StackFit.expand,
      children: [
        Center(
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FabricBadge(Icons.tune_rounded, cs.secondaryContainer, cs.onSecondaryContainer),
                    const SizedBox(height: Space.md),
                    Text(
                      description.isEmpty ? widget.card.title : description,
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    if (widget.showRun || widget.unsupported) ...[
                      const SizedBox(height: Space.sm),
                      Text(
                        widget.unsupported ? l10n.widgetUnsupported : l10n.widgetRun,
                        style: theme.textTheme.labelLarge?.copyWith(color: cs.primary),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
        if (retry)
          Align(
            alignment: Alignment.topRight,
            child: IconButton(
              onPressed: () => setState(() => _prepare(reload: true)),
              tooltip: l10n.canvasWidgetCoverRetry,
              icon: const Icon(Icons.refresh, size: 16),
            ),
          ),
      ],
    );
    return FutureBuilder<File?>(
      key: ValueKey(key),
      future: future,
      builder: (_, snapshot) {
        final image = snapshot.data;
        return DecoratedBox(
          decoration: fabricInset(context),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (image != null)
                Image.file(
                  image,
                  fit: BoxFit.contain,
                  alignment: Alignment.topCenter,
                  filterQuality: FilterQuality.high,
                  errorBuilder: (_, _, _) => fallback(retry: true),
                )
              else
                fallback(retry: future != null && snapshot.connectionState == ConnectionState.done),
              if (snapshot.connectionState == ConnectionState.waiting)
                Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.sm),
                    child: Icon(
                      Icons.hourglass_top_rounded,
                      size: 16,
                      color: cs.onSurfaceVariant,
                      semanticLabel: l10n.commonLoading,
                    ),
                  ),
                ),
              if (image != null && widget.showRun)
                Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(Space.sm),
                    child: FabricBadge(Icons.play_arrow_rounded, cs.primaryContainer, cs.onPrimaryContainer),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
